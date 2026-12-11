"""SciPy mirror of CardioKit/DSP.swift, for datasets that do not pass through the Swift generator."""
import numpy as np
from scipy.signal import butter, resample_poly, sosfiltfilt

from .common import FS, WINDOW

PAD = 150


def biquad_filtfilt(x, cutoff, fs, kind):
    sos = butter(2, cutoff, btype=kind, fs=fs, output="sos")
    return sosfiltfilt(sos, x, padtype="odd", padlen=min(PAD, len(x) - 1))


def bandpass(x, fs=FS, low=0.5, high=8.0):
    return biquad_filtfilt(biquad_filtfilt(np.asarray(x, float), low, fs, "highpass"), high, fs, "lowpass")


def normalize(x):
    x = np.asarray(x, float)
    sd = x.std()
    return (x - x.mean()) / sd if sd > 1e-9 else np.zeros_like(x)


def fill_gaps(x):
    x = np.asarray(x, float).copy()
    good = np.isfinite(x)
    if not good.any():
        return np.zeros_like(x)
    x[~good] = np.interp(np.flatnonzero(~good), np.flatnonzero(good), x[good])
    return x


def resample(x, fs_in, fs_out=FS):
    from math import gcd
    a, b = int(round(fs_out)), int(round(fs_in))
    g = gcd(a, b)
    return resample_poly(x, a // g, b // g)


def spectral_concentration(x, fs=FS):
    n = 2048
    p = np.abs(np.fft.rfft(x[:n] * np.hanning(min(len(x), n)), n)) ** 2
    f = np.fft.rfftfreq(n, 1 / fs)
    band = (f >= 0.5) & (f <= 8)
    card = (f >= 0.7) & (f <= 3.5)
    if p[band].sum() <= 0:
        return 0.0
    top = f[card][np.argmax(p[card])]
    near = band & np.any([np.abs(f - k * top) <= 0.2 for k in (1, 2, 3)], axis=0)
    return float(p[near].sum() / p[band].sum())


def window_inputs(ppg, accel, fs_in, hop=WINDOW // 2):
    """Yield (ppg[750], accel[3,750], concentration, motion_rms) from synchronized raw channels."""
    ppg = resample(fill_gaps(ppg), fs_in)
    acc = np.stack([resample(fill_gaps(a), fs_in) for a in accel]) if accel is not None else None
    for s in range(0, len(ppg) - WINDOW + 1, hop):
        seg = bandpass(ppg[s:s + WINDOW])
        a = np.zeros((3, WINDOW))
        rms = 0.0
        if acc is not None:
            a = acc[:, s:s + WINDOW]
            rms = float(np.linalg.norm(a, axis=0).std())
            a = (a - a.mean(axis=1, keepdims=True)) / 0.5
        yield normalize(seg).astype(np.float32), a.astype(np.float32), spectral_concentration(seg), rms
