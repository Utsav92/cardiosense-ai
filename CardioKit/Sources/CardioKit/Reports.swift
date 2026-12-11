import Foundation
import CoreGraphics
import CoreText

public struct DailyPoint: Identifiable, Hashable, Sendable {
    public var date: Date
    public var value: Double
    public var provenance: DataProvenance
    public var id: String { "\(date.timeIntervalSince1970)-\(provenance.rawValue)" }
}

public enum Trends {
    /// Daily means per provenance; real and synthetic values are never averaged together.
    public static func daily(_ observations: [HealthObservation], kind: MetricKind, days: Int, now: Date = Date()) -> [DailyPoint] {
        let calendar = Calendar.current
        let from = calendar.date(byAdding: .day, value: -(days - 1), to: calendar.startOfDay(for: now))!
        let groups = Dictionary(grouping: observations.filter { $0.kind == kind && $0.date >= from && $0.value.isFinite }) {
            "\(calendar.startOfDay(for: $0.date).timeIntervalSince1970)|\($0.provenance.rawValue)"
        }
        return groups.values.map { g in
            DailyPoint(date: calendar.startOfDay(for: g[0].date), value: g.map(\.value).reduce(0, +) / Double(g.count), provenance: g[0].provenance)
        }.sorted { $0.date < $1.date }
    }

    public static func latest(_ observations: [HealthObservation], _ kind: MetricKind) -> HealthObservation? {
        observations.filter { $0.kind == kind }.max { $0.date < $1.date }
    }

    public static func coverage(_ observations: [HealthObservation], days: Int, now: Date = Date()) -> Double {
        let kinds: [MetricKind] = [.heartRate, .restingHeartRate, .hrvSDNN, .steps, .sleepHours]
        let n = kinds.reduce(0) { $0 + Set(daily(observations, kind: $1, days: days, now: now).map(\.date)).count }
        return min(1, Double(n) / Double(days * kinds.count))
    }
}

public struct ResearchReport: Codable, Sendable {
    public var title = "CardioSense AI — Cardiovascular Research Report"
    public var generated: Date
    public var periodDays: Int
    public var disclaimer = CardioSense.disclaimer
    public var observations: [HealthObservation]
    public var sessions: [SessionSummary]
    public var results: [InferenceResult]
    public var references: [ReferenceBP]
    public var modelVersions: [String: String]
    public var datasetProvenance: [String: String]
    public var limitations: [String] = ResearchReport.standardLimitations

    public static let standardLimitations = [
        "No model in this build has been clinically validated. Bundled models are trained on synthetic signals only.",
        "Apple Watch does not provide raw optical (PPG) waveforms to third-party apps.",
        "Pulse morphology features are research variables, not established diagnostic indicators.",
        "Consumer sensor data are sparse and intermittent; background collection is not assumed.",
        "Experimental scores are not blood pressure measurements, diagnoses or medication advice.",
        "Confirm any concern with a validated upper-arm cuff and a clinician.",
    ]

    public init(periodDays: Int, observations: [HealthObservation], sessions: [SessionSummary], results: [InferenceResult],
                references: [ReferenceBP], card: ModelCard?, now: Date = Date()) {
        let from = now.addingTimeInterval(-Double(periodDays) * 86400)
        generated = now
        self.periodDays = periodDays
        self.observations = observations.filter { $0.date >= from }
        self.sessions = sessions.filter { $0.date >= from }
        // Embeddings are large and meaningless to a reader.
        self.results = results.filter { $0.date >= from }.map { var r = $0; r.embedding = []; return r }
        self.references = references.filter { $0.date >= from }
        modelVersions = card.map { ["waveform": $0.waveform.version, "healthKit": $0.healthKit.version] } ?? [:]
        datasetProvenance = card.map { ["waveform": $0.waveform.trainingData, "healthKit": $0.healthKit.trainingData] } ?? [:]
    }

