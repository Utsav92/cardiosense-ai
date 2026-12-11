import Foundation
import Accelerate

/// Second-order section in transposed direct form II (a0 normalised to 1).
public struct Biquad: Sendable {
    public var b0, b1, b2, a1, a2: Double

    /// Butterworth (Q = 1/√2) low- or high-pass; same coefficients as `scipy.signal.butter(2, ...)`.
    public static func butterworth(cutoff: Double, fs: Double, highPass: Bool) -> Biquad {
        let w = 2 * Double.pi * cutoff / fs
        let c = cos(w), alpha = sin(w) / 2.0.squareRoot()
        let a0 = 1 + alpha
        let b0 = highPass ? (1 + c) / 2 : (1 - c) / 2
        let b1 = highPass ? -(1 + c) : (1 - c)
        return Biquad(b0: b0 / a0, b1: b1 / a0, b2: b0 / a0, a1: -2 * c / a0, a2: (1 - alpha) / a0)
    }

    private func run(_ x: [Double]) -> [Double] {
        guard let first = x.first else { return [] }
        let dc = (b0 + b1 + b2) / (1 + a1 + a2)      // steady-state initial conditions
        var z1 = (dc - b0) * first
        var z2 = (b2 - a2 * dc) * first
        return x.map { v in
            let y = b0 * v + z1
            z1 = b1 * v - a1 * y + z2
            z2 = b2 * v - a2 * y
            return y
        }
    }

    /// Zero-phase forward-backward filtering with odd reflection padding.
    public func filtfilt(_ x: [Double], pad: Int = 150) -> [Double] {
        guard x.count > 1 else { return x }
        let p = min(pad, x.count - 1)
        var ext = [Double]()
        ext.reserveCapacity(x.count + 2 * p)
        for i in stride(from: p, through: 1, by: -1) { ext.append(2 * x[0] - x[i]) }
        ext += x
        for i in 1...max(p, 1) where p > 0 { ext.append(2 * x[x.count - 1] - x[x.count - 1 - i]) }
        let y = Array(run(Array(run(ext).reversed())).reversed())
        return Array(y[p..<(p + x.count)])
    }
}

public struct PulseFeatures: Codable, Hashable, Sendable {
    public var beatCount: Int
    public var meanIntervalMs: Double
    public var heartRate: Double
    public var sdnnMs: Double
    public var rmssdMs: Double
    public var amplitude: Double
    public var upstrokeMs: Double
    public var widthHalfMs: Double
    public var maxUpslope: Double
    public var areaRatio: Double          // diastolic / systolic area
}

public struct SpectralFeatures: Codable, Hashable, Sendable {
    public var dominantHz: Double
    public var entropy: Double            // 0 (pure tone) ... 1 (white)
    public var cardiacConcentration: Double
}

public struct SignalQuality: Codable, Hashable, Sendable {
    public var index: Double              // 0...1
    public var missingFraction: Double
    public var motionRMS: Double          // g
    public var templateCorrelation: Double
    public var isMotionArtifact: Bool
    public var isUsable: Bool
}

public enum DSP {
    public static let motionThresholdG = 0.12
    public static let usableSQI = 0.5

    public static func bandpass(_ x: [Double], fs: Double = CardioSense.sampleRate, low: Double = 0.5, high: Double = 8) -> [Double] {
        let hp = Biquad.butterworth(cutoff: low, fs: fs, highPass: true).filtfilt(x)
        return Biquad.butterworth(cutoff: high, fs: fs, highPass: false).filtfilt(hp)
    }

    /// Baseline wander is the slow component below the high-pass corner.
    public static func removeBaseline(_ x: [Double], fs: Double = CardioSense.sampleRate, cutoff: Double = 0.5) -> [Double] {
        Biquad.butterworth(cutoff: cutoff, fs: fs, highPass: true).filtfilt(x)
    }

    public static func normalize(_ x: [Double]) -> [Double] {
        guard !x.isEmpty else { return x }
        var mean = 0.0, sd = 0.0
        var out = [Double](repeating: 0, count: x.count)
        vDSP_normalizeD(x, 1, &out, 1, &mean, &sd, vDSP_Length(x.count))
        return sd > 1e-9 ? out : [Double](repeating: 0, count: x.count)
    }

    public static func magnitude(_ a: [Vector3]) -> [Double] { a.map(\.magnitude) }

    public static func motionRMS(_ a: [Vector3]) -> Double {
        guard !a.isEmpty else { return 0 }
        let m = magnitude(a)
        let mean = vDSP.mean(m)
        return vDSP.rootMeanSquare(m.map { $0 - mean })
    }

