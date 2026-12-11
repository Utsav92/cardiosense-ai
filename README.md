# CardioSense AI

> **Research demonstrator. Not a medical device.** It does not measure blood pressure or diagnose
> hypertension. The bundled classifiers are trained on synthetic labels only. The waveform model's
> encoders were pretrained on the PhysioNet
> [Pulse Transit Time PPG Dataset](https://physionet.org/content/pulse-transit-time-ppg/) (ODbL).

[![Apple Watch demo](docs/demo/preview.gif)](docs/demo/CardioSense_Watch_Demo.mp4)

Preview at 3× speed. [Full 78-second video](docs/demo/CardioSense_Watch_Demo.mp4): a self-driving tour
recorded in the watchOS Simulator with synthetic data.

A native iPhone + Apple Watch **research demonstrator** for studying signs of hypertension in multimodal
cardiovascular signals without measuring blood pressure.

> **Research use only. Not a medical device.** It does not measure blood pressure, diagnose hypertension or
> guide medication. The bundled models were trained on synthetic labels and abstain on real or imported data.

## Layout

| Path | Contents |
|---|---|
| `CardioSense.xcodeproj` | iOS app (embeds watch app), watch app, watch widgets, UI tests. Regenerate with `python3 tools/make_project.py` |
| `CardioKit/` | Shared Swift package: providers, signal processing, synthetic generator, Core ML inference, SwiftData store, sync, reports, `cardio-gen` CLI, unit and integration tests |
| `App/iOS`, `App/Watch`, `App/Widgets`, `App/UITests` | SwiftUI targets |
| `ml/` | Dataset loaders, SciPy pipeline, PyTorch models, training, evaluation, Core ML export, MLX benchmark |
| `docs/` | Datasets, Bluetooth profile, results, screenshots |

## Requirements
Xcode 27 with the iOS and watchOS simulator runtimes (`xcodebuild -downloadPlatform watchOS`), and
[`uv`](https://docs.astral.sh/uv/) for Python. Developed on an M5 Pro with 24 GB. Deployment targets: iOS 18, watchOS 11.

## Run the apps

```sh
open CardioSense.xcodeproj          # choose the CardioSense scheme and a paired iPhone simulator
# or from the command line
xcodebuild -project CardioSense.xcodeproj -scheme CardioSense \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath build build
tools/run_simulators.sh             # boots a paired iPhone + Watch, installs, launches
```

1. Accept the research consent on both devices.
2. Simulator mode is on by default. Pick a scenario under **AI Research Lab** on the iPhone; it is sent to the Watch.
3. Run a 60 s session from **Live Sensors** (iPhone) or **Measure** (Watch).
4. Export CSV, JSON and PDF from **Reports**.

Useful launch arguments: `-consented YES -scenario high -tab lab -section evaluation` (iPhone),
`-consented YES -scenario high -page 2` (Watch, pages 0–6).

For a physical device, set your team in Signing & Capabilities and enable HealthKit and the app group.
This has not been tried on hardware.

### Watch demo video

```
ml/.venv/bin/python tools/record_watch_demo.py <watch-udid> [out.mp4]
```

Install the watch app on a booted Apple Watch Ultra simulator first. The app drives itself
(`-demoTour YES`) and the script composites the screen recording into a watch frame (needs ffmpeg).
`-autoSync YES` on the iPhone app presses "Sync now" for scripted sync checks.

## Tests

```sh
cd CardioKit && swift test                                   # unit + integration
xcodebuild test -project CardioSense.xcodeproj -scheme CardioSense \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath build   # UI tests
cd ml && .venv/bin/python -m pytest -q tests                 # Python
```

## Train and export

```sh
cd ml
uv venv -p 3.11 .venv && VIRTUAL_ENV=.venv uv pip install -r requirements.txt
.venv/bin/python train.py all        # synthetic shards, PTT-PPG pretraining, Model A, Model B, PPG-BP CV
.venv/bin/python export_coreml.py    # Core ML + parity check + model card, written into CardioKit
.venv/bin/python mlx_bench.py        # MLX vs PyTorch/MPS
```

Settings live in `ml/configs/default.json`. Each run writes `runs/<time>-<name>/` with config, `metrics.jsonl`,
a loss plot and a resumable checkpoint. Splits are always by participant.

Mixed precision is implemented but **off**: `float16` autocast hit a Metal assertion in 1-D convolution on the
development machine (macOS 27, M5 Pro).

## Models

* **Model A (waveform)**, about 2.8 M parameters: residual 1-D CNN for PPG, dilated temporal CNN for
  accelerometer, MLP for height, modality masks, cross-attention fusion, temporal attention pooling.
  Encoders are pretrained with InfoNCE.
* **Model B (HealthKit)**: 14 days of resting HR, HR, HRV, steps and sleep. Logistic regression and
  gradient-boosted trees as baselines, a GRU as the shipped model.

Both use temperature-scaled probabilities, an embedding-distance out-of-distribution check and abstention.
Model B shares no weights, data or performance claims with Model A.

Measured results are in [`docs/RESULTS.md`](docs/RESULTS.md).

## What Apple platforms do not allow
* No raw Apple Watch optical (PPG) signal. PPG here is synthetic, imported, or from an external sensor.
* No continuous background collection. Sessions run in the foreground.
* HealthKit does not reveal whether read access was denied; the app shows "No data".

## Privacy
Explicit consent before any collection; read-only, on-demand HealthKit access; local SwiftData store excluded
from backup; no network code in the apps; delete-all clears both devices (not Apple Health).

## If this were ever clinically validated
A positive screen should lead to confirmation, never to a diagnosis: repeated seated readings with a validated
upper-arm cuff over several days (or 24-h ambulatory monitoring), then assessment by a clinician. The app
already accepts those reference readings. Prospective validation against ambulatory monitoring, regulatory
review and subgroup analysis would all have to come first.
