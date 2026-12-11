import XCTest
import PDFKit
@testable import CardioKit

/// Loopback stand-in for WatchConnectivity.
private final class LinkTransport: SyncTransport {
    var peer: SyncEngine?
    var isReachable = true
    var dropAcknowledgements = false
    func send(_ data: Data, acknowledged: @escaping () -> Void) {
        peer?.receive(data)
        if !dropAcknowledgements { acknowledged() }
    }
}

@MainActor
final class IntegrationTests: XCTestCase {
    private func model(_ scenario: Scenario, device: String = "iPhone") async -> AppModel {
        let suite = "test-\(UUID().uuidString)"
        let m = AppModel(device: device, inMemory: true, connect: false, defaults: UserDefaults(suiteName: suite)!)
        m.consented = true
        await m.update { $0.scenario = scenario; $0.seed = 42; $0.simulatorMode = true }
        if m.latestResult(.waveform) == nil { await m.refreshProvider(); m.quickAnalysis() }
        return m
    }

    func testScenarioScoresOrderAndAbstentions() async {
        var scores: [Scenario: Double] = [:]
        for s in [Scenario.stable, .elevated, .high] {
            let r = await model(s).latestResult(.waveform)!
            XCTAssertNil(r.abstention, "\(s): \(String(describing: r.abstention))")
            XCTAssertEqual(r.provenance, .synthetic)
            XCTAssertEqual(r.embedding.count, 128)
            XCTAssertLessThanOrEqual(r.lower!, r.score!)
            scores[s] = r.score
        }
        XCTAssertLessThan(scores[.stable]!, 0.4)
        XCTAssertGreaterThan(scores[.elevated]!, scores[.stable]!)
        XCTAssertGreaterThan(scores[.high]!, 0.7)
        XCTAssertGreaterThan(scores[.high]!, scores[.elevated]!)
        let motion = await model(.motion).latestResult(.waveform)!
        XCTAssertNil(motion.score)
        XCTAssertEqual(motion.abstention, .lowSignalQuality)
        let missing = await model(.missing)
        XCTAssertNil(missing.latestResult(.waveform)!.score)
        XCTAssertEqual(missing.latestResult(.healthKit)!.abstention, .insufficientData)
    }

    func testNeverScoresRealOrImportedData() {
        let a = Pipeline.analyze(SyntheticSignal.frames(.scenario(.high), seconds: 60, seed: 1))
        for p in [DataProvenance.real, .imported] {
            let r = InferenceManager.shared.waveform(a, heightCm: 170, provenance: p)
            XCTAssertNil(r.score)
            XCTAssertEqual(r.abstention, .notValidatedForRealData)
        }
        let real = HealthObservation(id: "r", kind: .heartRate, value: 70, date: Date(), provenance: .real, source: "t")
        XCTAssertEqual(InferenceManager.shared.healthKit([real]).abstention, .notValidatedForRealData)
        XCTAssertEqual(InferenceManager.shared.healthKit([]).abstention, .insufficientData)
    }

    func testMissingAccelerometerAndHeightStillRun() {
        var p = SyntheticParameters.scenario(.stable)
        p.hasAccel = false
        let r = InferenceManager.shared.waveform(Pipeline.analyze(SyntheticSignal.frames(p, seconds: 60, seed: 5)), heightCm: nil, provenance: .synthetic)
        XCTAssertNotNil(r.score, "\(String(describing: r.abstention)) distance \(r.oodDistance ?? -1)")
    }

    func testOutOfDistributionMath() {
        XCTAssertEqual(InferenceManager.distance([1, 1], mean: [1, 1], precision: [1, 1]), 0)
        XCTAssertEqual(InferenceManager.distance([4, 4], mean: [1, 1], precision: [1, 1]), 3, accuracy: 1e-9)
        XCTAssertEqual(InferenceManager.distance([1], mean: [1, 1], precision: [1, 1]), .infinity)
        XCTAssertEqual(InferenceManager.entropy(0.5), 1, accuracy: 1e-9)
    }

    func testStoreDeduplicatesAndDeletes() {
        let store = DataStore(inMemory: true)
        let o = SyntheticSignal.history(.stable, seed: 1)
        XCTAssertEqual(store.save(o), o.count)
        XCTAssertEqual(store.save(o), 0)
        XCTAssertEqual(store.observations().count, o.count)
        store.delete(provenance: .real)
        XCTAssertEqual(store.observations().count, o.count)
        store.delete()
        XCTAssertTrue(store.observations().isEmpty)
    }

    func testSyncDefersAcknowledgesAndDeduplicates() {
        let a = SyncEngine(), b = SyncEngine()
        let link = LinkTransport()
        link.peer = b; a.transport = link
        var received = 0
        b.onReceive = { _ in received += 1 }
        link.isReachable = false
        a.enqueue(.config(SimulationConfig(scenario: .high)))
        a.enqueue(.config(SimulationConfig(scenario: .motion)))
        XCTAssertEqual(a.pending, 1, "only the newest config is kept")
        XCTAssertEqual(received, 0)
        link.isReachable = true
        link.dropAcknowledgements = true
        a.flush()
        a.flush()                       // unacknowledged, so resent
        XCTAssertEqual(received, 1, "resend must be ignored as a duplicate")
        XCTAssertEqual(a.pending, 1)
        link.dropAcknowledgements = false
        a.flush()
        XCTAssertEqual(a.pending, 0)
        XCTAssertFalse(b.receive(Data("junk".utf8)))
    }

