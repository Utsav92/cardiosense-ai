"""Convert trained PyTorch weights to Core ML, check numerical parity, benchmark, and write the model card.

    python export_coreml.py
"""
import json
import resource
import shutil
import subprocess
import time
from datetime import date
from pathlib import Path

import coremltools as ct
import numpy as np
import torch

from cardiosense.common import ROOT, RUNS
from cardiosense.data import synthetic
from cardiosense.models import DailyGRU, WaveformModel

OUT = RUNS / "latest"
DEST = ROOT.parent / "CardioKit/Sources/CardioKit/Resources/Models"


def folder_mb(path):
    return sum(f.stat().st_size for f in Path(path).rglob("*") if f.is_file()) / 1e6


def convert(model, name, inputs, samples):
    model.eval()
    example = tuple(torch.from_numpy(samples[0][k]) for k in inputs)
    traced = torch.jit.trace(model, example)
    package = OUT / f"{name}.mlpackage"
    shutil.rmtree(package, ignore_errors=True)
    ml = ct.convert(traced, inputs=[ct.TensorType(name=k, shape=samples[0][k].shape, dtype=np.float32) for k in inputs],
                    outputs=[ct.TensorType(name="logit", dtype=np.float32), ct.TensorType(name="embedding", dtype=np.float32)],
                    convert_to="mlprogram", compute_precision=ct.precision.FLOAT32,
                    minimum_deployment_target=ct.target.iOS17, compute_units=ct.ComputeUnit.CPU_ONLY)
    ml.short_description = "SYNTHETIC-TRAINED research demo. Not clinically validated. No medical use."
    ml.save(str(package))

    error, latency = 0.0, []
    for s in samples:
        with torch.no_grad():
            z, e = model(*[torch.from_numpy(s[k]) for k in inputs])
        t = time.perf_counter()
        out = ml.predict(s)
        latency.append((time.perf_counter() - t) * 1000)
        error = max(error, float(np.abs(out["logit"] - z.numpy()).max()), float(np.abs(out["embedding"] - e.numpy()).max()))
    if error > 1e-3:
        raise SystemExit(f"{name}: Core ML differs from PyTorch by {error}")

    DEST.mkdir(parents=True, exist_ok=True)
    shutil.rmtree(DEST / f"{name}.mlmodelc", ignore_errors=True)
    subprocess.run(["xcrun", "coremlcompiler", "compile", str(package), str(DEST), "--platform", "ios",
                    "--deployment-target", "17.0"], check=True, capture_output=True)
    stats = {"parityMaxError": error, "sizeMB": folder_mb(DEST / f"{name}.mlmodelc"),
             "latencyMsMedian": float(np.median(latency[3:])), "latencyMsP95": float(np.percentile(latency[3:], 95))}
    print(name, json.dumps(stats))
    return stats


def main():
    ppg, accel, height, mask, _ = synthetic.waveforms()
    rows = np.linspace(0, len(ppg) - 1, 50).astype(int)
    samples = [{"ppg": np.array(ppg[i:i + 1]), "accel": np.array(accel[i:i + 1]),
                "height": height[i:i + 1].copy(), "mask": mask[i:i + 1].copy()} for i in rows]
    # exercise the missing-modality paths in the parity check
    for s in samples[::4]:
        s["mask"] = np.array([[1, 0, 0]], np.float32)
    a = WaveformModel()
    a.load_state_dict(torch.load(OUT / "waveform.pt", weights_only=True))
    wave_stats = convert(a, "WaveformDemo", ["ppg", "accel", "height", "mask"], samples)

    daily, _ = synthetic.daily()
    b = DailyGRU()
    b.load_state_dict(torch.load(OUT / "healthkit.pt", weights_only=True))
    hk_stats = convert(b, "HealthKitDemo", ["daily"], [{"daily": daily[i:i + 1].copy()} for i in range(50)])

    read = lambda n: json.loads((OUT / n).read_text())
    w, h, p, pre = read("waveform.json"), read("healthkit.json"), read("ppgbp.json"), read("pretrain.json")
    stamp = date.today().isoformat()

    def spec(m, stats, version, training):
        return {"version": version, "trainingData": training, "parameters": m["parameters"], "temperature": m["temperature"],
                "oodMean": m["oodMean"], "oodPrecision": m["oodPrecision"], "oodThreshold": m["oodThreshold"], "pca": m["pca"],
                "sizeMB": stats["sizeMB"], "parityMaxError": stats["parityMaxError"]}

    card = {
        "generated": stamp,
        "waveform": spec(w, wave_stats, f"A-synth-{stamp}",
                         f"Encoders pretrained with InfoNCE on {pre['participants']} healthy participants of PhysioNet "
                         "Pulse Transit Time PPG (ODbL); classifier trained on SYNTHETIC labels only."),
        "healthKit": spec(h, hk_stats, f"B-synth-{stamp}", "SYNTHETIC daily summaries and SYNTHETIC labels only."),
        "evaluations": [w["evaluation"]] + h["evaluations"] + p["evaluations"],
        "curves": [{k: c[k] for k in ("title", "train", "validation")} for c in (pre, w["curve"], h["curve"])],
    }
    (DEST / "model_card.json").write_text(json.dumps(card))
    peak = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1e6  # bytes on macOS
    (OUT / "benchmark.json").write_text(json.dumps({"waveform": wave_stats, "healthkit": hk_stats,
                                                    "peakProcessMemoryMB": peak, "host": "Mac, CPU only"}, indent=2))
    print(f"model card written; peak process memory {peak:.0f} MB")


if __name__ == "__main__":
    main()
