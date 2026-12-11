import SwiftUI
import UserNotifications
import CardioKit

@main
struct CardioSenseWatchApp: App {
    @State private var model = AppModel(device: "Watch")
    @State private var ui = WatchUI()
    var body: some Scene {
        WindowGroup { WatchRoot().environment(model).environment(ui) }
    }
}

enum WatchPage: Int, CaseIterable { case overview, live, screening, session, trends, notifications, settings }

/// Navigation state shared by the pages, so the demo tour can drive the same controls a person uses.
@MainActor @Observable final class WatchUI {
    var page = WatchPage(rawValue: UserDefaults.standard.integer(forKey: "page")) ?? .overview
    var trendIndex = 0
    var trendDays = 7
    var preview: ResearchNotice?
    private(set) var scrollRequest = ScrollRequest()
    func scrollToEnd(_ page: WatchPage) { scrollRequest = ScrollRequest(page: page, count: scrollRequest.count + 1) }
    /// Demo tour only: segment number, painted as five binary squares in a corner the rounded display hides.
    var segment = 0
}

struct ScrollRequest: Equatable {
    var page: WatchPage?
    var count = 0
}

struct ResearchNotice: Equatable {
    var title: String
    var body: String
    static let reminder = ResearchNotice(title: "Research reminder (simulated)", body: "Time for a 60-second resting session.")
    static let coverage = ResearchNotice(title: "Data coverage (simulated)", body: "Not enough samples for analysis. This is not a health alert.")
}

struct WatchRoot: View {
    @Environment(AppModel.self) private var model
    @Environment(WatchUI.self) private var ui

    var body: some View {
        @Bindable var ui = ui
        Group {
            if model.consented {
                // Vertical paging is driven by the Digital Crown.
                NavigationStack {
                TabView(selection: $ui.page) {
                    OverviewPage().tag(WatchPage.overview)
                    LivePage().tag(WatchPage.live)
                    ScreeningPage().tag(WatchPage.screening)
                    SessionPage().tag(WatchPage.session)
                    TrendsPage().tag(WatchPage.trends)
                    NotificationsPage().tag(WatchPage.notifications)
                    SettingsPage().tag(WatchPage.settings)
                }
                .tabViewStyle(.verticalPage)
                }
            } else {
                NavigationStack { WatchConsent() }
            }
        }
        .overlay { if ui.segment > 0 { DemoMarkers(segment: ui.segment) } }
        .task {
            await model.start()
            if UserDefaults.standard.bool(forKey: "demoTour") { await DemoTour(model: model, ui: ui).run() }
        }
    }
}

/// Demo tour only. The binary squares sit in a corner the rounded display hides; the heart keeps the
/// simulator recorder producing frames during still segments.
struct DemoMarkers: View {
    let segment: Int
    var body: some View {
        // A full-screen layer, so positions are measured from the physical corner on every page.
        ZStack(alignment: .topLeading) {
            Color.clear
            HStack(spacing: 0) {
                ForEach(0..<5, id: \.self) { bit in
                    Rectangle().fill((segment >> bit) & 1 == 1 ? Color.white : .black).frame(width: 4, height: 4)
                }
            }
            TimelineView(.periodic(from: .now, by: 0.1)) { context in
                let beat = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
                Image(systemName: "heart.fill").font(.system(size: 13)).foregroundStyle(.pink).opacity(1 - 0.6 * beat)
            }
            .padding(.leading, 52).padding(.top, 22)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct WatchConsent: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text("CardioSense AI").font(.headline)
                Text(CardioSense.disclaimer).font(.footnote)
                Text("Data stays on your Watch and iPhone.").font(.footnote).foregroundStyle(.secondary)
                Button("I consent") { model.consented = true; Task { await model.start() } }
                    .tint(.pink).accessibilityIdentifier("consent")
            }
        }
    }
}

struct WatchPageFrame<Content: View>: View {
    @Environment(WatchUI.self) private var ui
    let page: WatchPage
    let title: String
    var provenance: DataProvenance?
    @ViewBuilder var content: Content
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if let provenance { ProvenanceBadge(provenance).id("top") }
                    content
                    Text("Research use only").font(.system(size: 10)).foregroundStyle(.orange).frame(maxWidth: .infinity).id("end")
                }
            }
            .onChange(of: ui.scrollRequest) { _, request in
                if request.page == page { withAnimation(.easeInOut(duration: 1.2)) { proxy.scrollTo("end", anchor: .bottom) } }
            }
        }
        .navigationTitle(title)
    }
}

struct Row: View {
    let name: String
    let value: String
    var body: some View {
        HStack {
            Text(name).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            Spacer()
            Text(value).bold().monospacedDigit()
        }
        .font(.footnote)
    }
}

