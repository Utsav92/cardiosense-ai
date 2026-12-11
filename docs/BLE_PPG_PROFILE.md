# CardioSense PPG Bluetooth profile (research boards)

| | UUID |
|---|---|
| Service | `7C1A0001-5B2E-4F9B-9C3D-2A6E1F0B8D41` |
| PPG stream (notify) | `7C1A0002-5B2E-4F9B-9C3D-2A6E1F0B8D41` |

Each notification: `uint32 LE` milliseconds since boot of the first sample, then N × `int16 LE` PPG samples at 50 Hz.
Send samples so that systole is positive-going.

The standard Heart Rate service (0x180D / 0x2A37) is also read for heart rate. Parsing is unit-tested;
neither profile has been tried against physical hardware.
