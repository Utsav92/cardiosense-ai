"""Training loop shared by both models: MPS, mixed precision, accumulation, checkpoints, early stopping."""
import numpy as np
import torch
import torch.nn.functional as F


class Rows:
    """Index-based batching over (possibly memory-mapped) arrays; only the current batch is materialised."""

    def __init__(self, arrays, labels, index):
        self.arrays, self.labels, self.index = arrays, labels, np.asarray(index)

    def batches(self, size, device, rng=None):
        order = self.index.copy()
        if rng is not None:
            rng.shuffle(order)
        for s in range(0, len(order), size):
            i = np.sort(order[s:s + size])
            if rng is not None and len(i) < 2:
                continue
            x = [torch.from_numpy(np.array(a[i], np.float32)).to(device) for a in self.arrays]
            y = torch.from_numpy(np.array(self.labels[i], np.float32)).to(device)
            yield x, y


@torch.no_grad()
def predict(model, rows, device, batch=256):
    model.eval()
    logits, embeddings, order = [], [], []
    for s in range(0, len(rows.index), batch):
        i = rows.index[s:s + batch]
        x = [torch.from_numpy(np.array(a[i], np.float32)).to(device) for a in rows.arrays]
        z, e = model(*x)
        logits.append(z.squeeze(1).float().cpu())
        embeddings.append(e.float().cpu())
        order.append(i)
    return torch.cat(logits).numpy(), torch.cat(embeddings).numpy()


def fit(model, train, val, cfg, device, tracker, checkpoint, seed=0, augment=None, quiet=False):
    model.to(device)
    opt = torch.optim.AdamW(model.parameters(), lr=cfg["lr"], weight_decay=cfg.get("weight_decay", 0.01))
    accumulate = cfg.get("accumulate", 1)
    amp = bool(cfg.get("amp")) and device.type == "mps"
    scaler = torch.amp.GradScaler("mps", enabled=amp)
    rng = np.random.default_rng(seed)
    best, stale, start = float("inf"), 0, 0
    if checkpoint.exists():  # resume an interrupted run
        state = torch.load(checkpoint, map_location=device, weights_only=True)
        model.load_state_dict(state["model"])
        opt.load_state_dict(state["optimizer"])
        best, start = state["best"], state["epoch"] + 1
    best_weights = {k: v.detach().clone() for k, v in model.state_dict().items()}
    for epoch in range(start, cfg["epochs"]):
        model.train()
        total, count = 0.0, 0
        opt.zero_grad()
        for step, (x, y) in enumerate(train.batches(cfg["batch"], device, rng)):
            if augment:
                x = augment(x)
            with torch.autocast(device.type, dtype=torch.float16, enabled=amp):
                z, _ = model(*x)
            loss = F.binary_cross_entropy_with_logits(z.squeeze(1).float(), y)
            scaler.scale(loss / accumulate).backward()
            if (step + 1) % accumulate == 0:
                scaler.step(opt)
                scaler.update()
                opt.zero_grad()
            total, count = total + loss.item() * len(y), count + len(y)
        z, _ = predict(model, val, device)
        val_loss = F.binary_cross_entropy_with_logits(torch.from_numpy(z), torch.from_numpy(val.labels[val.index].astype(np.float32))).item()
        tracker.log(epoch=epoch, train=total / max(count, 1), validation=val_loss)
        if not quiet:
            print(f"  epoch {epoch:02d} train {total / max(count, 1):.4f} val {val_loss:.4f}", flush=True)
        if val_loss < best - 1e-4:
            best, stale = val_loss, 0
            best_weights = {k: v.detach().clone() for k, v in model.state_dict().items()}
        else:
            stale += 1
        torch.save({"model": model.state_dict(), "optimizer": opt.state_dict(), "best": best, "epoch": epoch}, checkpoint)
        if stale >= cfg["patience"]:
            break
    model.load_state_dict(best_weights)
    return model


def temperature_scale(logits, labels):
    """One-parameter probability calibration fitted on validation participants."""
    from scipy.optimize import minimize_scalar

    def nll(t):
        z = logits / t
        return float(np.mean(np.logaddexp(0, z) - labels * z))

    return float(minimize_scalar(nll, bounds=(0.25, 10), method="bounded").x)


def ood_and_projection(train_embeddings, val_embeddings):
    mean = train_embeddings.mean(0)
    precision = 1 / (train_embeddings.var(0) + 1e-3)

    def distance(e):
        return np.sqrt((((e - mean) ** 2) * precision).mean(1))

    threshold = float(np.percentile(distance(val_embeddings), 99.5) * 1.25)
    _, _, vt = np.linalg.svd(train_embeddings - mean, full_matrices=False)
    return {"oodMean": mean.tolist(), "oodPrecision": precision.tolist(), "oodThreshold": threshold, "pca": vt[:2].tolist()}