    /// Resample irregular timestamps onto a uniform grid. Gaps longer than `maxGap` stay NaN.
    public static func resample(times: [Double], values: [Double], fs: Double, start: Double, count: Int, maxGap: Double = 0.2) -> [Double] {
        var out = [Double](repeating: .nan, count: count)
        guard times.count == values.count, !times.isEmpty else { return out }
        var j = 0
        for i in 0..<count {
            let t = start + Double(i) / fs
            while j + 1 < times.count && times[j + 1] <= t + 1e-9 { j += 1 }
            if abs(times[j] - t) < 1e-6 { out[i] = values[j] }
            else if times[j] < t, j + 1 < times.count, times[j + 1] - times[j] <= maxGap {
                let f = (t - times[j]) / (times[j + 1] - times[j])
                out[i] = values[j] + f * (values[j + 1] - values[j])
            }
        }
        return out
    }

    /// Linear fill of NaNs so filters can run; the missing fraction is tracked separately.
    public static func fillGaps(_ x: [Double]) -> [Double] {
        var out = x
        let valid = x.indices.filter { x[$0].isFinite }
        guard let first = valid.first, let last = valid.last else { return [Double](repeating: 0, count: x.count) }
        for i in 0..<first { out[i] = x[first] }
        for i in (last + 1)..<max(last + 1, x.count) { out[i] = x[last] }
        for (a, b) in zip(valid, valid.dropFirst()) where b - a > 1 {
            for i in (a + 1)..<b { out[i] = x[a] + (x[b] - x[a]) * Double(i - a) / Double(b - a) }
        }
        return out
    }

    private static func movingAverage(_ x: [Double], _ w: Int) -> [Double] {
        var prefix = [0.0]
        for v in x { prefix.append(prefix.last! + v) }
        let half = w / 2
        return x.indices.map { i in
            let a = max(0, i - half), b = min(x.count, i + half + 1)
            return (prefix[b] - prefix[a]) / Double(b - a)
        }
    }

    /// Systolic peak detection (Elgendi et al. 2013, two moving averages). Input is band-passed PPG.
    public static func peaks(_ x: [Double], fs: Double = CardioSense.sampleRate) -> [Int] {
        guard x.count > Int(fs) else { return [] }
        let squared = x.map { $0 > 0 ? $0 * $0 : 0 }
        let w1 = max(3, Int(0.111 * fs)), w2 = max(5, Int(0.667 * fs))
        let maPeak = movingAverage(squared, w1)
        let maBeat = movingAverage(squared, w2)
        let offset = 0.02 * vDSP.mean(squared)
        var out: [Int] = []
        var start: Int?
        for i in 0...x.count {
            let above = i < x.count && maPeak[i] > maBeat[i] + offset
            if above { if start == nil { start = i } }
            else if let s = start {
                if i - s >= w1 {
                    let best = (s..<i).max { x[$0] < x[$1] }!
                    if let prev = out.last, Double(best - prev) / fs < 0.33 {
                        if x[best] > x[prev] { out[out.count - 1] = best }
                    } else { out.append(best) }
                }
                start = nil
            }
        }
        return out
    }

    public static func intervals(_ peaks: [Int], fs: Double = CardioSense.sampleRate) -> [Double] {
        zip(peaks, peaks.dropFirst()).map { Double($1 - $0) / fs * 1000 }.filter { $0 > 330 && $0 < 2000 }
    }

    public static func pulseFeatures(_ x: [Double], fs: Double = CardioSense.sampleRate) -> PulseFeatures? {
        let pk = peaks(x, fs: fs)
        let ibi = intervals(pk, fs: fs)
        guard pk.count >= 3, !ibi.isEmpty else { return nil }
        let onsets = zip(pk, pk.dropFirst()).map { a, b in (a..<b).min { x[$0] < x[$1] }! }
        var amp: [Double] = [], up: [Double] = [], width: [Double] = [], slope: [Double] = [], ratio: [Double] = []
        for k in 0..<max(0, onsets.count - 1) {
            let onset = onsets[k], peak = pk[k + 1], end = onsets[k + 1]
            guard onset < peak, peak < end else { continue }
            let a = x[peak] - x[onset]
            guard a > 0 else { continue }
            amp.append(a)
            up.append(Double(peak - onset) / fs * 1000)
            width.append(Double((onset..<end).filter { x[$0] - x[onset] >= a / 2 }.count) / fs * 1000)
            slope.append((onset..<peak).map { (x[$0 + 1] - x[$0]) * fs }.max() ?? 0)
            let sys = (onset...peak).reduce(0) { $0 + (x[$1] - x[onset]) }
            let dia = (peak...end).reduce(0) { $0 + max(0, x[$1] - x[onset]) }
            if sys > 0 { ratio.append(dia / sys) }
        }
        func mean(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }
        let m = mean(ibi)
        let sdnn = (ibi.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(max(1, ibi.count - 1))).squareRoot()
        let diffs = zip(ibi, ibi.dropFirst()).map { ($1 - $0) * ($1 - $0) }
        return PulseFeatures(beatCount: pk.count, meanIntervalMs: m, heartRate: 60000 / m, sdnnMs: sdnn,
                             rmssdMs: mean(diffs).squareRoot(), amplitude: mean(amp), upstrokeMs: mean(up),
                             widthHalfMs: mean(width), maxUpslope: mean(slope), areaRatio: mean(ratio))
    }