private func format(_ v: Double?, _ unit: String) -> String { v.map { "\(Int($0.rounded())) \(unit)" } ?? "—" }

struct OverviewPage: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let o = model.observations
        let r = model.latestResult(.waveform)
        WatchPageFrame(page: .overview, title: "Overview", provenance: model.mode) {
            Row(name: "Heart rate", value: format(Trends.latest(o, .heartRate)?.value, "bpm"))
            Row(name: "Resting HR", value: format(Trends.latest(o, .restingHeartRate)?.value, "bpm"))
            Row(name: "HRV", value: format(Trends.latest(o, .hrvSDNN)?.value, "ms"))
            Row(name: "Sensors", value: "\(model.availability.values.filter { $0 == .available }.count) available")
            Row(name: "Coverage 7d", value: "\(Int(Trends.coverage(o, days: 7) * 100))%")
            Row(name: "Exp. score", value: r?.score.map { String(format: "%.2f", $0) } ?? "No result")
        }
    }
}

struct LivePage: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let f = Array(model.live.suffix(300))
        let t = f.map(\.time)
        WatchPageFrame(page: .live, title: "Live Sensors", provenance: model.mode) {
            if f.contains(where: { $0.ppg != nil }) {
                Text("PPG (\(model.mode.label.lowercased()))").font(.caption2)
                SignalChart(time: t, series: [("signal", f.map { $0.ppg ?? .nan })], maxPoints: 150).frame(height: 36).chartXAxis(.hidden).chartYAxis(.hidden)
            } else {
                Text("No PPG: watchOS gives apps no raw optical signal.").font(.caption2).foregroundStyle(.secondary)
            }
            Text("Accelerometer x y z").font(.caption2)
            SignalChart(time: t, series: [("x", f.map { $0.accel?.x ?? .nan }), ("y", f.map { $0.accel?.y ?? .nan }), ("z", f.map { $0.accel?.z ?? .nan })],
                        colors: ["x": .red, "y": .green, "z": .blue], maxPoints: 100, legend: false).frame(height: 32).chartXAxis(.hidden).chartYAxis(.hidden)
            Text("Gyroscope").font(.caption2)
            SignalChart(time: t, series: [("x", f.map { $0.gyro?.x ?? .nan }), ("y", f.map { $0.gyro?.y ?? .nan }), ("z", f.map { $0.gyro?.z ?? .nan })],
                        colors: ["x": .red, "y": .green, "z": .blue], maxPoints: 100, legend: false).frame(height: 30).chartXAxis(.hidden).chartYAxis(.hidden)
            Row(name: "Heart rate", value: format(f.last { $0.heartRate != nil }?.heartRate, "bpm"))
            Button(model.isStreaming ? "Stop" : "Start preview") {
                if model.isStreaming { model.stopStreaming() } else { model.startStreaming(duration: 120, record: false) }
            }
        }
    }
}

struct ScreeningPage: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        WatchPageFrame(page: .screening, title: "AI Screening", provenance: model.latestResult(.waveform)?.provenance ?? model.mode) {
            if let r = model.latestResult(.waveform) {
                if let s = r.score {
                    Text(s, format: .number.precision(.fractionLength(2))).font(.system(size: 34, weight: .bold, design: .rounded))
                    Text("\(r.band) experimental score").font(.footnote)
                    Row(name: "Uncertainty", value: String(format: "%.2f", r.uncertainty ?? 0))
                } else {
                    Label("No result", systemImage: "hand.raised").font(.title3)
                    Text(r.abstention?.message ?? "").font(.footnote).foregroundStyle(.secondary)
                }
                Row(name: "Data", value: "\(r.windowsUsed)/\(r.windowsTotal) windows")
                Row(name: "Model", value: r.modelVersion)
                Text(r.caveat).font(.caption2).foregroundStyle(.orange)
            } else {
                Text("No analysis yet. Run a measurement session.").font(.footnote)
            }
        }
    }
}