    func testPhoneAndWatchModelsSynchronise() async {
        let phone = await model(.stable)
        let watch = await model(.stable, device: "Watch")
        let toWatch = LinkTransport(), toPhone = LinkTransport()
        toWatch.peer = watch.sync; toPhone.peer = phone.sync
        phone.sync.transport = toWatch; watch.sync.transport = toPhone
        phone.sync.flush(); watch.sync.flush()
        await phone.update { $0.scenario = .high }
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(watch.config.scenario, .high)
        XCTAssertEqual(phone.config.scenario, .high, "an older peer config must not undo a newer choice")
        XCTAssertTrue(phone.sessions.contains { $0.device == "Watch" }, "watch session reaches phone")
        phone.deleteAllData()
        XCTAssertTrue(watch.allObservations.isEmpty)
    }

    /// Switching scenario must leave a fresh result without any extra call from the UI.
    func testScenarioSwitchProducesResultImmediately() async {
        let m = await model(.stable)
        for s in [Scenario.high, .motion, .missing, .stable, .high] {
            await m.update { $0.scenario = s }
            XCTAssertNotNil(m.latestResult(.waveform), "no result after switching to \(s)")
        }
    }

    func testStaleSyntheticRecordsFromPeerStayHidden() async {
        let phone = await model(.stable)
        let stable = phone.latestResult(.waveform)!
        await phone.update { $0.scenario = .high }
        let observations = phone.observations.count
        var late = stable
        late.id = "late"; late.date = Date().addingTimeInterval(60)
        phone.apply(.result(late))
        phone.apply(.observations(SyntheticSignal.history(.stable, seed: 42)))
        XCTAssertGreaterThan(phone.latestResult(.waveform)!.score!, 0.7, "late stable result must not replace the high one")
        XCTAssertEqual(phone.observations.count, observations)
    }

    func testGuidedSessionStreamsToCompletion() async {
        let m = await model(.stable)
        await m.update { $0.speed = 100 }
        m.startStreaming(duration: 60, record: true)
        for _ in 0..<200 {
            if case .finished = m.sessionState { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard case .finished(let s) = m.sessionState else { return XCTFail("session did not finish: \(m.sessionState)") }
        XCTAssertEqual(s.totalWindows, 7)
        XCTAssertEqual(s.provenance, .synthetic)
    }

    func testImportedRecordingIsLabelledAndNotScored() async throws {
        let m = await model(.stable)
        let rows = SyntheticSignal.frames(.scenario(.high), seconds: 60, seed: 2)
            .map { "\($0.time),\($0.ppg!),\($0.accel!.x),\($0.accel!.y),\($0.accel!.z)" }
        let url = FileManager.default.temporaryDirectory.appending(path: "import-\(UUID().uuidString).csv")
        try (["time,ppg,ax,ay,az"] + rows).joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        m.importRecording(url)
        XCTAssertNil(m.errorMessage)
        let r = m.latestResult(.waveform)!
        XCTAssertEqual(r.provenance, .imported)
        XCTAssertEqual(r.abstention, .notValidatedForRealData)
    }

    func testNoCollectionWithoutConsent() async {
        let m = AppModel(device: "iPhone", inMemory: true, connect: false, defaults: UserDefaults(suiteName: "noconsent-\(UUID().uuidString)")!)
        await m.start()
        m.startStreaming(record: true)
        XCTAssertTrue(m.allObservations.isEmpty && m.allResults.isEmpty)
        guard case .failed = m.sessionState else { return XCTFail() }
    }

    func testReportsInAllFormats() async throws {
        let m = await model(.high)
        XCTAssertTrue(m.addReference(ReferenceBP(date: Date(), systolic: 128, diastolic: 82, method: .upperArmCuff, provenance: .synthetic)))
        XCTAssertFalse(m.addReference(ReferenceBP(date: Date(), systolic: 80, diastolic: 120, method: .office, provenance: .synthetic)))
        let report = m.report(days: 30)
        let csv = String(decoding: report.csv(), as: UTF8.self)
        XCTAssertTrue(csv.hasPrefix("record,date,name,value,unit,provenance,source"))
        XCTAssertTrue(csv.contains("reference_bp"))
        XCTAssertTrue(csv.contains("synthetic"))
        let json = try JSONSerialization.jsonObject(with: report.json()) as! [String: Any]
        XCTAssertNotNil(json["disclaimer"])
        XCTAssertNotNil(json["limitations"])
        XCTAssertNotNil((json["modelVersions"] as? [String: String])?["waveform"])
        let pdf = PDFDocument(data: report.pdf())!
        XCTAssertGreaterThanOrEqual(pdf.pageCount, 1)
        XCTAssertTrue(pdf.string!.contains("Research limitations"))
        XCTAssertTrue(pdf.string!.contains("SYNTHETIC"))
        XCTAssertEqual(ResearchReport.escape("=HYPERLINK(1)"), "'=HYPERLINK(1)")
        XCTAssertEqual(ResearchReport.escape("-2.5"), "-2.5")
    }
}