    /// One-sided power spectrum on a Hann-windowed, zero-padded FFT.
    public static func powerSpectrum(_ x: [Double], fs: Double = CardioSense.sampleRate, nfft: Int = 2048) -> (freq: [Double], power: [Double]) {
        let log2n = vDSP_Length(Int(log2(Double(nfft))))
        guard let setup = vDSP_create_fftsetupD(log2n, FFTRadix(kFFTRadix2)) else { return ([], []) }
        defer { vDSP_destroy_fftsetupD(setup) }
        var real = [Double](repeating: 0, count: nfft)
        var imag = [Double](repeating: 0, count: nfft)
        let n = min(x.count, nfft)
        for i in 0..<n { real[i] = x[i] * (0.5 - 0.5 * cos(2 * .pi * Double(i) / Double(max(1, n - 1)))) }
        var power = [Double](repeating: 0, count: nfft / 2)
        real.withUnsafeMutableBufferPointer { r in
            imag.withUnsafeMutableBufferPointer { im in
                var split = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: im.baseAddress!)
                vDSP_fft_zipD(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                for k in 0..<(nfft / 2) { power[k] = r[k] * r[k] + im[k] * im[k] }
            }
        }
        return ((0..<(nfft / 2)).map { Double($0) * fs / Double(nfft) }, power)
    }

    public static func spectralFeatures(_ x: [Double], fs: Double = CardioSense.sampleRate) -> SpectralFeatures {
        let (f, p) = powerSpectrum(x, fs: fs)
        let band = f.indices.filter { f[$0] >= 0.5 && f[$0] <= 8 }
        let total = band.reduce(0) { $0 + p[$1] }
        guard total > 0, let top = band.filter({ f[$0] <= 3.5 && f[$0] >= 0.7 }).max(by: { p[$0] < p[$1] }) else {
            return SpectralFeatures(dominantHz: 0, entropy: 1, cardiacConcentration: 0)
        }
        let h = -band.reduce(0) { acc, i in let q = p[i] / total; return q > 0 ? acc + q * log(q) : acc }
        // Power within ±0.2 Hz of the fundamental and its first two harmonics.
        let near = band.filter { i in (1...3).contains { abs(f[i] - Double($0) * f[top]) <= 0.2 } }.reduce(0) { $0 + p[$1] }
        return SpectralFeatures(dominantHz: f[top], entropy: h / log(Double(band.count)), cardiacConcentration: near / total)
    }

    /// Mean correlation of each beat with the average beat; low values mean irregular morphology.
    static func templateCorrelation(_ x: [Double], peaks pk: [Int]) -> Double {
        guard pk.count >= 4 else { return 0 }
        let ibi = zip(pk, pk.dropFirst()).map { $1 - $0 }.sorted()
        let half = max(5, ibi[ibi.count / 2] / 2)
        let beats = pk.filter { $0 - half >= 0 && $0 + half < x.count }.map { Array(x[($0 - half)...($0 + half)]) }
        guard beats.count >= 3 else { return 0 }
        var template = [Double](repeating: 0, count: 2 * half + 1)
        for b in beats { for i in b.indices { template[i] += b[i] / Double(beats.count) } }
        let t = normalize(template)
        return beats.map { vDSP.dot(normalize($0), t) / Double(t.count) }.reduce(0, +) / Double(beats.count)
    }

    public static func quality(rawPPG: [Double], accel: [Vector3], fs: Double = CardioSense.sampleRate) -> SignalQuality {
        let missing = rawPPG.isEmpty ? 1 : Double(rawPPG.filter { !$0.isFinite }.count) / Double(rawPPG.count)
        let motion = motionRMS(accel)
        let moving = motion > motionThresholdG
        let filled = fillGaps(rawPPG)
        let flat = (vDSP.maximum(filled) - vDSP.minimum(filled)) < 1e-6
        var corr = 0.0, conc = 0.0
        if !flat, !filled.isEmpty {
            let y = bandpass(filled, fs: fs)
            corr = max(0, templateCorrelation(y, peaks: peaks(y, fs: fs)))
            conc = spectralFeatures(y, fs: fs).cardiacConcentration
        }
        var sqi = 0.6 * corr + 0.4 * min(1, conc / 0.7)
        sqi *= max(0, 1 - 2 * missing)
        if moving { sqi *= max(0.2, 1 - (motion - motionThresholdG) * 4) }
        if flat { sqi = 0 }
        return SignalQuality(index: sqi, missingFraction: missing, motionRMS: motion, templateCorrelation: corr,
                             isMotionArtifact: moving, isUsable: sqi >= usableSQI && missing <= 0.1 && !moving)
    }
}
