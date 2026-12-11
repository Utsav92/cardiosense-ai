import Foundation
import Observation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Latest values shared with complications through the app group.
public struct WidgetSnapshot: Codable, Sendable {
    public var heartRate: Double?
    public var restingHeartRate: Double?
    public var hrv: Double?
    public var provenance: DataProvenance
    public var updated: Date
    public init(heartRate: Double?, restingHeartRate: Double?, hrv: Double?, provenance: DataProvenance, updated: Date) {
        self.heartRate = heartRate; self.restingHeartRate = restingHeartRate; self.hrv = hrv
        self.provenance = provenance; self.updated = updated
    }
    public static func load() -> WidgetSnapshot? {
        UserDefaults(suiteName: CardioSense.appGroup)?.data(forKey: "snapshot").flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }
    func store() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults(suiteName: CardioSense.appGroup)?.set(data, forKey: "snapshot") }
    }
}

@MainActor @Observable
public final class AppModel {
    public enum SessionState: Equatable { case idle, running(Double), finished(SessionSummary), failed(String) }

    public let device: String
    public let store: DataStore
    public let sync: SyncEngine
    public let inference: InferenceManager
    public let healthKit = HealthKitSensorProvider()
    public let research = ResearchSensorProvider()
    #if canImport(WatchConnectivity)
    public private(set) var transport: WatchTransport?
    #endif
    private let defaults: UserDefaults

    public var config: SimulationConfig
    public var consented: Bool { didSet { defaults.set(consented, forKey: "consented") } }
    public var notificationsEnabled: Bool { didSet { defaults.set(notificationsEnabled, forKey: "researchNotifications") } }
    public private(set) var allObservations: [HealthObservation] = []
    public private(set) var allSessions: [SessionSummary] = []
    public private(set) var allResults: [InferenceResult] = []
    public private(set) var references: [ReferenceBP] = []
    public private(set) var availability: [MetricKind: SensorAvailability] = [:]
    public private(set) var live: [SensorFrame] = []
    public private(set) var analysis: RecordingAnalysis?
    public private(set) var analysisProvenance: DataProvenance = .synthetic
    public private(set) var sessionState: SessionState = .idle
    public private(set) var isStreaming = false
    public private(set) var connection = "Unavailable"
    public private(set) var pendingSync = 0
    public private(set) var lastSync: Date?
    public private(set) var errorMessage: String?
    private var streamTask: Task<Void, Never>?

    public init(device: String, inMemory: Bool = false, connect: Bool = true, defaults: UserDefaults = .standard) {
        self.device = device
        self.defaults = defaults
        store = DataStore(inMemory: inMemory)
        let outbox = inMemory ? nil : URL.applicationSupportDirectory.appending(path: "CardioSense/sync.json")
        sync = SyncEngine(file: outbox)
        inference = InferenceManager.shared
        config = defaults.data(forKey: "config").flatMap { try? JSONDecoder().decode(SimulationConfig.self, from: $0) } ?? SimulationConfig()
        // Launch arguments, e.g. `-scenario high`, drive screenshots and UI tests.
        consented = defaults.bool(forKey: "consented")
        notificationsEnabled = defaults.bool(forKey: "researchNotifications")
        if let raw = defaults.string(forKey: "scenario"), let s = Scenario(rawValue: raw) { config.scenario = s; config.updated = Date() }
        sync.onReceive = { [weak self] payload in MainActor.assumeIsolated { self?.apply(payload) } }
        sync.onChange = { [weak self] in Task { @MainActor in self?.refreshSyncStatus() } }
        #if canImport(WatchConnectivity)
        if connect { transport = WatchTransport(engine: sync) }
        #endif
    }

    // MARK: Derived

    public var mode: DataProvenance { config.simulatorMode ? .synthetic : .real }
    /// The active mode plus imported data. Real and synthetic are never shown together.
    private func visible(_ p: DataProvenance) -> Bool { p == mode || p == .imported }
    /// Synthetic records from another scenario or seed (left over, or arriving late from the peer) stay hidden.
    private func current(_ p: DataProvenance, _ context: String?) -> Bool { visible(p) && (p != .synthetic || context == config.dataKey) }
    private func current(_ o: HealthObservation) -> Bool {
        visible(o.provenance) && (o.provenance != .synthetic || o.id.hasPrefix("syn-\(config.dataKey)-") || o.id == "syn-height-\(config.seed)")
    }
    public var observations: [HealthObservation] { allObservations.filter(current) }
    public var sessions: [SessionSummary] { allSessions.filter { current($0.provenance, $0.context) } }
    public var results: [InferenceResult] { allResults.filter { current($0.provenance, $0.context) } }
    public func latestResult(_ kind: ModelKind) -> InferenceResult? { results.last { $0.model == kind } }
    public var height: Double? { Trends.latest(observations.filter { $0.provenance == mode }, .height)?.value }
    public var provider: SensorDataProvider { config.simulatorMode ? SimulatorSensorProvider(config: config) : healthKit }

