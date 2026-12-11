"""PhysioNet Pulse Transit Time PPG: synchronized wrist-style PPG + accelerometer from 22 healthy people.
Records are streamed one at a time, reduced to 50 Hz windows, and the raw signal is not kept."""
import numpy as np

from ..common import DATA
from ..dsp import window_inputs

DB = "pulse-transit-time-ppg/1.1.0"
OUT = DATA / "ptt_ppg.npz"


def build(activities=("sit", "walk", "run"), subjects=22, channel="pleth_2", log=print):
    if OUT.exists():
        return
    import wfdb
    ppg, acc, who = [], [], []
    for s in range(1, subjects + 1):
        for activity in activities:
            name = f"s{s}_{activity}"
            try:
                rec = wfdb.rdrecord(name, pn_dir=DB)
            except Exception as e:  # network or missing record: skip, report
                log(f"skip {name}: {e}")
                continue
            names = rec.sig_name
            x = rec.p_signal
            # Headers say "g" but the magnitude is ~9.8-12, i.e. m/s^2.
            channels = [x[:, names.index(c)] / 9.81 for c in ("a_x", "a_y", "a_z")]
            n = 0
            # raw optical intensity is inverted: more blood, less light
            for p, a, conc, _ in window_inputs(-x[:, names.index(channel)], channels, rec.fs):
                if conc >= 0.25:  # drop segments with no recognisable pulse
                    ppg.append(p)
                    acc.append(a)
                    who.append(s)
                    n += 1
            log(f"{name}: {n} windows")
    if not ppg:
        raise RuntimeError("no Pulse Transit Time PPG records could be read")
    DATA.mkdir(exist_ok=True)
    np.savez_compressed(OUT, ppg=np.stack(ppg)[:, None], accel=np.stack(acc), subject=np.array(who))


def load():
    d = np.load(OUT)
    return d["ppg"], d["accel"], d["subject"]
