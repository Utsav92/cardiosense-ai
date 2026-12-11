import SwiftUI
import CardioKit

struct TrendsView: View {
    @Environment(AppModel.self) private var model
    @State private var days = 7

    private let rows: [(MetricKind, Color, Bool)] = [(.heartRate, .red, false), (.restingHeartRate, .pink, false),
        (.hrvSDNN, .purple, false), (.steps, .green, true), (.sleepHours, .indigo, true),
        (.respiratoryRate, .teal, false), (.bloodOxygen, .cyan, false)]

    var body: some View {
        Page {
            Picker("Range", selection: $days) {
                Text("7 days").tag(7)
                Text("30 days").tag(30)
            }
            .pickerStyle(.segmented).accessibilityIdentifier("rangePicker")
            ForEach(rows, id: \.0) { kind, color, bars in
                let points = Trends.daily(model.observations, kind: kind, days: days)
                Card(kind.title, provenance: points.last?.provenance) {
                    if !points.isEmpty {
                        let mean = points.map(\.value).reduce(0, +) / Double(points.count)
                        Text("Mean \(mean, specifier: "%.1f") \(kind.unit) · \(points.count) of \(days) days")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    TrendChart(points, color: color, bars: bars).frame(height: 120)
                }
            }
        }
    }
}
