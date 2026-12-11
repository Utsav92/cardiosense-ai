import Foundation
#if canImport(WatchConnectivity)
import WatchConnectivity
#endif

public enum SyncPayload: Codable, Sendable {
    case observations([HealthObservation])
    case session(SessionSummary)
    case result(InferenceResult)
    case config(SimulationConfig)
    case modelConfig(version: String, minimumWindows: Int)
    case summary([HealthObservation], [SessionSummary], [InferenceResult])
    case deleteAll
}

public struct SyncMessage: Codable, Identifiable, Sendable {
    public var id: String
    public var sent: Date
    public var payload: SyncPayload
    public init(_ payload: SyncPayload, id: String = UUID().uuidString) { self.id = id; self.sent = Date(); self.payload = payload }
}

public protocol SyncTransport: AnyObject {
    var isReachable: Bool { get }
    /// `acknowledged` is called only once the peer has confirmed receipt.
    func send(_ data: Data, acknowledged: @escaping () -> Void)
}

/// Outbox with deferred delivery, and an inbox that drops duplicates.
public final class SyncEngine: @unchecked Sendable {
    public weak var transport: SyncTransport?
    public var onReceive: ((SyncPayload) -> Void)?
    public var onChange: (() -> Void)?
    private let lock = NSRecursiveLock()
    private let file: URL?
    private var state = State()
    private struct State: Codable {
        var outbox: [SyncMessage] = []
        var seen: [String] = []
        var lastSync: Date?
    }

    public init(file: URL? = nil) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(State.self, from: data) { state = s }
    }

    public var pending: Int { lock.withLock { state.outbox.count } }
    public var lastSync: Date? { lock.withLock { state.lastSync } }
    public var isReachable: Bool { transport?.isReachable ?? false }

    private func persist() {
        if let file, let data = try? JSONEncoder().encode(state) { try? data.write(to: file, options: .atomic) }
        onChange?()
    }

    public func enqueue(_ payload: SyncPayload) {
        lock.withLock {
            // Only the newest configuration matters.
            if case .config = payload { state.outbox.removeAll { if case .config = $0.payload { return true }; return false } }
            if case .deleteAll = payload { state.outbox.removeAll() }
            state.outbox.append(SyncMessage(payload))
            if state.outbox.count > 200 { state.outbox.removeFirst(state.outbox.count - 200) }
            persist()
        }
        flush()
    }

    public func flush() {
        guard let transport, transport.isReachable else { return }
        for message in lock.withLock({ state.outbox }) {
            guard let data = try? JSONEncoder().encode(message) else { continue }
            transport.send(data) { [weak self] in
                guard let self else { return }
                self.lock.withLock {
                    self.state.outbox.removeAll { $0.id == message.id }
                    self.state.lastSync = Date()
                    self.persist()
                }
            }
        }
    }

    /// Returns false when the message was already processed or unreadable.
    @discardableResult
    public func receive(_ data: Data) -> Bool {
        guard let message = try? JSONDecoder().decode(SyncMessage.self, from: data) else { return false }
        let fresh: Bool = lock.withLock {
            if state.seen.contains(message.id) { return false }
            state.seen = Array((state.seen + [message.id]).suffix(1000))
            state.lastSync = Date()
            persist()
            return true
        }
        if fresh { onReceive?(message.payload) }
        return fresh
    }
}

#if canImport(WatchConnectivity)
public final class WatchTransport: NSObject, SyncTransport, WCSessionDelegate {
    private let engine: SyncEngine
    private var inFlight = Set<Int>()

    public init(engine: SyncEngine) {
        self.engine = engine
        super.init()
        engine.transport = self
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    public var connectionDescription: String {
        guard WCSession.isSupported() else { return "Unsupported" }
        let s = WCSession.default
        guard s.activationState == .activated else { return "Activating" }
        #if os(iOS)
        if !s.isPaired { return "No watch paired" }
        if !s.isWatchAppInstalled { return "Watch app not installed" }
        #endif
        return s.isReachable ? "Connected" : "Not reachable · queued"
    }
    public var isReachable: Bool { WCSession.isSupported() && WCSession.default.activationState == .activated && WCSession.default.isReachable }

    public func send(_ data: Data, acknowledged: @escaping () -> Void) {
        let key = data.hashValue
        DispatchQueue.main.async { [self] in
            guard !inFlight.contains(key) else { return }
            inFlight.insert(key)
            WCSession.default.sendMessageData(data, replyHandler: { _ in
                DispatchQueue.main.async { self.inFlight.remove(key); acknowledged() }
            }, errorHandler: { _ in DispatchQueue.main.async { self.inFlight.remove(key) } })
        }
    }

    /// Latest-state channel that survives the peer being asleep.
    public func publishContext(_ config: SimulationConfig) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              let data = try? JSONEncoder().encode(config) else { return }
        try? WCSession.default.updateApplicationContext(["config": data])
    }

    private func handleContext(_ context: [String: Any]) {
        guard let data = context["config"] as? Data, let config = try? JSONDecoder().decode(SimulationConfig.self, from: data) else { return }
        DispatchQueue.main.async { self.engine.onReceive?(.config(config)) }
    }

    public func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        handleContext(session.receivedApplicationContext)
        DispatchQueue.main.async { self.engine.flush(); self.engine.onChange?() }
    }
    public func sessionReachabilityDidChange(_ session: WCSession) {
        DispatchQueue.main.async { self.engine.flush(); self.engine.onChange?() }
    }
    public func session(_ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void) {
        DispatchQueue.main.async { self.engine.receive(data); replyHandler(Data()) }
    }
    public func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) { handleContext(context) }
    #if os(iOS)
    public func sessionDidBecomeInactive(_ session: WCSession) {}
    public func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    #endif
}
#endif
