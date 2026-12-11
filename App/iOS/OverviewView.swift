import SwiftUI
import CardioKit

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    private func metric(_ kind: MetricKind, _ icon: String, _ color: Color) -> some View {
        let latest = Trends.latest(model.observations, kind)
        return Card {
            Label(kind.title, systemImage: icon).font(.caption.bold()).foregroundStyle(color)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(latest.map { $0.value.formatted(.number.precision(.fractionLength($0.kind == .sleepHours ? 1 : 0))) } ?? "—")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                Text(kind.unit).font(.caption).foregroundStyle(.secondary)
            }
            if let latest { ProvenanceBadge(latest.provenance) } else { Text("No data").font(.caption2).foregroundStyle(.secondary) }
        }
    }

    var body: some View {
        Page {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                metric(.heartRate, "heart.fill", .red)
                metric(.restingHeartRate, "bed.double.fill", .pink)
                metric(.hrvSDNN, "waveform.path", .purple)
                metric(.sleepHours, "moon.zzz.fill", .indigo)
            }
            ResultCard(result: model.latestResult(.waveform), kind: .waveform)
            Card("Resting heart rate · 30 days", provenance: model.mode) {
                TrendChart(Trends.daily(model.observations, kind: .restingHeartRate, days: 30), color: .pink).frame(height: 130)
            }
            Card("HRV · 30 days", provenance: model.mode) {
                TrendChart(Trends.daily(model.observations, kind: .hrvSDNN, days: 30), color: .purple).frame(height: 130)
            }
            Card("Sensor coverage") {
                let coverage = Trends.coverage(model.observations, days: 30)
                ProgressView(value: coverage)
                Text("\(Int(coverage * 100))% of daily metrics present over 30 days").font(.caption)
                ForEach([MetricKind.heartRate, .hrvSDNN, .sleepHours, .accelerometer, .ppg], id: \.self) { k in
                    HStack {
                        Text(k.title).font(.subheadline)
                        Spacer()
                        Text(model.availability[k]?.label ?? "…").font(.caption)
                            .foregroundStyle(model.availability[k] == .available ? .green : .secondary)
                    }
                }
            }
            Card("Watch synchronization") {
                LabeledContent("Connection", value: model.connection)
                LabeledContent("Queued messages", value: "\(model.pendingSync)")
                LabeledContent("Last exchange", value: model.lastSync?.formatted(date: .omitted, time: .standard) ?? "Never")
                Button("Sync now") { model.syncNow() }.accessibilityIdentifier("syncNow")
            }
        }
        .task {
            while !Task.isCancelled { model.refreshSyncStatus(); try? await Task.sleep(for: .seconds(2)) }
        }
    }
}
