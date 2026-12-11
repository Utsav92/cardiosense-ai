import Foundation
import CoreML

/// Written by `ml/export_coreml.py`. Everything the app needs to run and describe the bundled models.
public struct ModelCard: Codable, Sendable {
    public struct Metric: Codable, Sendable, Identifiable {
        public var name: String
        public var value: Double
        public var low: Double?
        public var high: Double?
        public var id: String { name }
    }
    public struct CalibrationBin: Codable, Sendable, Identifiable {
        public var predicted: Double
        public var observed: Double
        public var count: Int
        public var id: Double { predicted }
    }
    public struct Evaluation: Codable, Sendable, Identifiable {
        public var title: String
        public var dataset: String
        public var kind: String                 // "synthetic" | "retrospective"
        public var participants: Int
        public var metrics: [Metric]
        public var confusion: [Int]             // tn, fp, fn, tp
        public var calibration: [CalibrationBin]
        public var note: String
        public var id: String { title }
    }
    public struct Model: Codable, Sendable {
        public var version: String
        public var trainingData: String
        public var parameters: Int
        public var temperature: Double
        public var oodMean: [Double]
        public var oodPrecision: [Double]       // diagonal
        public var oodThreshold: Double
        public var pca: [[Double]]              // 2 × embedding, applied after subtracting oodMean
        public var sizeMB: Double
        public var parityMaxError: Double
    }
    public struct Curve: Codable, Sendable, Identifiable {
        public var title: String
        public var train: [Double]
        public var validation: [Double]
        public var id: String { title }
    }
    public var generated: String
    public var waveform: Model
    public var healthKit: Model
    public var evaluations: [Evaluation]
    public var curves: [Curve]
}

public final class InferenceManager: @unchecked Sendable {
    public static let shared = InferenceManager()
    public static let minimumWindows = 4
    public static let minimumDays = 7

    public let card: ModelCard?
    private var cache: [ModelKind: MLModel] = [:]
    private let lock = NSLock()
    public private(set) var lastError: String?
    public private(set) var latencies: [Double] = []

    public init() {
        if let url = Bundle.module.url(forResource: "model_card", withExtension: "json", subdirectory: "Models"),
           let data = try? Data(contentsOf: url) {
            do { card = try JSONDecoder().decode(ModelCard.self, from: data) }
            catch { card = nil; lastError = "Model card: \(error)" }
        } else { card = nil; lastError = "Model card missing" }
    }

    public func load(_ kind: ModelKind) -> MLModel? {
        lock.lock(); defer { lock.unlock() }
        if let m = cache[kind] { return m }
        let name = kind == .waveform ? "WaveformDemo" : "HealthKitDemo"
        guard let url = Bundle.module.url(forResource: name, withExtension: "mlmodelc", subdirectory: "Models") else {
            lastError = "\(name).mlmodelc is not in the bundle"; return nil
        }
        do {
            let config = MLModelConfiguration()
            config.computeUnits = .cpuOnly          // deterministic and small enough for the watch
            let model = try MLModel(contentsOf: url, configuration: config)
            cache[kind] = model
            return model
        } catch { lastError = error.localizedDescription; return nil }
    }

    private func array(_ values: [Float], _ shape: [Int]) throws -> MLMultiArray {
        guard values.count == shape.reduce(1, *), values.allSatisfy(\.isFinite) else { throw ProviderError.badFile("invalid model input") }
        let a = try MLMultiArray(shape: shape.map(NSNumber.init), dataType: .float32)
        values.withUnsafeBufferPointer { src in
            a.withUnsafeMutableBufferPointer(ofType: Float.self) { dst, strides in
                // MLMultiArray may pad its inner dimension, so honour the strides.
                for i in 0..<src.count {
                    var rem = i, offset = 0
                    for d in stride(from: shape.count - 1, through: 0, by: -1) { offset += (rem % shape[d]) * strides[d]; rem /= shape[d] }
                    dst[offset] = src[i]
                }
            }
        }
        return a
    }

