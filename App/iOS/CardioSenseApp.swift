import SwiftUI
import CardioKit

@main
struct CardioSenseApp: App {
    @State private var model = AppModel(device: "iPhone")
    var body: some Scene {
        WindowGroup { RootView().environment(model).tint(.pink) }
    }
}

enum AppTab: String, CaseIterable, Identifiable {
    case overview, live, trends, lab, reports, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return "Overview"
        case .live: return "Live Sensors"
        case .trends: return "Cardiovascular Trends"
        case .lab: return "AI Research Lab"
        case .reports: return "Reports"
        case .settings: return "Settings"
        }
    }
    var short: String {
        switch self {
        case .overview: return "Overview"
        case .live: return "Live"
        case .trends: return "Trends"
        case .lab: return "AI Lab"
        case .reports: return "Reports"
        case .settings: return "Settings"
        }
    }
    var icon: String {
        switch self {
        case .overview: return "heart.text.square"
        case .live: return "waveform.path.ecg"
        case .trends: return "chart.xyaxis.line"
        case .lab: return "brain"
        case .reports: return "doc.text"
        case .settings: return "gearshape"
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var tab = AppTab(rawValue: UserDefaults.standard.string(forKey: "tab") ?? "") ?? .overview

    var body: some View {
        Group {
            if model.consented { main } else { ConsentView() }
        }
        .task {
            await model.start()
            // `-autoSync YES` presses "Sync now" for scripted checks of the paired simulators.
            if UserDefaults.standard.bool(forKey: "autoSync") {
                try? await Task.sleep(for: .seconds(5))
                model.syncNow()
            }
        }
    }

    // A custom bar keeps all six research areas one tap away (the system bar would hide one under "More").
    private var main: some View {
        VStack(spacing: 0) {
            NavigationStack {
                screen
                    .navigationTitle(tab.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { ProvenanceBadge(model.mode) } }
            }
            .id(tab)
            DisclaimerBar()
            HStack(spacing: 0) {
                ForEach(AppTab.allCases) { t in
                    Button { tab = t } label: {
                        VStack(spacing: 3) {
                            Image(systemName: t.icon).font(.system(size: 19))
                            Text(t.short).font(.system(size: 10, weight: .medium))
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(tab == t ? Color.pink : Color.secondary)
                    }
                    .accessibilityIdentifier("tab-\(t.rawValue)")
                    .accessibilityLabel(t.title)
                    .accessibilityAddTraits(tab == t ? .isSelected : [])
                }
            }
            .padding(.top, 4)
            .background(.bar)
        }
    }

    @ViewBuilder private var screen: some View {
        switch tab {
        case .overview: OverviewView()
        case .live: LiveView()
        case .trends: TrendsView()
        case .lab: LabView()
        case .reports: ReportsView()
        case .settings: SettingsView()
        }
    }
}

struct DisclaimerBar: View {
    var body: some View {
        Text(CardioSense.disclaimer)
            .font(.system(size: 9.5))
            .multilineTextAlignment(.center)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .background(Color.orange.opacity(0.10))
            .accessibilityIdentifier("disclaimer")
    }
}

struct ConsentView: View {
    @Environment(AppModel.self) private var model
    @State private var agreed = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "heart.text.square.fill").font(.system(size: 54)).foregroundStyle(.pink)
                Text("CardioSense AI").font(.largeTitle.bold())
                Text("A research demonstrator for studying signs of hypertension in multimodal cardiovascular signals. It does not measure blood pressure.")
                Label("Data stays on your iPhone and paired Watch. Nothing is uploaded.", systemImage: "lock.shield")
                Label("The bundled models were trained on synthetic signals and are not clinically validated.", systemImage: "exclamationmark.triangle")
                Label("Health access is read-only and requested only if you turn off simulator mode.", systemImage: "heart")
                Label("You can delete everything at any time in Settings.", systemImage: "trash")
                Label("For any health concern, measure with a validated upper-arm cuff and see a clinician.", systemImage: "stethoscope")
                Toggle("I understand and consent to local research data processing", isOn: $agreed)
                    .accessibilityIdentifier("consentToggle")
                Button {
                    model.consented = true
                    Task { await model.start() }
                } label: { Text("Continue").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(!agreed)
                    .accessibilityIdentifier("consentContinue")
            }
            .padding(24)
        }
    }
}

struct Card<Content: View>: View {
    var title: String?
    var provenance: DataProvenance?
    @ViewBuilder var content: Content
    init(_ title: String? = nil, provenance: DataProvenance? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.provenance = provenance; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if title != nil || provenance != nil {
                HStack {
                    Text(title ?? "").font(.headline)
                    Spacer()
                    if let provenance { ProvenanceBadge(provenance) }
                }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct Page<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView { VStack(spacing: 12) { content }.padding(14) }
            .background(Color(.systemGroupedBackground))
    }
}

struct ResultCard: View {
    let result: InferenceResult?
    let kind: ModelKind
    var body: some View {
        Card(kind.title, provenance: result?.provenance) {
            if let r = result {
                if let score = r.score {
                    HStack(alignment: .firstTextBaseline) {
                        Text(score, format: .number.precision(.fractionLength(2))).font(.system(size: 40, weight: .bold, design: .rounded))
                        Text("\(r.band) experimental score").font(.subheadline).foregroundStyle(.secondary)
                    }
                    ProgressView(value: score).tint(score < 0.4 ? .green : score < 0.7 ? .orange : .red)
                    if let lo = r.lower, let hi = r.upper {
                        Text("Window-spread interval \(lo, specifier: "%.2f")–\(hi, specifier: "%.2f")").font(.caption)
                    }
                } else {
                    Label("No result", systemImage: "hand.raised").font(.title3.bold())
                    Text(r.abstention?.message ?? "").font(.subheadline).foregroundStyle(.secondary)
                }
                Text("\(kind == .waveform ? "Windows" : "Days") \(r.windowsUsed)/\(r.windowsTotal) · \(r.modelVersion)")
                    .font(.caption2).foregroundStyle(.secondary)
                Text(r.caveat).font(.caption.bold()).foregroundStyle(.orange)
            } else {
                Text("No analysis yet. Run a session from Live Sensors.").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("result-\(kind.rawValue)")
    }
}
