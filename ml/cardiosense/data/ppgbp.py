"""PPG-BP (Liang et al., Sci Data 2018): 219 people, 2.1 s fingertip PPG at 1 kHz, cuff BP, height."""
import io
import zipfile

import numpy as np

from ..common import DATA
from ..dsp import bandpass, normalize, resample

DIR = DATA / "raw/ppgbp"
FILES = {"ppgbp.zip": "https://ndownloader.figshare.com/files/9441097"}


def download():
    from urllib.request import urlretrieve
    DIR.mkdir(parents=True, exist_ok=True)
    for name, url in FILES.items():
        if not (DIR / name).exists():
            urlretrieve(url, DIR / name)


def labels():
    import openpyxl
    with zipfile.ZipFile(DIR / "ppgbp.zip") as z:
        book = io.BytesIO(z.read("Data File/PPG-BP dataset.xlsx"))
    sheet = openpyxl.load_workbook(book, read_only=True).active
    rows = list(sheet.iter_rows(values_only=True))
    head_i = next(i for i, r in enumerate(rows) if r and any("subject_ID" in str(c) for c in r))
    head = [str(c) for c in rows[head_i]]

    def col(key):
        return next(i for i, h in enumerate(head) if key.lower() in h.lower())

    ids, sex, age, height, sbp, dbp = (col(k) for k in ("subject_ID", "Sex", "Age", "Height", "Systolic", "Diastolic"))
    out = {}
    for r in rows[head_i + 1:]:
        if r[ids] is None:
            continue
        out[int(r[ids])] = dict(sex=str(r[sex]), age=float(r[age]), height=float(r[height]),
                                sbp=float(r[sbp]), dbp=float(r[dbp]))
    return out


def load():
    """Returns ppg[N,1,L], height[N,1], label[N], subject[N], info dict."""
    download()
    info = labels()
    ppg, subject, concentration = [], [], []
    with zipfile.ZipFile(DIR / "ppgbp.zip") as z:  # read in memory, nothing is extracted
        for name in sorted(z.namelist()):
            if "0_subject" not in name or not name.endswith(".txt"):
                continue
            sid = int(name.rsplit("/", 1)[1].split("_")[0])
            if sid not in info:
                continue
            x = np.array(z.read(name).decode().split(), dtype=float)
            y = resample(x, 1000)
            y = y[:100] if len(y) >= 100 else np.pad(y, (0, 100 - len(y)), "edge")
            ppg.append(normalize(bandpass(y)).astype(np.float32))
            subject.append(sid)
    subject = np.array(subject)
    label = np.array([int(info[s]["sbp"] >= 140 or info[s]["dbp"] >= 90) for s in subject])
    height = np.array([[(info[s]["height"] - 170) / 10] for s in subject], np.float32)
    return np.stack(ppg)[:, None], height, label, subject, info