    private func predict(_ model: MLModel, _ inputs: [String: MLMultiArray]) throws -> (logit: Double, embedding: [Double]) {
        let started = Date()
        let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: inputs))
        let ms = Date().timeIntervalSince(started) * 1000
        lock.lock(); latencies = Array((latencies + [ms]).suffix(200)); lock.unlock()
        guard let logit = out.featureValue(for: "logit")?.multiArrayValue,
              let emb = out.featureValue(for: "embedding")?.multiArrayValue else { throw ProviderError.badFile("unexpected model outputs") }
        return (logit[0].doubleValue, (0..<emb.count).map { emb[$0].doubleValue })
    }

    public static func sigmoid(_ x: Double) -> Double { 1 / (1 + exp(-x)) }

    public static func entropy(_ p: Double) -> Double {
        let q = min(max(p, 1e-9), 1 - 1e-9)
        return -(q * log2(q) + (1 - q) * log2(1 - q))
    }

    /// Root-mean-square standardised distance from the training embeddings (diagonal Mahalanobis).
    public static func distance(_ e: [Double], mean: [Double], precision: [Double]) -> Double {
        guard e.count == mean.count, e.count == precision.count, !e.isEmpty else { return .infinity }
        let s = e.indices.reduce(0) { $0 + pow(e[$1] - mean[$1], 2) * precision[$1] }
        return (s / Double(e.count)).squareRoot()
    }

    private func empty(_ kind: ModelKind, _ provenance: DataProvenance, _ reason: AbstentionReason, used: Int, total: Int) -> InferenceResult {
        let version = (kind == .waveform ? card?.waveform.version : card?.healthKit.version) ?? "unavailable"
        return InferenceResult(id: UUID().uuidString, date: Date(), model: kind, modelVersion: version, windowsUsed: used,
                               windowsTotal: total, abstention: reason, latencyMs: 0, provenance: provenance,
                               embedding: [], projection: [])
    }

    private func result(_ kind: ModelKind, _ spec: ModelCard.Model, outputs: [(logit: Double, embedding: [Double])],
                        total: Int, provenance: DataProvenance, latency: Double) -> InferenceResult {
        let probs = outputs.map { Self.sigmoid($0.logit / spec.temperature) }
        let mean = probs.reduce(0, +) / Double(probs.count)
        let sd = probs.count > 1 ? (probs.map { pow($0 - mean, 2) }.reduce(0, +) / Double(probs.count - 1)).squareRoot() : 0.25
        let half = 1.96 * sd / Double(probs.count).squareRoot()
        let dim = outputs[0].embedding.count
        let emb = (0..<dim).map { d in outputs.reduce(0) { $0 + $1.embedding[d] } / Double(outputs.count) }
        let dist = Self.distance(emb, mean: spec.oodMean, precision: spec.oodPrecision)
        let projection = spec.pca.map { axis in zip(axis, zip(emb, spec.oodMean)).reduce(0) { $0 + $1.0 * ($1.1.0 - $1.1.1) } }
        let ood = dist > spec.oodThreshold
        return InferenceResult(id: UUID().uuidString, date: Date(), model: kind, modelVersion: spec.version,
                               score: ood ? nil : mean, lower: ood ? nil : max(0, mean - half), upper: ood ? nil : min(1, mean + half),
                               uncertainty: ood ? nil : Self.entropy(mean), oodDistance: dist, windowsUsed: outputs.count,
                               windowsTotal: total, abstention: ood ? .outOfDistribution : nil, latencyMs: latency,
                               provenance: provenance, embedding: emb, projection: projection)
    }

    /// Model A. Abstains for anything but synthetic input: no clinically trained weights exist here.
    public func waveform(_ analysis: RecordingAnalysis, heightCm: Double?, provenance: DataProvenance) -> InferenceResult {
        let total = analysis.windows.count
        let used = analysis.usable
        if !analysis.hasPPG { return empty(.waveform, provenance, .noPPG, used: 0, total: total) }
        if provenance != .synthetic { return empty(.waveform, provenance, .notValidatedForRealData, used: used.count, total: total) }
        if total < Self.minimumWindows { return empty(.waveform, provenance, .insufficientData, used: used.count, total: total) }
        if used.count < Self.minimumWindows {
            let noisy = analysis.windows.contains { $0.quality.isMotionArtifact }
            return empty(.waveform, provenance, noisy ? .lowSignalQuality : .insufficientData, used: used.count, total: total)
        }
        guard let spec = card?.waveform, let model = load(.waveform) else {
            return empty(.waveform, provenance, .modelUnavailable, used: used.count, total: total)
        }
        do {
            let n = CardioSense.windowSamples
            let started = Date()
            let outputs = try used.map { w in
                let height = heightCm.map { Float(($0 - 170) / 10) }
                return try predict(model, [
                    "ppg": try array(w.ppg, [1, 1, n]),
                    "accel": try array(w.accel, [1, 3, n]),
                    "height": try array([height ?? 0], [1, 1]),
                    "mask": try array([1, w.hasAccel ? 1 : 0, height == nil ? 0 : 1], [1, 3]),
                ])
            }
            return result(.waveform, spec, outputs: outputs, total: total, provenance: provenance,
                          latency: Date().timeIntervalSince(started) * 1000)
        } catch {
            lastError = error.localizedDescription
            return empty(.waveform, provenance, .invalidInput, used: used.count, total: total)
        }
    }

    /// Model B, evaluated and trained separately from Model A.
    public func healthKit(_ observations: [HealthObservation], endingAt end: Date = Date()) -> InferenceResult {
        let provenance: DataProvenance = observations.contains { $0.provenance == .real } ? .real
            : observations.contains { $0.provenance == .imported } ? .imported : .synthetic
        let f = DailyFeatures.build(observations, endingAt: end)
        if observations.isEmpty { return empty(.healthKit, provenance, .insufficientData, used: 0, total: DailyFeatures.days) }
        if provenance != .synthetic { return empty(.healthKit, provenance, .notValidatedForRealData, used: f.coveredDays, total: DailyFeatures.days) }
        if f.coveredDays < Self.minimumDays || f.coverage < 0.4 {
            return empty(.healthKit, provenance, .insufficientData, used: f.coveredDays, total: DailyFeatures.days)
        }
        guard let spec = card?.healthKit, let model = load(.healthKit) else {
            return empty(.healthKit, provenance, .modelUnavailable, used: f.coveredDays, total: DailyFeatures.days)
        }
        do {
            let started = Date()
            let out = try predict(model, ["daily": try array(f.values, [1, DailyFeatures.days, 10])])
            var r = result(.healthKit, spec, outputs: [out], total: DailyFeatures.days, provenance: provenance,
                           latency: Date().timeIntervalSince(started) * 1000)
            r.windowsUsed = f.coveredDays
            // One sequence gives no window spread, so no interval is reported.
            r.lower = nil; r.upper = nil
            return r
        } catch {
            lastError = error.localizedDescription
            return empty(.healthKit, provenance, .invalidInput, used: f.coveredDays, total: DailyFeatures.days)
        }
    }
}
