import Foundation
import SwiftData

/// One table; the unique id gives duplicate detection for free.
@Model public final class StoredRecord {
    @Attribute(.unique) public var id: String
    public var type: String
    public var date: Date
    public var provenance: String
    public var payload: Data
    public init(id: String, type: String, date: Date, provenance: String, payload: Data) {
        self.id = id; self.type = type; self.date = date; self.provenance = provenance; self.payload = payload
    }
}

public enum RecordType: String { case observation, session, inference, reference }

/// Local-only persistence. No CloudKit, no network.
@MainActor public final class DataStore {
    public let container: ModelContainer
    private var context: ModelContext { container.mainContext }

    public init(inMemory: Bool = false) {
        let schema = Schema([StoredRecord.self])
        var config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory, cloudKitDatabase: .none)
        if !inMemory {
            let dir = URL.applicationSupportDirectory.appending(path: "CardioSense", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            #if !os(macOS)
            // Encrypted at rest whenever the device is locked.
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: dir.path)
            #endif
            var excluded = dir
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try? excluded.setResourceValues(values)
            config = ModelConfiguration(schema: schema, url: dir.appending(path: "records.store"), cloudKitDatabase: .none)
        }
        do { container = try ModelContainer(for: schema, configurations: config) }
        catch { fatalError("Cannot open local store: \(error)") }
    }

    /// Returns how many records were new.
    @discardableResult
    private func upsert<T: Encodable>(_ items: [T], _ type: RecordType, key: (T) -> (String, Date, DataProvenance)) -> Int {
        let raw = type.rawValue
        let existing = (try? context.fetch(FetchDescriptor<StoredRecord>(predicate: #Predicate { $0.type == raw }))) ?? []
        var byID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var added = 0
        for item in items {
            let (id, date, provenance) = key(item)
            guard let data = try? JSONEncoder().encode(item) else { continue }
            let full = "\(raw):\(id)"
            if let row = byID[full] { row.payload = data; row.date = date }
            else {
                let row = StoredRecord(id: full, type: raw, date: date, provenance: provenance.rawValue, payload: data)
                context.insert(row); byID[full] = row; added += 1
            }
        }
        try? context.save()
        return added
    }

    private func all<T: Decodable>(_ type: RecordType) -> [T] {
        let raw = type.rawValue
        let rows = (try? context.fetch(FetchDescriptor<StoredRecord>(predicate: #Predicate { $0.type == raw }, sortBy: [SortDescriptor(\.date)]))) ?? []
        return rows.compactMap { try? JSONDecoder().decode(T.self, from: $0.payload) }
    }

    @discardableResult public func save(_ x: [HealthObservation]) -> Int { upsert(x, .observation) { ($0.id, $0.date, $0.provenance) } }
    @discardableResult public func save(_ x: [SessionSummary]) -> Int { upsert(x, .session) { ($0.id, $0.date, $0.provenance) } }
    @discardableResult public func save(_ x: [InferenceResult]) -> Int { upsert(x, .inference) { ($0.id, $0.date, $0.provenance) } }
    @discardableResult public func save(_ x: [ReferenceBP]) -> Int { upsert(x, .reference) { ($0.id, $0.date, $0.provenance) } }

    public func observations() -> [HealthObservation] { all(.observation) }
    public func sessions() -> [SessionSummary] { all(.session) }
    public func results() -> [InferenceResult] { all(.inference) }
    public func references() -> [ReferenceBP] { all(.reference) }

    public func delete(provenance: DataProvenance? = nil) {
        let rows = (try? context.fetch(FetchDescriptor<StoredRecord>())) ?? []
        for r in rows where provenance == nil || r.provenance == provenance!.rawValue { context.delete(r) }
        try? context.save()
    }
}
