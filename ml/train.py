"""Reproducible end-to-end training.

    python train.py all            # synthetic data -> PTT pretraining -> Model A -> Model B -> PPG-BP
    python train.py waveform       # any single stage: data | pretrain | waveform | healthkit | ppgbp
"""
import json
import sys

import numpy as np
import torch

from cardiosense import metrics
from cardiosense.common import RUNS, Tracker, config, device, seed_everything, subject_split
from cardiosense.data import ppgbp, ptt_ppg, synthetic
from cardiosense.engine import Rows, fit, ood_and_projection, predict, temperature_scale
from cardiosense.models import DailyGRU, WaveformModel, info_nce, parameter_count

OUT = RUNS / "latest"
sigmoid = lambda z: 1 / (1 + np.exp(-z))


def save_json(name, value):
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / name).write_text(json.dumps(value, indent=1))


def pretrain(cfg):
    """Contrastive pretraining of the two encoders on real synchronized PPG + accelerometer (PTT-PPG)."""
    seed_everything(cfg["seed"])
    ptt_ppg.build()
    ppg, accel, subject = ptt_ppg.load()
    train, val, _ = subject_split(subject, cfg["seed"], (0.8, 0.2, 0.0))
    d, p = device(), cfg["pretrain"]
    model = WaveformModel().to(d)
    heads = torch.nn.ModuleList([torch.nn.Linear(128, 64), torch.nn.Linear(128, 64)]).to(d)
    opt = torch.optim.AdamW(list(model.ppg.parameters()) + list(model.motion.parameters()) + list(heads.parameters()), lr=p["lr"])
    tracker = Tracker("pretrain", cfg)
    rng = np.random.default_rng(cfg["seed"])

    def run(index, learn):
        model.train(learn)
        order = rng.permutation(index) if learn else index
        total, n = 0.0, 0
        for s in range(0, len(order) - 7, p["batch"]):
            i = order[s:s + p["batch"]]
            a = heads[0](model.ppg(torch.from_numpy(ppg[i]).to(d)).mean(1))
            b = heads[1](model.motion(torch.from_numpy(accel[i]).to(d)).mean(1))
            loss = info_nce(a, b, p["temperature"])
            if learn:
                opt.zero_grad()
                loss.backward()
                opt.step()
            # report loss relative to chance, log(batch), so small last batches are comparable
            total, n = total + loss.item() / np.log(len(i)) * len(i), n + len(i)
        return total / n

    best, weights = float("inf"), None
    for epoch in range(p["epochs"]):
        a = run(np.flatnonzero(train), True)
        with torch.no_grad():
            b = run(np.flatnonzero(val), False)
        tracker.log(epoch=epoch, train=a, validation=b)
        print(f"  pretrain {epoch:02d} train {a:.3f} val {b:.3f}  (1.0 = chance)", flush=True)
        if b < best:
            best = b
            weights = {k: v.cpu().clone() for k, v in model.state_dict().items() if k.startswith(("ppg.", "motion."))}
    tracker.plot(["train", "validation"], "InfoNCE / log(batch), PTT-PPG")
    OUT.mkdir(parents=True, exist_ok=True)
    torch.save(weights, OUT / "pretrained.pt")
    save_json("pretrain.json", {"title": "InfoNCE pretraining (÷ chance)", "train": [r["train"] for r in tracker.history],
                                "validation": [r["validation"] for r in tracker.history],
                                "windows": int(len(subject)), "participants": int(len(np.unique(subject)))})


def load_pretrained(model):
    path = OUT / "pretrained.pt"
    if path.exists():
        model.load_state_dict(torch.load(path, weights_only=True), strict=False)
        return True
    return False


def augment(x):
    ppg, accel, height, mask = x
    b = len(ppg)
    ppg = ppg + 0.03 * torch.randn_like(ppg)
    # random modality dropout teaches the model to cope with missing accelerometer or height
    keep = (torch.rand(b, 3, device=ppg.device) > torch.tensor([0.0, 0.15, 0.15], device=ppg.device)).float()
    mask = mask * keep
    accel = accel * mask[:, 1:2, None]
    return [ppg, accel, height * mask[:, 2:3], mask]


