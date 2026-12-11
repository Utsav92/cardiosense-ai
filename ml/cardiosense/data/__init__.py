"""Dataset registry. Nothing here accepts a licence or data-use agreement on your behalf."""
REGISTRY = {
    "synthetic": {"access": "generated locally by `cardio-gen`", "use": "simulator testing and demo models"},
    "ptt_ppg": {"access": "open (PhysioNet pulse-transit-time-ppg 1.1.0)", "use": "contrastive PPG/motion pretraining"},
    "ppgbp": {"access": "open (figshare 5459299)", "use": "retrospective labelled PPG experiment"},
    "mimic3": {"access": "open (PhysioNet mimic3wdb-matched, ODbL)", "use": "streaming waveform pretraining"},
    "pulsedb": {"access": "manual download (very large); see docs/DATASETS.md", "use": "PPG/ECG/ABP learning"},
    "vitaldb": {"access": "requires accepting the VitalDB data use agreement", "use": "physiological waveforms"},
    "aurora_bp": {"access": "requires an approved application to Microsoft", "use": "wearable BP research"},
}
