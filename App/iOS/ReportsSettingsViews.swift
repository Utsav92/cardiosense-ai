import SwiftUI
import CardioKit

struct ReportsView: View {
    @Environment(AppModel.self) private var model
    @State private var days = 30
    @State private var files: [URL] = []
    @State private var message = ""

    var body: some View {
        let report = model.report(days: days)
        Page {
            Picker("Period", selection: $days) {
                Text("7 days").tag(7)
                Text("30 days").tag(30)
            }
            .pickerStyle(.segmented)
            .onChange(of: days) { files = []; message = "" }
            Card("Contents", provenance: model.mode) {
                LabeledContent("Health observations", value: "\(report.observations.count)")
                LabeledContent("Collection sessions", value: "\(report.sessions.count)")
                LabeledContent("Experimental results", value: "\(report.results.count)")
                LabeledContent("Reference readings", value: "\(report.references.count)")
                Button("Generate CSV, JSON and PDF") { generate(report) }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("generateReport")
                if !message.isEmpty { Text(message).font(.caption).accessibilityIdentifier("reportStatus") }
                ForEach(files, id: \.self) { url in
                    ShareLink(item: url) { Label(url.lastPathComponent, systemImage: "square.and.arrow.up") }
                }
                Text("Files are created on this device. Sharing happens only if you choose it.").font(.caption2).foregroundStyle(.secondary)
            }
            Card("Preview") {
                ForEach(Array(report.lines().prefix(70).enumerated()), id: \.offset) { _, line in
                    Text(line.0).font(line.1 ? .caption.bold() : .caption2).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .onAppear { if UserDefaults.standard.bool(forKey: "autoReport") { generate(model.report(days: days)) } }
    }

    private func generate(_ report: ResearchReport) {
        do {
            let dir = URL.documentsDirectory.appending(path: "Reports", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let outputs: [(String, Data)] = [("csv", report.csv()), ("json", try report.json()), ("pdf", report.pdf())]
            files = try outputs.map { ext, data in
                let url = dir.appending(path: "cardiosense-\(report.periodDays)d.\(ext)")
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                return url
            }
            message = "Generated \(files.count) files."
        } catch { message = "Export failed: \(error.localizedDescription)" }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmDelete = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Data source") {
                Toggle("Simulator mode (synthetic data)", isOn: Binding(get: { model.config.simulatorMode },
                                                                        set: { v in Task { await model.update { $0.simulatorMode = v } } }))
                    .accessibilityIdentifier("simulatorToggle")
                Button("Request HealthKit read access") { Task { await model.requestHealthAccess() } }
                if let e = model.errorMessage { Text(e).foregroundStyle(.red) }
            }
            Section("Data permissions") {
                ForEach(MetricKind.allCases, id: \.self) { k in
                    LabeledContent(k.title, value: model.availability[k]?.label ?? "—")
                }
            }
            Section("Privacy") {
                Toggle("Research consent", isOn: $model.consented)
                LabeledContent("Storage", value: "On device only")
                LabeledContent("Network uploads", value: "None")
                Text("Health data is excluded from backups. Revoke HealthKit access in the Settings app under Health.").font(.caption)
            }
            Section("Research notifications") {
                Toggle("Allow simulated notifications on Watch", isOn: $model.notificationsEnabled)
                Text("No hypertension warnings are ever generated from model output.").font(.caption)
            }
            Section {
                Button("Delete all app data", role: .destructive) { confirmDelete = true }
                    .accessibilityIdentifier("deleteAll")
            } footer: { Text("Removes records on this iPhone and asks the paired Watch to do the same. Does not touch Apple Health.") }
        }
        .confirmationDialog("Delete all CardioSense data?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete everything", role: .destructive) { model.deleteAllData() }
        }
    }
}
