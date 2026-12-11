"""Shared paths, seeding, subject-level splitting and experiment tracking."""
import json
import platform
import random
import time
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parent.parent
DATA = ROOT / "data"
RUNS = ROOT / "runs"
FS = 50
WINDOW = 750


def config(path=None):
    return json.loads(Path(path or ROOT / "configs/default.json").read_text())


def seed_everything(seed):
    random.seed(seed)
    np.random.seed(seed)
    import torch
    torch.manual_seed(seed)


def device():
    import torch
    return torch.device("mps" if torch.backends.mps.is_available() else "cpu")


def subject_split(subjects, seed=7, fractions=(0.7, 0.15, 0.15)):
    """Split *participants*, never windows. Returns three boolean masks over rows."""
    subjects = np.asarray(subjects)
    unique = np.unique(subjects)
    np.random.default_rng(seed).shuffle(unique)
    a = int(round(fractions[0] * len(unique)))
    b = a + int(round(fractions[1] * len(unique)))
    parts = (unique[:a], unique[a:b], unique[b:])
    return tuple(np.isin(subjects, p) for p in parts)


class Tracker:
    """Append-only JSONL experiment log, one directory per run."""

    def __init__(self, name, cfg):
        self.dir = RUNS / f"{time.strftime('%Y%m%d-%H%M%S')}-{name}"
        self.dir.mkdir(parents=True, exist_ok=True)
        import torch
        meta = {"config": cfg, "torch": torch.__version__, "machine": platform.machine(), "python": platform.python_version()}
        (self.dir / "config.json").write_text(json.dumps(meta, indent=2))
        self.history = []

    def log(self, **row):
        self.history.append(row)
        with open(self.dir / "metrics.jsonl", "a") as f:
            f.write(json.dumps(row) + "\n")

    def plot(self, keys, title):
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        fig, ax = plt.subplots(figsize=(6, 3.5))
        for k in keys:
            ax.plot([r["epoch"] for r in self.history], [r[k] for r in self.history], label=k)
        ax.set_title(title)
        ax.set_xlabel("epoch")
        ax.set_ylabel("loss")
        ax.legend()
        fig.tight_layout()
        fig.savefig(self.dir / "loss.png", dpi=130)
        plt.close(fig)
