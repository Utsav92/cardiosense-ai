import Foundation

/// SplitMix64: small, fast, and identical on every platform, so a seed fully determines a recording.
public struct SeededRNG: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    public mutating func uniform(_ lo: Double = 0, _ hi: Double = 1) -> Double {
        lo + (hi - lo) * Double(next() >> 11) * 0x1.0p-53
    }
    public mutating func gaussian() -> Double {
        let u1 = max(uniform(), 1e-12), u2 = uniform()
        return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
    }
}

/// Parameters of one synthetic recording.
///
/// `latent` is an arbitrary construct that bends the pulse *shape* so a demo model has something to learn.
/// It is not blood pressure. Heart rate and HRV are drawn independently of it on purpose.
public struct SyntheticParameters: Sendable {
    public var latent: Double
    public var heartRate: Double
    public var hrvMs: Double
    public var noise: Double
    public var motionBursts: Double      // fraction of time with strong movement
    public var dropout: Double           // fraction of samples missing
    public var hasAccel: Bool
    public var heightCm: Double

    public init(latent: Double, heartRate: Double = 68, hrvMs: Double = 45, noise: Double = 0.02,
                motionBursts: Double = 0, dropout: Double = 0, hasAccel: Bool = true, heightCm: Double = 172) {
        self.latent = latent; self.heartRate = heartRate; self.hrvMs = hrvMs; self.noise = noise
        self.motionBursts = motionBursts; self.dropout = dropout; self.hasAccel = hasAccel; self.heightCm = heightCm
    }

    public static func scenario(_ s: Scenario) -> SyntheticParameters {
        switch s {
        case .stable:   return .init(latent: 0.12)
        case .elevated: return .init(latent: 0.60)
        case .high:     return .init(latent: 0.92)
        case .motion:   return .init(latent: 0.20, heartRate: 88, noise: 0.08, motionBursts: 0.85)
        case .missing:  return .init(latent: 0.20, dropout: 0.55, hasAccel: false)
        }
    }
}

public enum SyntheticSignal {
    /// Deterministic synchronized PPG, accelerometer, gyroscope and heart-rate frames.
    public static func frames(_ p: SyntheticParameters, seconds: Double, seed: UInt64,
                              fs: Double = CardioSense.sampleRate) -> [SensorFrame] {
        var rng = SeededRNG(seed: seed)
        let n = Int(seconds * fs)
        let z = p.latent

        var beats: [Double] = [-rng.uniform(0, 60 / p.heartRate)]
        while beats.last! < seconds + 2 {
            let respiratory = 0.5 * p.hrvMs / 1000 * sin(2 * .pi * 0.25 * beats.last!)
            let ibi = 60 / p.heartRate + respiratory + rng.gaussian() * p.hrvMs / 1000 * 0.6
            beats.append(beats.last! + max(0.35, ibi))
        }

        // Motion bursts in one-second blocks.
        let blocks = (0...Int(seconds)).map { _ in rng.uniform() < p.motionBursts }
        let wanderPhase = rng.uniform(0, 2 * .pi)
        var artifact = 0.0
        var beat = 0
        var out: [SensorFrame] = []
        out.reserveCapacity(n)

        func bump(_ x: Double, _ mu: Double, _ sigma: Double) -> Double { exp(-0.5 * pow((x - mu) / sigma, 2)) }

        var dropRemaining = 0
        for i in 0..<n {
            let t = Double(i) / fs
            while t >= beats[beat + 1] { beat += 1 }
            let period = beats[beat + 1] - beats[beat]
            let phase = (t - beats[beat]) / period
            var v = bump(phase, 0.18 + 0.05 * z, 0.065 + 0.025 * z)
            v += (0.22 + 0.45 * z) * bump(phase, 0.52 - 0.17 * z, 0.10)
            v += bump(phase, 1.18 + 0.05 * z, 0.065 + 0.025 * z)       // next beat's leading edge
            v += 0.20 * sin(2 * .pi * 0.22 * t + wanderPhase)
            v += p.noise * rng.gaussian()

            let moving = blocks[Int(t)]
            artifact = 0.85 * artifact + (moving ? 0.45 * rng.gaussian() : 0)
            v += artifact

            let amp = moving ? 0.55 : 0.006
            let accel = Vector3(0.02 + amp * rng.gaussian(), -0.05 + amp * rng.gaussian(), 0.99 + amp * rng.gaussian())
            let g = moving ? 1.6 : 0.01
            let gyro = Vector3(g * rng.gaussian(), g * rng.gaussian(), g * rng.gaussian())

            // Dropouts come in half-second runs, like a loose strap.
            if dropRemaining == 0, p.dropout > 0, i % Int(fs / 2) == 0, rng.uniform() < p.dropout {
                dropRemaining = Int(fs / 2)
            }
            let dropped = dropRemaining > 0
            if dropped { dropRemaining -= 1 }
            let hr = (!dropped && i % Int(fs) == 0) ? 60 / period + rng.gaussian() : nil
            out.append(SensorFrame(time: t, ppg: dropped ? nil : v,
                                   accel: p.hasAccel ? accel : nil,
                                   gyro: p.hasAccel ? gyro : nil,
                                   heartRate: hr))
        }
        return out
    }

    /// Daily summaries for trend views and Model B. Same seed, same history.
    public static func history(_ scenario: Scenario, seed: UInt64, days: Int = 30, endingAt end: Date = Date()) -> [HealthObservation] {
        var rng = SeededRNG(seed: seed ^ 0xA5A5_5A5A)
        let p = SyntheticParameters.scenario(scenario)
        // Arbitrary, overlapping offsets so the Model B pipeline has a signal to exercise. Not physiology.
        let z = p.latent
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: end)
        var out: [HealthObservation] = []
        for d in 0..<days {
            let day = calendar.date(byAdding: .day, value: -(days - 1 - d), to: today)!
            let stamp = day.addingTimeInterval(8 * 3600)
            func add(_ kind: MetricKind, _ value: Double, keep: Double) {
                let present = scenario == .missing ? rng.uniform() < 0.15 : rng.uniform() < keep
                guard present else { return }
                out.append(HealthObservation(id: "syn-\(scenario.rawValue)-\(seed)-\(kind.rawValue)-\(Int(day.timeIntervalSince1970))",
                                             kind: kind, value: value, date: stamp, provenance: .synthetic,
                                             source: "Synthetic generator · \(scenario.title)"))
            }
            add(.restingHeartRate, 59 + 8 * z + 3 * rng.gaussian(), keep: 0.95)
            add(.heartRate, 71 + 8 * z + 4 * rng.gaussian(), keep: 0.98)
            add(.hrvSDNN, max(12, 52 - 18 * z + 7 * rng.gaussian()), keep: 0.9)
            add(.steps, max(500, 8800 - 3500 * z + 1800 * rng.gaussian()), keep: 0.98)
            add(.sleepHours, max(3, 7.4 - 0.9 * z + 0.7 * rng.gaussian()), keep: 0.9)
            add(.respiratoryRate, 14.5 + 0.8 * rng.gaussian(), keep: 0.8)
            add(.bloodOxygen, min(100, 97 + 0.8 * rng.gaussian()), keep: 0.7)
        }
        if scenario != .missing {
            out.append(HealthObservation(id: "syn-height-\(seed)", kind: .height, value: p.heightCm, date: today,
                                         provenance: .synthetic, source: "Synthetic generator"))
        }
        return out
    }
}
