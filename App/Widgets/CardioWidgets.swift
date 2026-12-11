import SwiftUI
import WidgetKit
import CardioKit

struct Entry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: Date(), snapshot: nil) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry(date: Date(), snapshot: WidgetSnapshot.load())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry(date: Date(), snapshot: WidgetSnapshot.load())], policy: .after(Date().addingTimeInterval(1800))))
    }
}

/// Complications show measured or synthetic metrics only, never a model score.
struct MetricView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry
    var body: some View {
        let s = entry.snapshot
        let hr = s?.heartRate.map { "\(Int($0.rounded()))" } ?? "—"
        let hrv = s?.hrv.map { "\(Int($0.rounded()))" } ?? "—"
        let tag = s?.provenance == .synthetic ? "SYN" : s == nil ? "" : "HK"
        Group {
            switch family {
            case .accessoryCircular:
                VStack(spacing: 0) {
                    Image(systemName: "heart.fill").font(.caption2)
                    Text(hr).font(.title3.bold())
                    Text(tag).font(.system(size: 8))
                }
            case .accessoryCorner:
                Text(hr).font(.title3.bold()).widgetLabel("HR \(tag)")
            case .accessoryInline:
                Text("♥ \(hr) bpm · HRV \(hrv) \(tag)")
            default:
                VStack(alignment: .leading) {
                    Label("CardioSense \(tag)", systemImage: "heart.text.square").font(.caption.bold())
                    Text("HR \(hr) bpm · HRV \(hrv) ms")
                    Text("Resting \(s?.restingHeartRate.map { "\(Int($0.rounded()))" } ?? "—") bpm")
                }
                .font(.footnote)
            }
        }
        .containerBackground(.clear, for: .widget)
    }
}

@main
struct CardioWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "CardioMetrics", provider: Provider()) { MetricView(entry: $0) }
            .configurationDisplayName("Cardio metrics")
            .description("Latest heart rate and HRV. Research use only.")
            .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}