    public func json() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return try e.encode(self)
    }

    static func escape(_ s: String) -> String {
        var v = s
        // Neutralise spreadsheet formula injection from imported file names.
        if let f = v.first, "=+-@".contains(f), Double(v) == nil { v = "'" + v }
        return v.contains(where: { ",\"\n".contains($0) }) ? "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : v
    }

    public func csv() -> Data {
        let iso = ISO8601DateFormatter()
        var rows = [["record", "date", "name", "value", "unit", "provenance", "source"]]
        for o in observations {
            rows.append(["observation", iso.string(from: o.date), o.kind.rawValue, String(format: "%.3f", o.value), o.kind.unit, o.provenance.rawValue, o.source])
        }
        for s in sessions {
            rows.append(["session", iso.string(from: s.date), "usable_windows/total", "\(s.usableWindows)/\(s.totalWindows)",
                         "sqi=" + String(format: "%.2f", s.meanSQI), s.provenance.rawValue, s.source])
        }
        for r in results {
            rows.append(["experimental_result", iso.string(from: r.date), r.model.rawValue,
                         r.score.map { String(format: "%.3f", $0) } ?? "abstained:\(r.abstention?.rawValue ?? "")",
                         "score", r.provenance.rawValue, r.modelVersion])
        }
        for b in references {
            rows.append(["reference_bp", iso.string(from: b.date), b.method.rawValue, "\(b.systolic)/\(b.diastolic)", "mmHg", b.provenance.rawValue, "manual entry"])
        }
        rows.append(["disclaimer", iso.string(from: generated), disclaimer, "", "", "", ""])
        return Data(rows.map { $0.map(Self.escape).joined(separator: ",") }.joined(separator: "\n").utf8)
    }

    public func lines() -> [(String, Bool)] {
        let df = DateFormatter(); df.dateStyle = .medium; df.timeStyle = .short
        var out: [(String, Bool)] = []
        func head(_ s: String) { out.append(("", false)); out.append((s, true)) }
        func line(_ s: String) { out.append((s, false)) }
        out.append((title, true))
        line("Generated \(df.string(from: generated)) · last \(periodDays) days")
        line(disclaimer)
        head("Recorded health observations")
        for kind in MetricKind.allCases {
            let v = observations.filter { $0.kind == kind }
            guard !v.isEmpty else { continue }
            for p in DataProvenance.allCases {
                let g = v.filter { $0.provenance == p }.map(\.value)
                guard !g.isEmpty else { continue }
                line(String(format: "[%@] %@: n=%d, mean %.1f, range %.1f–%.1f %@", p.label, kind.title, g.count,
                            g.reduce(0, +) / Double(g.count), g.min()!, g.max()!, kind.unit))
            }
        }
        if observations.isEmpty { line("None recorded.") }
        head("Longitudinal trends (second half vs first half of period)")
        let mid = generated.addingTimeInterval(-Double(periodDays) * 43200)
        for kind in [MetricKind.heartRate, .restingHeartRate, .hrvSDNN, .steps, .sleepHours] {
            for p in DataProvenance.allCases {
                let g = observations.filter { $0.kind == kind && $0.provenance == p }
                let a = g.filter { $0.date < mid }.map(\.value), b = g.filter { $0.date >= mid }.map(\.value)
                guard !a.isEmpty, !b.isEmpty else { continue }
                let change = b.reduce(0, +) / Double(b.count) - a.reduce(0, +) / Double(a.count)
                line(String(format: "[%@] %@: %+.1f %@", p.label, kind.title, change, kind.unit))
            }
        }
        head("Sensor quality")
        for s in sessions.suffix(15) {
            line(String(format: "[%@] %@ · %d/%d usable windows · SQI %.2f · motion %.0f%% · %@", s.provenance.label,
                        df.string(from: s.date), s.usableWindows, s.totalWindows, s.meanSQI, s.motionFraction * 100, s.device))
        }
        if sessions.isEmpty { line("No collection sessions.") }
        head("Experimental model results")
        for r in results.suffix(15) {
            let v = r.score.map { String(format: "score %.2f (%@)", $0, r.band) } ?? "abstained: \(r.abstention?.message ?? "")"
            line("[\(r.provenance.label)] \(df.string(from: r.date)) · \(r.model.title) \(r.modelVersion) · \(v)")
        }
        if results.isEmpty { line("No results.") }
        head("Reference blood pressure measurements")
        for b in references.suffix(20) {
            line("[\(b.provenance.label)] \(df.string(from: b.date)) · \(b.systolic)/\(b.diastolic) mmHg · \(b.method.rawValue)")
        }
        if references.isEmpty { line("None entered.") }
        head("Dataset provenance")
        for (k, v) in datasetProvenance.sorted(by: { $0.key < $1.key }) { line("\(k) (\(modelVersions[k] ?? "?")): \(v)") }
        head("Research limitations")
        limitations.forEach { line("• " + $0) }
        return out
    }

    public func pdf() -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        let regular = CTFontCreateWithName("Helvetica" as CFString, 9.5, nil)
        let bold = CTFontCreateWithName("Helvetica-Bold" as CFString, 12, nil)
        var y: CGFloat = 0
        var open = false
        func newPage() {
            if open { ctx.endPDFPage() }
            ctx.beginPDFPage(nil); open = true; y = 744
        }
        newPage()
        for (text, isBold) in lines() {
            let attributes = [kCTFontAttributeName: isBold ? bold : regular] as CFDictionary
            let string = CFAttributedStringCreate(nil, text as CFString, attributes)!
            let setter = CTTypesetterCreateWithAttributedString(string)
            let length = CFAttributedStringGetLength(string)
            var start = 0
            repeat {
                if y < 56 { newPage() }
                let count = length == 0 ? 0 : max(1, CTTypesetterSuggestLineBreak(setter, start, 516))
                if count > 0 {
                    ctx.textPosition = CGPoint(x: 48, y: y)
                    CTLineDraw(CTTypesetterCreateLine(setter, CFRange(location: start, length: count)), ctx)
                }
                y -= isBold ? 18 : 13
                start += count
            } while start < length
        }
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }
}
