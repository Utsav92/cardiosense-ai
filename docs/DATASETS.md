# Datasets

Nothing in this repository accepts a licence or data-use agreement for you, and no downloaded data is committed.

| Dataset | Status here | Access | Loader | Used for |
|---|---|---|---|---|
| Synthetic | generated | local | `data/synthetic.py` + Swift `cardio-gen` | simulator, demo models |
| Pulse Transit Time PPG 1.1.0 | **downloaded and used** | open, PhysioNet, ODbL 1.0 | `data/ptt_ppg.py` | InfoNCE pretraining of PPG and motion encoders |
| PPG-BP | **downloaded and used** | open, figshare 5459299; descriptor is CC BY 4.0 (Liang et al., Sci Data 5:180020). The figshare record states no separate licence. | `data/ppgbp.py` | retrospective labelled evaluation |
| MIMIC-III Waveform (matched) | **loader tried on one segment** | open, PhysioNet, ODbL | `data/external.py: mimic3` | streaming pretraining (not used in the shipped weights) |
| PulseDB | loader only, untested on real files | manual download, very large | `data/external.py: pulsedb(folder)` | PPG/ECG/ABP learning |
| VitalDB | loader only, untested | you must accept the data use agreement | `data/external.py: vitaldb(ids, accept_terms=True)` (`pip install vitaldb`) | physiological waveforms |
| Aurora-BP | loader only, untested | approved application to Microsoft | `data/external.py: aurora_bp(folder)` | wearable BP research |

For the last three, check the column names and sampling rates against the copy you receive before trusting output.

## What is missing for a real model
None of these gives *wrist PPG + accelerometer + 24-h ambulatory BP labels* in an openly downloadable form.
Without that, the waveform classifier cannot be trained or validated for hypertension.