def waveform(cfg):
    seed_everything(cfg["seed"])
    synthetic.generate(cfg["synthetic_subjects"], cfg["seed"])
    ppg, accel, height, mask, meta = synthetic.waveforms()
    subject, label = meta["subject"].astype(int), meta["label"].astype(np.float32)
    train, val, test = (np.flatnonzero(m) for m in subject_split(subject, cfg["seed"]))
    arrays = [ppg, accel, height, mask]
    model = WaveformModel()
    pretrained = load_pretrained(model)
    print(f"Model A: {parameter_count(model):,} parameters, pretrained encoders: {pretrained}")
    d = device()
    tracker = Tracker("waveform", cfg)
    model = fit(model, Rows(arrays, label, train), Rows(arrays, label, val), cfg["waveform"], d, tracker,
                tracker.dir / "checkpoint.pt", cfg["seed"], augment)
    tracker.plot(["train", "validation"], "Model A (synthetic labels)")
    val_z, val_e = predict(model, Rows(arrays, label, val), d)
    temperature = temperature_scale(val_z, label[val])
    _, train_e = predict(model, Rows(arrays, label, train[::3]), d)
    test_z, _ = predict(model, Rows(arrays, label, test), d)
    prob = sigmoid(test_z / temperature)
    evaluation = metrics.evaluate(
        "Model A · synthetic test", "Synthetic generator, held-out synthetic participants", "synthetic",
        prob, label[test], subject[test],
        "Measures only whether the network recovers an arbitrary synthetic latent. Says nothing about hypertension.")
    m = meta[test]
    evaluation["subgroups"] = metrics.subgroups(prob, label[test], subject[test], {
        "with accelerometer": m["has_accel"] == 1, "without accelerometer": m["has_accel"] == 0,
        "height < 170 cm": m["height"] < 170, "height >= 170 cm": m["height"] >= 170,
        "SQI >= 0.85": m["sqi"] >= 0.85, "SQI < 0.85": m["sqi"] < 0.85,
        "resting (motion < 0.02 g)": m["motion"] < 0.02, "some motion": m["motion"] >= 0.02,
    })
    OUT.mkdir(parents=True, exist_ok=True)
    torch.save(model.cpu().state_dict(), OUT / "waveform.pt")
    save_json("waveform.json", {
        "evaluation": evaluation, "temperature": temperature, "parameters": parameter_count(model),
        "pretrained": pretrained, **ood_and_projection(train_e, val_e),
        "curve": {"title": "Model A loss", "train": [r["train"] for r in tracker.history],
                  "validation": [r["validation"] for r in tracker.history]}})


def healthkit(cfg):
    """Model B: logistic regression and gradient-boosted trees as baselines against a small GRU."""
    from sklearn.ensemble import HistGradientBoostingClassifier
    from sklearn.linear_model import LogisticRegression
    seed_everything(cfg["seed"])
    synthetic.generate(cfg["synthetic_subjects"], cfg["seed"])
    x, meta = synthetic.daily()
    subject, label = meta["subject"].astype(int), meta["label"].astype(np.float32)
    train, val, test = (np.flatnonzero(m) for m in subject_split(subject, cfg["seed"]))

    def summary(a):
        values, present = a[:, :, :5], a[:, :, 5:]
        n = present.sum(1)
        mean = (values * present).sum(1) / np.maximum(n, 1)
        sd = np.sqrt(((values - mean[:, None]) ** 2 * present).sum(1) / np.maximum(n, 1))
        return np.concatenate([mean, sd, n / 14], axis=1)

    flat = summary(x)
    baselines = []
    for name, clf in (("Logistic regression", LogisticRegression(max_iter=2000)),
                      ("Gradient-boosted trees", HistGradientBoostingClassifier(max_depth=3, learning_rate=0.05, max_iter=200,
                                                                              random_state=cfg["seed"]))):
        clf.fit(flat[train], label[train])
        prob = clf.predict_proba(flat[test])[:, 1]
        baselines.append(metrics.evaluate(f"Model B baseline · {name}", "Synthetic daily summaries", "synthetic",
                                          prob, label[test], subject[test], "Synthetic labels; pipeline check only."))
    model = DailyGRU()
    tracker = Tracker("healthkit", cfg)
    d = device()
    model = fit(model, Rows([x], label, train), Rows([x], label, val), cfg["healthkit"], d, tracker,
                tracker.dir / "checkpoint.pt", cfg["seed"], quiet=True)
    tracker.plot(["train", "validation"], "Model B GRU (synthetic labels)")
    val_z, val_e = predict(model, Rows([x], label, val), d)
    temperature = temperature_scale(val_z, label[val])
    _, train_e = predict(model, Rows([x], label, train), d)
    test_z, _ = predict(model, Rows([x], label, test), d)
    gru = metrics.evaluate("Model B · GRU (shipped)", "Synthetic daily summaries", "synthetic",
                           sigmoid(test_z / temperature), label[test], subject[test],
                           "Independent of Model A. Synthetic labels; no clinical meaning.")
    torch.save(model.cpu().state_dict(), OUT / "healthkit.pt")
    save_json("healthkit.json", {
        "evaluations": [gru] + baselines, "temperature": temperature, "parameters": parameter_count(model),
        **ood_and_projection(train_e, val_e),
        "curve": {"title": "Model B loss", "train": [r["train"] for r in tracker.history],
                  "validation": [r["validation"] for r in tracker.history]}})


