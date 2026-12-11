import numpy as np
import torch

from cardiosense import metrics
from cardiosense.common import subject_split
from cardiosense.data import REGISTRY, external
from cardiosense.dsp import bandpass, window_inputs
from cardiosense.engine import temperature_scale
from cardiosense.models import DailyGRU, WaveformModel, info_nce, parameter_count


def test_split_never_shares_participants():
    subjects = np.repeat(np.arange(50), 7)
    train, val, test = subject_split(subjects)
    sets = [set(subjects[m]) for m in (train, val, test)]
    assert not (sets[0] & sets[1] or sets[0] & sets[2] or sets[1] & sets[2])
    assert (train | val | test).all()


def test_model_size_and_missing_modalities():
    model = WaveformModel().eval()
    assert 1e6 <= parameter_count(model) <= 1e7
    ppg, acc, h = torch.randn(2, 1, 750), torch.randn(2, 3, 750), torch.zeros(2, 1)
    mask = torch.tensor([[1.0, 0, 0], [1, 0, 0]])
    with torch.no_grad():
        a, e = model(ppg, acc, h, mask)
        b, _ = model(ppg, acc * 100, h + 5, mask)  # masked inputs must not matter
    assert a.shape == (2, 1) and e.shape == (2, 128)
    assert torch.allclose(a, b)
    assert DailyGRU()(torch.zeros(3, 14, 10))[0].shape == (3, 1)


def test_info_nce_rewards_alignment():
    x = torch.randn(16, 8)
    assert info_nce(x, x) < info_nce(x, torch.randn(16, 8))


def test_metrics_aggregate_by_participant():
    subject = np.repeat(np.arange(40), 3)
    label = (subject % 2).astype(float)
    prob = np.where(label == 1, 0.9, 0.1)
    r = metrics.evaluate("t", "d", "synthetic", prob, label, subject, "", boot=50)
    values = {m["name"]: m["value"] for m in r["metrics"]}
    assert r["participants"] == 40 and r["confusion"] == [20, 0, 0, 20]
    assert values["AUROC"] == 1 and values["Sensitivity"] == 1 and values["False-positive rate"] == 0


def test_temperature_scaling_softens_overconfidence():
    rng = np.random.default_rng(0)
    p = rng.uniform(0.05, 0.95, 4000)
    y = (rng.uniform(size=4000) < p).astype(float)
    assert 2.5 < temperature_scale(3 * np.log(p / (1 - p)), y) < 3.5


def test_windows_are_fifteen_seconds():
    x = np.sin(2 * np.pi * 1.2 * np.arange(0, 30, 1 / 500))
    out = list(window_inputs(x, [x, x, x], 500))
    assert len(out) == 3 and out[0][0].shape == (750,) and out[0][1].shape == (3, 750)
    assert abs(bandpass(np.ones(750))).max() < 1e-6


def test_restricted_data_needs_explicit_acceptance():
    import pytest
    with pytest.raises(PermissionError):
        next(external.vitaldb([1]))
    assert {"pulsedb", "mimic3", "vitaldb", "ptt_ppg", "aurora_bp", "synthetic"} <= set(REGISTRY)
