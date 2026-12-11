"""Compare one training step of a compact PPG CNN in MLX and in PyTorch/MPS (same layers and batch)."""
import json
import time

import numpy as np

from cardiosense.common import RUNS

BATCH, STEPS, CHANNELS = 128, 30, (32, 64, 128, 256)


def torch_run(x, y):
    import torch
    from torch import nn
    torch.manual_seed(0)
    layers, inp = [], 1
    for c in CHANNELS:
        layers += [nn.Conv1d(inp, c, 7, 2, 3), nn.GELU()]
        inp = c

    class Net(nn.Module):
        def __init__(s):
            super().__init__()
            s.body, s.head = nn.Sequential(*layers), nn.Linear(inp, 1)

        def forward(s, v):
            return s.head(s.body(v).mean(2))[:, 0]

    d = torch.device("mps")
    net = Net().to(d)
    opt = torch.optim.AdamW(net.parameters(), 1e-3)
    xt, yt = torch.from_numpy(x).to(d), torch.from_numpy(y).to(d)
    for step in range(STEPS + 5):
        if step == 5:
            torch.mps.synchronize()
            start = time.perf_counter()
        opt.zero_grad()
        loss = nn.functional.binary_cross_entropy_with_logits(net(xt), yt)
        loss.backward()
        opt.step()
    torch.mps.synchronize()
    return (time.perf_counter() - start) / STEPS * 1000, torch.mps.driver_allocated_memory() / 1e6


def mlx_run(x, y):
    import mlx.core as mx
    import mlx.nn as nn
    import mlx.optimizers as optim

    class Net(nn.Module):
        def __init__(s):
            super().__init__()
            inp, s.convs = 1, []
            for c in CHANNELS:
                s.convs.append(nn.Conv1d(inp, c, 7, 2, 3))
                inp = c
            s.head = nn.Linear(inp, 1)

        def __call__(s, v):
            for conv in s.convs:
                v = nn.gelu(conv(v))
            return s.head(v.mean(axis=1))[:, 0]

    mx.random.seed(0)
    net = Net()
    opt = optim.AdamW(1e-3)
    xm, ym = mx.array(x.transpose(0, 2, 1)), mx.array(y)
    grad = nn.value_and_grad(net, lambda m: nn.losses.binary_cross_entropy(m(xm), ym, with_logits=True))
    for step in range(STEPS + 5):
        if step == 5:
            start = time.perf_counter()
        _, g = grad(net)
        opt.update(net, g)
        mx.eval(net.parameters(), opt.state)
    return (time.perf_counter() - start) / STEPS * 1000, mx.get_peak_memory() / 1e6


if __name__ == "__main__":
    rng = np.random.default_rng(0)
    x = rng.standard_normal((BATCH, 1, 750)).astype(np.float32)
    y = rng.integers(0, 2, BATCH).astype(np.float32)
    out = {}
    for name, fn in (("pytorch_mps", torch_run), ("mlx", mlx_run)):
        ms, mb = fn(x, y)
        out[name] = {"msPerStep": round(ms, 2), "memoryMB": round(mb, 1)}
    print(json.dumps(out))
    RUNS.mkdir(exist_ok=True)
    (RUNS / "mlx_vs_mps.json").write_text(json.dumps(out, indent=2))
