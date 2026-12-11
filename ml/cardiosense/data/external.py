"""Streaming loaders for the larger or access-controlled datasets. Each yields
(ppg[750], accel[3,750] | zeros, subject_id) windows without holding a dataset in memory."""
from pathlib import Path

import numpy as np

from ..dsp import window_inputs


def mimic3(records=2, minutes=2, directory="p00/p000052"):
    """MIMIC-III Waveform Database Matched Subset, streamed from PhysioNet. No accelerometer."""
    import urllib.request

    import wfdb
    base = f"mimic3wdb-matched/1.0/{directory}"
    index = Path(directory).name
    listing = urllib.request.urlopen(f"https://physionet.org/files/{base}/RECORDS", timeout=60).read().decode().split()
    segments = []
    for master in (r for r in listing if r.startswith(index) and not r.endswith("n")):
        header = wfdb.rdheader(master, pn_dir=base)
        segments += [(s, n) for s, n in zip(header.seg_name, header.seg_len) if s != "~" and "layout" not in s and n > 125 * 60]
    done = 0
    for segment, length in segments:
        if done >= records:
            return
        head = wfdb.rdheader(segment, pn_dir=base)
        if "PLETH" not in head.sig_name:
            continue
        rec = wfdb.rdrecord(segment, pn_dir=base, sampto=min(length, int(head.fs * 60 * minutes)), channel_names=["PLETH"])
        for ppg, acc, conc, _ in window_inputs(rec.p_signal[:, 0], None, rec.fs):
            if conc >= 0.25:
                yield ppg, acc, directory
        done += 1


def pulsedb(folder):
    """PulseDB per-subject .mat (HDF5) files: Subj_Wins/PPG_F at 125 Hz, 10 s windows, joined per subject."""
    import h5py
    for path in sorted(Path(folder).glob("*.mat")):
        with h5py.File(path, "r") as f:
            wins = f["Subj_Wins"]
            refs = np.asarray(wins["PPG_F"]).ravel()
            signal = np.concatenate([np.asarray(f[r]).ravel() for r in refs[:60]])
        for ppg, acc, conc, _ in window_inputs(signal, None, 125):
            yield ppg, acc, path.stem


def vitaldb(case_ids, accept_terms=False):
    """VitalDB PLETH track. You must read and accept https://vitaldb.net/dataset/ yourself first."""
    if not accept_terms:
        raise PermissionError("Read the VitalDB data use agreement, then pass accept_terms=True.")
    import vitaldb as vdb  # pip install vitaldb
    for case in case_ids:
        x = vdb.load_case(case, ["SNUADC/PLETH"], 1 / 100)[:, 0]
        for ppg, acc, conc, _ in window_inputs(x, None, 100):
            if conc >= 0.25:
                yield ppg, acc, str(case)


def aurora_bp(folder, fs=500):
    """Aurora-BP after approval: per-measurement TSVs with columns t, optical, accel_x, accel_y, accel_z."""
    for path in sorted(Path(folder).rglob("*.tsv")):
        data = np.genfromtxt(path, delimiter="\t", names=True)
        accel = [data[c] for c in ("accel_x", "accel_y", "accel_z")]
        for ppg, acc, conc, _ in window_inputs(data["optical"], accel, fs):
            yield ppg, acc, path.parent.name
