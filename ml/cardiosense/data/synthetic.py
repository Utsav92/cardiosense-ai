"""Streaming reader for the shards written by the Swift generator (memory-mapped, never fully loaded)."""
import subprocess

import numpy as np

from ..common import DATA, ROOT, WINDOW

OUT = DATA / "synthetic"


def generate(subjects, seed):
    if (OUT / "meta.csv").exists():
        return
    subprocess.run(["swift", "run", "-c", "release", "--package-path", str(ROOT.parent / "CardioKit"),
                    "cardio-gen", str(OUT), str(subjects), str(seed)], check=True)


def table(name):
    return np.genfromtxt(OUT / name, delimiter=",", names=True)


def waveforms():
    meta = table("meta.csv")
    n = len(meta)
    ppg = np.memmap(OUT / "ppg.f32", np.float32, "r", shape=(n, 1, WINDOW))
    accel = np.memmap(OUT / "accel.f32", np.float32, "r", shape=(n, 3, WINDOW))
    height = ((meta["height"] - 170) / 10).astype(np.float32)[:, None]
    mask = np.stack([np.ones(n), meta["has_accel"], np.ones(n)], axis=1).astype(np.float32)
    return ppg, accel, height, mask, meta


def daily():
    meta = table("daily_meta.csv")
    x = np.fromfile(OUT / "daily.f32", np.float32).reshape(len(meta), 14, 10)
    return x, meta