def ppg_bp(cfg):
    """Real labelled data: participant-level stratified 5-fold CV on PPG-BP (2.1 s fingertip PPG)."""
    from sklearn.linear_model import LogisticRegression
    from sklearn.model_selection import StratifiedKFold, train_test_split
    from sklearn.pipeline import make_pipeline
    from sklearn.preprocessing import StandardScaler
    seed_everything(cfg["seed"])
    p = cfg["ppgbp"]
    ppg, height, label, subject, info = ppgbp.load()
    ids = np.unique(subject)
    y_id = np.array([label[subject == i][0] for i in ids])
    n = len(subject)
    accel = np.zeros((n, 3, ppg.shape[2]), np.float32)
    mask = np.tile(np.array([1, 0, 1], np.float32), (n, 1))
    arrays = [ppg, accel, height, mask]
    d = device()
    prob = {"cnn": np.zeros(n), "scratch": np.zeros(n), "height": np.zeros(n), "age": np.zeros(n)}
    who = np.array([[info[s]["height"], info[s]["age"]] for s in subject])
    folds = StratifiedKFold(p["folds"], shuffle=True, random_state=cfg["seed"])
    for fold, (a, b) in enumerate(folds.split(ids, y_id)):
        fit_ids, val_ids = train_test_split(ids[a], test_size=0.2, stratify=y_id[a], random_state=cfg["seed"])
        train, val, test = (np.flatnonzero(np.isin(subject, s)) for s in (fit_ids, val_ids, ids[b]))
        for name, use_pretrained in (("cnn", True), ("scratch", False)):
            seed_everything(cfg["seed"] + fold)
            model = WaveformModel()
            if use_pretrained:
                load_pretrained(model)
            tracker = Tracker(f"ppgbp-{name}-fold{fold}", cfg)
            model = fit(model, Rows(arrays, label.astype(np.float32), train), Rows(arrays, label.astype(np.float32), val),
                        p, d, tracker, tracker.dir / "checkpoint.pt", cfg["seed"], quiet=True)
            vz, _ = predict(model, Rows(arrays, label, val), d)
            t = temperature_scale(vz, label[val])
            tz, _ = predict(model, Rows(arrays, label, test), d)
            prob[name][test] = sigmoid(tz / t)
            (tracker.dir / "checkpoint.pt").unlink(missing_ok=True)  # keep disk use small
        for name, columns in (("height", [0]), ("age", [1])):
            clf = make_pipeline(StandardScaler(), LogisticRegression()).fit(who[train][:, columns], label[train])
            prob[name][test] = clf.predict_proba(who[test][:, columns])[:, 1]
        print(f"  fold {fold + 1}/{p['folds']} done", flush=True)
    note = ("Retrospective, 2.1 s fingertip PPG, single-visit cuff labels (SBP>=140 or DBP>=90). "
            "Not wrist PPG, not ambulatory BP, not prospective, and not the bundled demo model.")
    results = []
    for key, title in (("cnn", "PPG-BP · CNN, PTT-pretrained"), ("scratch", "PPG-BP · CNN, from scratch"),
                       ("height", "PPG-BP · height-only baseline"), ("age", "PPG-BP · age-only baseline")):
        r = metrics.evaluate(title, "PPG-BP (figshare 5459299), pooled out-of-fold", "retrospective",
                             prob[key], label, subject, note)
        r["subgroups"] = metrics.subgroups(prob[key], label, subject, {
            "female": np.array([info[s]["sex"].strip().lower().startswith("f") for s in subject]),
            "male": np.array([info[s]["sex"].strip().lower().startswith("m") for s in subject]),
            "age < 60": who[:, 1] < 60, "age >= 60": who[:, 1] >= 60})
        results.append(r)
        print(title, {m["name"]: m["value"] for m in r["metrics"] if m["name"] in ("AUROC", "Sensitivity", "Specificity")})
    save_json("ppgbp.json", {"evaluations": results, "participants": int(len(ids)), "positives": int(y_id.sum())})


STAGES = {"pretrain": pretrain, "waveform": waveform, "healthkit": healthkit, "ppgbp": ppg_bp}

if __name__ == "__main__":
    cfg = config()
    stage = sys.argv[1] if len(sys.argv) > 1 else "all"
    if stage == "data":
        synthetic.generate(cfg["synthetic_subjects"], cfg["seed"])
        ptt_ppg.build()
        ppgbp.download()
    else:
        for name in (STAGES if stage == "all" else [stage]):
            print(f"== {name}", flush=True)
            STAGES[name](cfg)
