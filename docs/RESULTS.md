# Measured results

All numbers come from `ml/train.py` and `ml/export_coreml.py` on 2026-12-11. Metrics are per participant;
brackets are 95 % bootstrap intervals. Full metrics, calibration bins, confusion matrices and subgroups are in
`ml/runs/latest/*.json`, and the app shows them under AI Research Lab.

## Bottom line
**Nothing here detects hypertension.** The synthetic numbers show the pipeline works. The one real labelled
experiment is weak and does not beat knowing the participant's age.

## Retrospective, real data: PPG-BP (219 participants, 56 positive)
5-fold participant-level cross-validation. Label: single cuff reading SBP ≥ 140 or DBP ≥ 90.
2.1 s fingertip PPG, so not wrist, not ambulatory, not prospective.

| Model | AUROC | AUPRC | Brier | Sensitivity @0.5 | Specificity @0.5 |
|---|---|---|---|---|---|
| CNN, PTT-pretrained | 0.60 [0.52, 0.68] | 0.35 | 0.186 | 0.05 | 0.97 |
| CNN, from scratch | 0.45 [0.37, 0.53] | 0.24 | 0.192 | 0.00 | 1.00 |
| Height only (logistic) | 0.43 [0.35, 0.52] | 0.23 | 0.193 | 0.00 | 1.00 |
| **Age only (logistic)** | **0.63 [0.55, 0.70]** | 0.33 | 0.184 | 0.00 | 0.98 |

* The 0.5 threshold was fixed beforehand. With 26 % prevalence the calibrated probabilities rarely reach it,
  which is why sensitivity is near zero. No threshold was tuned after seeing the results.
* Pretraining looks helpful against scratch, but this is one seed on a small dataset.
* PPG-BP segments are far shorter than the 15 s windows the architecture is designed for.

## Contrastive pretraining (PTT-PPG, 22 healthy participants)
InfoNCE on held-out participants reached only **0.93 of chance level** at its best (epoch 2), then rose above
chance while training loss kept falling: it overfits. PPG–motion alignment learned here barely generalises.

## Synthetic test sets (pipeline check only)
| Model | Participants | AUROC | Sensitivity | Specificity | Brier |
|---|---|---|---|---|---|
| Model A | 439 | 0.91 [0.88, 0.93] | 0.83 | 0.85 | 0.126 |
| Model B, GRU (shipped) | 450 | 0.85 [0.81, 0.88] | 0.77 | 0.77 | 0.162 |
| Model B, logistic regression | 450 | 0.85 | 0.74 | 0.79 | 0.156 |
| Model B, boosted trees | 450 | 0.84 | 0.75 | 0.77 | 0.162 |

These measure recovery of an arbitrary latent that the generator wrote into the signals. The GRU is **not**
better than logistic regression. Model A stops improving after its first epoch, because the labels are sampled
from the latent and that noise cannot be learned away.

## Published reference (not our result)
Google Research, *Opportunistically Detecting Signs of Hypertension on a Consumer Smartwatch*: sensitivity
65.8 % (95 % CI 54.0–76.3), specificity 90.0 % (83.2–94.7) against 24-h ambulatory monitoring over 7 days of
wear, 196 participants. Taken from search excerpts: the article and preprint refused automated retrieval, so
check the figures against the full text before citing them.

## Core ML export and performance
| | Size | Parity with PyTorch | Latency on Mac CPU (median / p95) |
|---|---|---|---|
| WaveformDemo | 11.3 MB | 1.2e-6 max abs error | 1.4 / 1.9 ms per window |
| HealthKitDemo | 0.04 MB | 4.8e-7 | 0.10 / 0.21 ms |

Peak memory of the export-and-benchmark Python process: 339 MB (not the on-device figure). No latency or
memory measurement has been made on a physical iPhone or Watch.

MLX vs PyTorch/MPS, one training step of a compact PPG CNN (batch 128): MLX 28.6 ms, PyTorch 18.7 ms.
A single small benchmark, so it only justifies keeping PyTorch for this project.
