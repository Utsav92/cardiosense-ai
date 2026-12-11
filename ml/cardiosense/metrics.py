"""Participant-level evaluation with bootstrap confidence intervals."""
import numpy as np
from sklearn.metrics import average_precision_score, brier_score_loss, roc_auc_score


def by_participant(prob, label, subject):
    ids = np.unique(subject)
    p = np.array([prob[subject == i].mean() for i in ids])
    y = np.array([label[subject == i][0] for i in ids])
    return p, y.astype(int), ids


def point(y, p, threshold=0.5):
    hat = p >= threshold
    tp, fp = int((hat & (y == 1)).sum()), int((hat & (y == 0)).sum())
    fn, tn = int((~hat & (y == 1)).sum()), int((~hat & (y == 0)).sum())
    div = lambda a, b: a / b if b else float("nan")
    sens, spec, prec = div(tp, tp + fn), div(tn, tn + fp), div(tp, tp + fp)
    both = len(np.unique(y)) == 2
    return {
        "Sensitivity": sens, "Specificity": spec, "Precision": prec, "Recall": sens,
        "F1": div(2 * tp, 2 * tp + fp + fn),
        "AUROC": roc_auc_score(y, p) if both else float("nan"),
        "AUPRC": average_precision_score(y, p) if both else float("nan"),
        "Brier": brier_score_loss(y, p),
        "False-positive rate": div(fp, fp + tn), "False-negative rate": div(fn, fn + tp),
    }, [tn, fp, fn, tp]


def calibration(y, p, bins=8):
    edges = np.linspace(0, 1, bins + 1)
    out = []
    for lo, hi in zip(edges[:-1], edges[1:]):
        m = (p >= lo) & (p < hi if hi < 1 else p <= hi)
        if m.sum():
            out.append({"predicted": float(p[m].mean()), "observed": float(y[m].mean()), "count": int(m.sum())})
    return out


def evaluate(title, dataset, kind, prob, label, subject, note, boot=1000, seed=0, threshold=0.5):
    p, y, _ = by_participant(prob, label, subject)
    values, confusion = point(y, p, threshold)
    rng = np.random.default_rng(seed)
    samples = {k: [] for k in values}
    for _ in range(boot):
        i = rng.integers(0, len(y), len(y))
        v, _ = point(y[i], p[i], threshold)
        for k in v:
            samples[k].append(v[k])

    def clean(x):
        return None if x is None or not np.isfinite(x) else round(float(x), 4)

    metrics = []
    for k, v in values.items():
        s = np.array(samples[k], float)
        s = s[np.isfinite(s)]
        lo, hi = np.percentile(s, [2.5, 97.5]) if len(s) else (np.nan, np.nan)
        if clean(v) is not None:
            metrics.append({"name": k, "value": clean(v), "low": clean(lo), "high": clean(hi)})
    return {"title": title, "dataset": dataset, "kind": kind, "participants": int(len(y)), "metrics": metrics,
            "confusion": confusion, "calibration": calibration(y, p), "note": note}


def subgroups(prob, label, subject, groups):
    """groups: {name: boolean row mask}. Reports AUROC / sensitivity / specificity where both classes exist."""
    out = {}
    for name, m in groups.items():
        if m.sum() == 0:
            continue
        p, y, _ = by_participant(prob[m], label[m], subject[m])
        if len(np.unique(y)) < 2:
            out[name] = {"participants": int(len(y)), "note": "single class, not evaluated"}
            continue
        v, _ = point(y, p)
        out[name] = {"participants": int(len(y)), "AUROC": round(v["AUROC"], 3),
                     "Sensitivity": round(v["Sensitivity"], 3), "Specificity": round(v["Specificity"], 3)}
    return out
