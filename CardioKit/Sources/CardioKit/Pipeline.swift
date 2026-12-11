import Foundation

/// A synchronized 15-second window, preprocessed exactly as the model was trained.
public struct ModelWindow: Sendable {
    public var startTime: Double
    public var ppg: [Float]               // band-passed, z-scored, 750
    public var accel: [Float]             // 3 × 750, channel-major, gravity (window mean) removed, /0.5 g
    public var hasAccel: Bool
    public var quality: SignalQuality
}

public struct RecordingAnalysis: Sendable {
    public var time: [Double]
    public var raw: [Double]              // NaN where missing
    public var filtered: [Double]
    public var accel: [Vector3]
    public var windows: [ModelWindow]
    public var features: PulseFeatures?
    public var spectral: SpectralFeatures?
    public var hasPPG: Bool

    public var usable: [ModelWindow] { windows.filter(\.quality.isUsable) }
    public var meanSQI: Double { windows.isEmpty ? 0 : windows.map(\.quality.index).reduce(0, +) / Double(windows.count) }
    public var motionFraction: Double { windows.isEmpty ? 0 : Double(windows.filter(\.quality.isMotionArtifact).count) / Double(windows.count) }

    public func summary(provenance: DataProvenance, source: String, device: String, date: Date = Date()) -> SessionSummary {
        SessionSummary(date: date, durationSeconds: (time.last ?? 0), totalWindows: windows.count, usableWindows: usable.count,
                       meanSQI: meanSQI, motionFraction: motionFraction, heartRate: features?.heartRate,
                       sdnnMs: features?.sdnnMs, provenance: provenance, source: source, device: device)
    }
}

public enum Pipeline {
    /// Synchronize onto the 50 Hz grid, segment into overlapping windows, score quality.
    public static func analyze(_ frames: [SensorFrame]) -> RecordingAnalysis {
        let fs = CardioSense.sampleRate
        guard let first = frames.first?.time, let last = frames.last?.time, last > first else {
            return RecordingAnalysis(time: [], raw: [], filtered: [], accel: [], windows: [], features: nil, spectral: nil, hasPPG: false)
        }
        let n = Int(((last - first) * fs).rounded()) + 1
        func channel(_ pick: (SensorFrame) -> Double?) -> [Double] {
            var t: [Double] = [], v: [Double] = []
            for f in frames { if let x = pick(f), x.isFinite { t.append(f.time); v.append(x) } }
            return DSP.resample(times: t, values: v, fs: fs, start: first, count: n)
        }
        let raw = channel(\.ppg)
        let ax = channel { $0.accel?.x }, ay = channel { $0.accel?.y }, az = channel { $0.accel?.z }
        let hasAccel = ax.contains { $0.isFinite }
        let accel = (0..<n).map { i in
            Vector3(ax[i].isFinite ? ax[i] : 0, ay[i].isFinite ? ay[i] : 0, az[i].isFinite ? az[i] : (hasAccel ? 1 : 0))
        }
        let hasPPG = raw.contains { $0.isFinite }
        let filtered = hasPPG ? DSP.bandpass(DSP.fillGaps(raw)) : []

        var windows: [ModelWindow] = []
        let w = CardioSense.windowSamples
        var s = 0
        while s + w <= n {
            let r = Array(raw[s..<(s + w)])
            let a = Array(accel[s..<(s + w)])
            let q = DSP.quality(rawPPG: r, accel: hasAccel ? a : [])
            let ppg = DSP.normalize(DSP.bandpass(DSP.fillGaps(r))).map(Float.init)
            var acc = [Float](repeating: 0, count: 3 * w)
            if hasAccel {
                let comps = [a.map(\.x), a.map(\.y), a.map(\.z)]
                for (c, values) in comps.enumerated() {
                    let mean = values.reduce(0, +) / Double(w)
                    for i in 0..<w { acc[c * w + i] = Float((values[i] - mean) / 0.5) }
                }
            }
            windows.append(ModelWindow(startTime: Double(s) / fs, ppg: ppg, accel: acc, hasAccel: hasAccel, quality: q))
            s += CardioSense.hopSamples
        }
        // Morphology comes from usable windows only, so artifacts do not leak into features.
        var features: PulseFeatures?
        var spectral: SpectralFeatures?
        if let best = windows.filter(\.quality.isUsable).max(by: { $0.quality.index < $1.quality.index }) {
            let from = Int(best.startTime * fs)
            let slice = Array(filtered[from..<(from + w)])
            features = DSP.pulseFeatures(slice)
            spectral = DSP.spectralFeatures(slice)
        }
        return RecordingAnalysis(time: (0..<n).map { Double($0) / fs }, raw: raw, filtered: filtered, accel: accel,
                                 windows: windows, features: features, spectral: spectral, hasPPG: hasPPG)
    }
}

/// Model B input: 14 days × (5 standardised values + 5 presence flags).
public struct DailyFeatures: Sendable {
    public static let days = 14
    public static let metrics: [MetricKind] = [.restingHeartRate, .heartRate, .hrvSDNN, .steps, .sleepHours]
    public static let center: [Double] = [63, 75, 45, 7500, 7]
    public static let scale: [Double] = [8, 9, 14, 3000, 1.2]
    public var values: [Float]            // days × 10, row-major
    public var coveredDays: Int
    public var coverage: Double

    public static func build(_ observations: [HealthObservation], endingAt end: Date) -> DailyFeatures {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let last = calendar.startOfDay(for: end)
        var out = [Float](repeating: 0, count: days * 10)
        var covered = Set<Int>()
        var present = 0
        var byCell: [Int: [Double]] = [:]
        for o in observations {
            guard let m = metrics.firstIndex(of: o.kind), o.value.isFinite else { continue }
            let back = calendar.dateComponents([.day], from: calendar.startOfDay(for: o.date), to: last).day ?? -1
            guard back >= 0, back < days else { continue }
            byCell[(days - 1 - back) * 10 + m, default: []].append(o.value)
        }
        for (cell, v) in byCell {
            let m = cell % 10, day = cell / 10
            out[cell] = Float((v.reduce(0, +) / Double(v.count) - center[m]) / scale[m])
            out[day * 10 + 5 + m] = 1
            covered.insert(day)
            present += 1
        }
        return DailyFeatures(values: out, coveredDays: covered.count, coverage: Double(present) / Double(days * metrics.count))
    }
}