struct SessionPage: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        WatchPageFrame(page: .session, title: "Measure", provenance: model.mode) {
            switch model.sessionState {
            case .running(let p):
                ProgressView(value: p) { Text("\(Int(p * 100))%") }.tint(.pink)
                let moving = model.liveMotionRMS > DSP.motionThresholdG
                Label(moving ? "Hold still" : "Signal steady", systemImage: moving ? "figure.walk.motion" : "checkmark.circle.fill")
                    .foregroundStyle(moving ? .orange : .green).font(.footnote)
                Button("Cancel", role: .cancel) { model.stopStreaming() }
            case .finished(let s):
                Label("Complete", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                Row(name: "Usable", value: "\(s.usableWindows)/\(s.totalWindows)")
                Row(name: "Quality", value: String(format: "%.2f", s.meanSQI))
                Row(name: "Motion", value: "\(Int(s.motionFraction * 100))%")
                Row(name: "Pulse rate", value: format(s.heartRate, "bpm"))
                Button("New session") { model.startStreaming(record: true) }
            case .failed(let m):
                Text(m).font(.footnote).foregroundStyle(.red)
                Button("Retry") { model.startStreaming(record: true) }
            case .idle:
                Text("Sit, rest your arm, and keep still for 60 seconds. Keep this screen open.").font(.footnote)
                Button("Start session") { model.startStreaming(record: true) }.tint(.pink).accessibilityIdentifier("startSession")
            }
        }
        .onAppear { if UserDefaults.standard.bool(forKey: "autoSession"), model.sessionState == .idle { model.startStreaming(record: true) } }
    }
}

struct TrendsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(WatchUI.self) private var ui
    private let metrics: [(MetricKind, Color)] = [(.heartRate, .red), (.hrvSDNN, .purple), (.steps, .green), (.sleepHours, .indigo)]

    var body: some View {
        let (kind, color) = metrics[ui.trendIndex % metrics.count]
        let days = ui.trendDays
        WatchPageFrame(page: .trends, title: "Trends", provenance: model.mode) {
            Button("\(kind.title) ›") { ui.trendIndex = (ui.trendIndex + 1) % metrics.count }.controlSize(.mini)
            TrendChart(Trends.daily(model.observations, kind: kind, days: days), color: color, bars: kind == .steps || kind == .sleepHours)
                .frame(height: 64)
                .chartXAxis(.hidden)
            Button("\(days) days") { ui.trendDays = days == 7 ? 30 : 7 }.controlSize(.mini)
        }
    }
}

struct NotificationsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(WatchUI.self) private var ui
    @State private var status = ""

    var body: some View {
        WatchPageFrame(page: .notifications, title: "Notifications") {
            Text("Simulated research reminders only. Model output never triggers a health warning.").font(.caption2)
            if let notice = ui.preview {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Preview", systemImage: "bell.badge.fill").font(.caption2).foregroundStyle(.pink)
                    Text(notice.title).font(.footnote.bold())
                    Text(notice.body).font(.caption2)
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(.gray.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
            }
            Button("Session reminder") { send(.reminder) }
            Button("Low data coverage") { send(.coverage) }
            if !status.isEmpty { Text(status).font(.caption2).foregroundStyle(.secondary) }
        }
    }

    private func send(_ notice: ResearchNotice) {
        ui.preview = notice
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { status = "Not allowed in system settings."; return }
            let content = UNMutableNotificationContent()
            content.title = notice.title
            content.body = notice.body
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content,
                                                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)))
            status = "Scheduled in 5 s. Lower your wrist to see it."
        }
    }
}

struct SettingsPage: View {
    @Environment(AppModel.self) private var model
    @State private var speed = 4.0
    @State private var confirm = false
    @FocusState private var focused: Bool

    var body: some View {
        WatchPageFrame(page: .settings, title: "Settings") {
            Toggle("Simulator mode", isOn: Binding(get: { model.config.simulatorMode }, set: { v in Task { await model.update { $0.simulatorMode = v } } }))
            Picker("Scenario", selection: Binding(get: { model.config.scenario }, set: { s in Task { await model.update { $0.scenario = s } } })) {
                ForEach(Scenario.allCases) { Text($0.title).tag($0) }
            }
            .frame(height: 48)
            // Turn the crown while this row is focused to change replay speed.
            Row(name: "Speed (crown)", value: "\(Int(speed))×")
                .focusable()
                .focused($focused)
                .digitalCrownRotation($speed, from: 1, through: 20, by: 1, sensitivity: .low, isHapticFeedbackEnabled: true)
                .padding(4)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(focused ? Color.green : .gray.opacity(0.4)))
                .onChange(of: speed) { _, v in if v.rounded() != model.config.speed { Task { await model.update { $0.speed = v.rounded() } } } }
            Button("HealthKit access") { Task { await model.requestHealthAccess() } }
            Toggle("Research consent", isOn: Binding(get: { model.consented }, set: { model.consented = $0 }))
            Row(name: "iPhone", value: model.connection)
            Text("Privacy: stored on device, never uploaded.").font(.caption2)
            Button("Delete data", role: .destructive) { confirm = true }
            if let e = model.errorMessage { Text(e).font(.caption2).foregroundStyle(.red) }
        }
        .onAppear { speed = model.config.speed; model.refreshSyncStatus() }
        .confirmationDialog("Delete all data?", isPresented: $confirm) {
            Button("Delete", role: .destructive) { model.deleteAllData() }
        }
    }
}
