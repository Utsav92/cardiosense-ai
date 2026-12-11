import Foundation

public enum ProviderError: LocalizedError {
    case unsupported(String), badFile(String), noConsent
    public var errorDescription: String? {
        switch self {
        case .unsupported(let s): return "Unsupported: \(s)"
        case .badFile(let s): return "Could not import: \(s)"
        case .noConsent: return "Research consent is required first."
        }
    }
}

/// Interchangeable data source. Every record it returns carries `provenance`.
public protocol SensorDataProvider: AnyObject {
    var name: String { get }
    var provenance: DataProvenance { get }
    func availability() async -> [MetricKind: SensorAvailability]
    func requestAuthorization() async throws
    func observations(since: Date) async throws -> [HealthObservation]
    /// Batches of frames from a foreground collection session. Ends after `duration` seconds of data.
    func frames(duration: Double) -> AsyncStream<[SensorFrame]>
}

public final class SimulatorSensorProvider: SensorDataProvider {
    public let config: SimulationConfig
    public init(config: SimulationConfig) { self.config = config }
    public var name: String { "Synthetic · \(config.scenario.title) · seed \(config.seed)" }
    public var provenance: DataProvenance { .synthetic }

    public func availability() async -> [MetricKind: SensorAvailability] {
        var out: [MetricKind: SensorAvailability] = [:]
        for k in MetricKind.allCases { out[k] = .available }
        out[.heartbeatSeries] = .unsupported
        out[.activeEnergy] = .noData
        if config.scenario == .missing { out[.accelerometer] = .noData; out[.gyroscope] = .noData; out[.height] = .noData }
        return out
    }
    public func requestAuthorization() async throws {}
    public func observations(since: Date) async throws -> [HealthObservation] {
        SyntheticSignal.history(config.scenario, seed: config.seed).filter { $0.date >= since }
    }
    public func recording(seconds: Double) -> [SensorFrame] {
        SyntheticSignal.frames(.scenario(config.scenario), seconds: seconds, seed: config.seed)
    }
    /// Replays the deterministic recording at `config.speed` × real time.
    public func frames(duration: Double) -> AsyncStream<[SensorFrame]> {
        let all = recording(seconds: duration)
        let batch = max(1, Int(CardioSense.sampleRate * 0.2 * max(0.25, config.speed)))
        return AsyncStream { continuation in
            let task = Task {
                var i = 0
                while i < all.count && !Task.isCancelled {
                    continuation.yield(Array(all[i..<min(all.count, i + batch)]))
                    i += batch
                    try? await Task.sleep(for: .milliseconds(200))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Imported research recordings (CSV or JSON) and, through `BLESensor`, supported external devices.
public final class ResearchSensorProvider: SensorDataProvider {
    public private(set) var recording: [SensorFrame] = []
    public private(set) var fileName = "No file imported"
    public private(set) var height: Double?
    public init() {}
    public var name: String { "Imported · \(fileName)" }
    public var provenance: DataProvenance { .imported }

    public func availability() async -> [MetricKind: SensorAvailability] {
        var out: [MetricKind: SensorAvailability] = [:]
        for k in MetricKind.allCases { out[k] = .unsupported }
        out[.ppg] = recording.contains { $0.ppg != nil } ? .available : .noData
        out[.accelerometer] = recording.contains { $0.accel != nil } ? .available : .noData
        out[.gyroscope] = recording.contains { $0.gyro != nil } ? .available : .noData
        out[.heartRate] = recording.contains { $0.heartRate != nil } ? .available : .noData
        return out
    }
    public func requestAuthorization() async throws {}
    public func observations(since: Date) async throws -> [HealthObservation] { [] }
    public func clear() { recording = []; fileName = "No file imported"; height = nil }

    public func load(url: URL) throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        recording = try url.pathExtension.lowercased() == "json" ? Self.parseJSON(Data(text.utf8)) : Self.parseCSV(text)
        fileName = url.lastPathComponent
    }

    public static func parseJSON(_ data: Data) throws -> [SensorFrame] {
        let frames = try JSONDecoder().decode([SensorFrame].self, from: data)
        guard !frames.isEmpty else { throw ProviderError.badFile("no frames") }
        return frames.sorted { $0.time < $1.time }
    }

    /// Header row with `time` (seconds) and any of: ppg, ax, ay, az, gx, gy, gz, hr. Empty cells are missing.
    public static func parseCSV(_ text: String) throws -> [SensorFrame] {
        let lines = text.split(whereSeparator: \.isNewline)
        guard let head = lines.first else { throw ProviderError.badFile("empty file") }
        let cols = head.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let timeColumn = cols.firstIndex(of: "time") else { throw ProviderError.badFile("missing 'time' column") }
        var out: [SensorFrame] = []
        for (row, line) in lines.dropFirst().enumerated() {
            let cells = line.split(separator: ",", omittingEmptySubsequences: false)
            func value(_ name: String) -> Double? {
                guard let i = cols.firstIndex(of: name), i < cells.count, let v = Double(cells[i].trimmingCharacters(in: .whitespaces)), v.isFinite else { return nil }
                return v
            }
            guard timeColumn < cells.count, let t = value("time") else { throw ProviderError.badFile("bad time on row \(row + 2)") }
            func vector(_ a: String, _ b: String, _ c: String) -> Vector3? {
                guard let x = value(a), let y = value(b), let z = value(c) else { return nil }
                return Vector3(x, y, z)
            }
            out.append(SensorFrame(time: t, ppg: value("ppg"), accel: vector("ax", "ay", "az"),
                                   gyro: vector("gx", "gy", "gz"), heartRate: value("hr")))
        }
        guard !out.isEmpty else { throw ProviderError.badFile("no data rows") }
        guard out.count <= 2_000_000 else { throw ProviderError.badFile("more than 2,000,000 rows") }
        return out.sorted { $0.time < $1.time }
    }

    public func frames(duration: Double) -> AsyncStream<[SensorFrame]> {
        let start = recording.first?.time ?? 0
        let all = recording.filter { $0.time - start < duration }
        return AsyncStream { continuation in
            let task = Task {
                var i = 0
                while i < all.count && !Task.isCancelled {
                    continuation.yield(Array(all[i..<min(all.count, i + 40)]))
                    i += 40
                    try? await Task.sleep(for: .milliseconds(200))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