    // MARK: Lifecycle

    public func start() async {
        reload()
        await refreshProvider()
        refreshSyncStatus()
        // Show the latest simulated samples straight away, also after a relaunch.
        if config.simulatorMode, consented, live.isEmpty { live = SimulatorSensorProvider(config: config).recording(seconds: 20) }
        if config.simulatorMode, latestResult(.waveform) == nil, consented { quickAnalysis() }
        else if config.simulatorMode { analysis = analyzeSimulated(); analysisProvenance = .synthetic }
    }

    public func reload() {
        allObservations = store.observations()
        allSessions = store.sessions()
        allResults = store.results()
        references = store.references()
    }

    public func refreshSyncStatus() {
        #if canImport(WatchConnectivity)
        connection = transport?.connectionDescription ?? "Unavailable"
        #endif
        pendingSync = sync.pending
        lastSync = sync.lastSync
    }

    public func refreshProvider() async {
        let provider = self.provider
        availability = await provider.availability()
        guard consented else { return }
        do {
            let found = try await provider.observations(since: Date().addingTimeInterval(-30 * 86400))
            guard provider.provenance == mode else { return }
            store.save(found)
            reload()
            publishWidgetSnapshot()
        } catch { errorMessage = error.localizedDescription }
    }

    private func publishWidgetSnapshot() {
        let o = observations
        WidgetSnapshot(heartRate: Trends.latest(o, .heartRate)?.value,
                       restingHeartRate: Trends.latest(o, .restingHeartRate)?.value,
                       hrv: Trends.latest(o, .hrvSDNN)?.value, provenance: mode, updated: Date()).store()
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    // MARK: Configuration

    private func persistConfig() { defaults.set(try? JSONEncoder().encode(config), forKey: "config") }

    /// Changes scenario, seed, speed or mode. `publish` forwards it to the paired device.
    public func update(_ change: (inout SimulationConfig) -> Void, publish: Bool = true) async {
        var next = config
        change(&next)
        next.updated = Date()
        await adopt(next)
        if publish {
            sync.enqueue(.config(next))
            #if canImport(WatchConnectivity)
            transport?.publishContext(next)
            #endif
        }
    }

    private func adopt(_ next: SimulationConfig) async {
        let regenerate = next.scenario != config.scenario || next.seed != config.seed || next.simulatorMode != config.simulatorMode
        config = next
        persistConfig()
        guard regenerate else { return }
        stopStreaming()
        sessionState = .idle
        // Replace old synthetic records with new ones without suspending, so no view ever sees the gap.
        store.delete(provenance: .synthetic)
        analysis = nil
        live = []
        if config.simulatorMode, consented {
            store.save(SyntheticSignal.history(config.scenario, seed: config.seed))
            reload()
            live = SimulatorSensorProvider(config: config).recording(seconds: 20)
            publishWidgetSnapshot()
            quickAnalysis()
        } else {
            reload()
        }
        await refreshProvider()
    }

    // MARK: Collection and inference

    private func analyzeSimulated() -> RecordingAnalysis {
        Pipeline.analyze(SimulatorSensorProvider(config: config).recording(seconds: 60))
    }

    /// Analyses a full simulated recording at once (no replay) so dashboards have something to show.
    public func quickAnalysis() {
        guard consented, config.simulatorMode else { return }
        let a = analyzeSimulated()
        if live.isEmpty { live = Array(SimulatorSensorProvider(config: config).recording(seconds: 20)) }
        finish(a, provenance: .synthetic, source: SimulatorSensorProvider(config: config).name)
    }

    private func finish(_ a: RecordingAnalysis, provenance: DataProvenance, source: String) {
        analysis = a
        analysisProvenance = provenance
        let context = provenance == .synthetic ? config.dataKey : nil
        var summary = a.summary(provenance: provenance, source: source, device: device)
        summary.context = context
        let heightCm = provenance == .imported ? research.height : height
        var waveform = inference.waveform(a, heightCm: heightCm, provenance: provenance)
        var daily = inference.healthKit(provenance == .synthetic ? observations.filter { $0.provenance == .synthetic }
                                        : allObservations.filter { $0.provenance == provenance })
        waveform.context = context
        daily.context = context
        store.save([summary])
        store.save([waveform, daily])
        reload()
        sync.enqueue(.session(summary))
        sync.enqueue(.result(waveform))
        sync.enqueue(.result(daily))
        refreshSyncStatus()
    }

    /// Guided resting session, or a live preview when `record` is false.
    public func startStreaming(duration: Double = 60, record: Bool) {
        guard consented else { sessionState = .failed(ProviderError.noConsent.localizedDescription); return }
        stopStreaming()
        let provider = self.provider
        live = []
        isStreaming = true
        if record { sessionState = .running(0) }
        streamTask = Task { [weak self] in
            var collected: [SensorFrame] = []
            for await batch in provider.frames(duration: duration) {
                guard let self, !Task.isCancelled else { return }
                collected += batch
                self.live = Array((self.live + batch).suffix(Int(CardioSense.sampleRate * 20)))
                if record { self.sessionState = .running(min(1, (collected.last?.time ?? 0) / duration)) }
            }
            guard let self, !Task.isCancelled else { return }
            self.isStreaming = false
            guard record else { return }
            if collected.isEmpty {
                self.sessionState = .failed("No sensor data arrived. This device may not support motion collection.")
                return
            }
            let a = Pipeline.analyze(collected)
            self.finish(a, provenance: provider.provenance, source: provider.name)
            self.sessionState = .finished(a.summary(provenance: provider.provenance, source: provider.name, device: self.device))
        }
    }

    public func stopStreaming() {
        streamTask?.cancel()
        streamTask = nil
        isStreaming = false
        if case .running = sessionState { sessionState = .idle }
    }

    /// Movement during a running session, for the live quality indicator.
    public var liveMotionRMS: Double { DSP.motionRMS(live.suffix(Int(CardioSense.sampleRate * 3)).compactMap(\.accel)) }

    public func importRecording(_ url: URL, heightCm: Double? = nil) {
        guard consented else { errorMessage = ProviderError.noConsent.localizedDescription; return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try research.load(url: url)
            live = Array(research.recording.suffix(1000))
            finish(Pipeline.analyze(research.recording), provenance: .imported, source: research.name)
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    // MARK: Permissions, records, deletion

    public func requestHealthAccess() async {
        guard consented else { errorMessage = ProviderError.noConsent.localizedDescription; return }
        do { try await healthKit.requestAuthorization(); errorMessage = nil }
        catch { errorMessage = error.localizedDescription }
        await refreshProvider()
    }

    @discardableResult
    public func addReference(_ r: ReferenceBP) -> Bool {
        guard r.isPlausible else { errorMessage = "Those blood pressure values are not plausible."; return false }
        store.save([r]); reload(); errorMessage = nil
        return true
    }

    public func deleteAllData(propagate: Bool = true) {
        stopStreaming()
        store.delete()
        research.clear()
        analysis = nil
        live = []
        sessionState = .idle
        reload()
        UserDefaults(suiteName: CardioSense.appGroup)?.removeObject(forKey: "snapshot")
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
        if propagate { sync.enqueue(.deleteAll) }
    }

    public func report(days: Int) -> ResearchReport {
        ResearchReport(periodDays: days, observations: observations, sessions: sessions, results: results,
                       references: references.filter { visible($0.provenance) }, card: inference.card)
    }

    public func syncNow() {
        sync.enqueue(.config(config))
        sync.enqueue(.modelConfig(version: inference.card?.waveform.version ?? "none", minimumWindows: InferenceManager.minimumWindows))
        sync.enqueue(.summary(Array(observations.suffix(120)), Array(sessions.suffix(5)),
                              results.suffix(4).map { var r = $0; r.embedding = []; return r }))
        sync.flush()
        refreshSyncStatus()
    }

    public private(set) var peerModelVersion: String?

    public func apply(_ payload: SyncPayload) {
        // The peer's records are kept only after consent on this device.
        switch payload {
        case .config(let c):
            // Compare when applying, not on arrival: a newer local choice may land in between.
            Task { if c.updated > config.updated { await adopt(c) } }
        case .deleteAll:
            deleteAllData(propagate: false)
        case .modelConfig(let version, _):
            peerModelVersion = version
        case .observations(let o) where consented:
            store.save(o)
        case .session(let s) where consented:
            store.save([s])
        case .result(let r) where consented:
            store.save([r])
        case .summary(let o, let s, let r) where consented:
            store.save(o); store.save(s); store.save(r)
        default:
            break
        }
        reload()
        refreshSyncStatus()
    }
}
