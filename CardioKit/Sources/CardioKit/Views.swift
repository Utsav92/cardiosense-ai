import SwiftUI
import Charts

public extension DataProvenance {
    var color: Color {
        switch self {
        case .real: return .green
        case .imported: return .blue
        case .synthetic: return .orange
        }
    }
}

public struct ProvenanceBadge: View {
    let provenance: DataProvenance
    public init(_ provenance: DataProvenance) { self.provenance = provenance }
    public var body: some View {
        Text(provenance.label)
            .font(.system(size: 10, weight: .heavy, design: .rounded))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(provenance.color.opacity(0.2), in: Capsule())
            .foregroundStyle(provenance.color)
            .accessibilityLabel("Data source: \(provenance.label.lowercased())")
    }
}

/// A line chart that breaks at missing samples instead of bridging them.
public struct SignalChart: View {
    private struct Point: Identifiable { let id: Int; let t: Double; let v: Double; let series: String; let segment: String }
    private let points: [Point]
    private let colors: KeyValuePairs<String, Color>
    private let legend: Bool
    private let span: ClosedRange<Double>

    public init(time: [Double], series: [(String, [Double])], colors: KeyValuePairs<String, Color> = ["signal": .pink], maxPoints: Int = 500, legend: Bool = true) {
        var out: [Point] = []
        var id = 0
        for (name, values) in series {
            let n = min(time.count, values.count)
            let step = max(1, n / maxPoints)
            var segment = 0
            var gap = false
            for i in stride(from: 0, to: n, by: step) {
                guard values[i].isFinite else { gap = true; continue }
                if gap { segment += 1; gap = false }
                out.append(Point(id: id, t: time[i], v: values[i], series: name, segment: "\(name)\(segment)"))
                id += 1
            }
        }
        points = out
        self.colors = colors
        self.legend = legend
        // The axis must start at the first sample, not at zero.
        let from = out.map(\.t).min() ?? 0, to = out.map(\.t).max() ?? 1
        span = from...max(to, from + 0.001)
    }

    public var body: some View {
        if points.isEmpty {
            Text("No samples").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Chart(points) { p in
                LineMark(x: .value("s", p.t), y: .value("value", p.v), series: .value("segment", p.segment))
                    .foregroundStyle(by: .value("series", p.series))
                    .lineStyle(StrokeStyle(lineWidth: 1.2))
            }
            .chartForegroundStyleScale(colors)
            .chartLegend(legend && colors.count > 1 ? .visible : .hidden)
            .chartXScale(domain: span)
            .chartYScale(domain: .automatic(includesZero: false))
        }
    }
}

public struct TrendChart: View {
    let points: [DailyPoint]
    let color: Color
    let bars: Bool
    public init(_ points: [DailyPoint], color: Color, bars: Bool = false) { self.points = points; self.color = color; self.bars = bars }
    public var body: some View {
        if points.isEmpty {
            Text("No data in this period").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Chart(points) { p in
                if bars {
                    BarMark(x: .value("Day", p.date, unit: .day), y: .value("Value", p.value)).foregroundStyle(color.gradient)
                } else {
                    LineMark(x: .value("Day", p.date, unit: .day), y: .value("Value", p.value), series: .value("src", p.provenance.rawValue))
                        .foregroundStyle(color)
                    PointMark(x: .value("Day", p.date, unit: .day), y: .value("Value", p.value))
                        .foregroundStyle(color).symbolSize(12)
                }
            }
            .chartYScale(domain: .automatic(includesZero: bars))
        }
    }
}
