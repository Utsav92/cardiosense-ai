import SwiftUI
import Charts
import CardioKit

struct LabView: View {
    @Environment(AppModel.self) private var model
    @State private var addingReference = false

    var body: some View {
        ScrollViewReader { proxy in
            Page {
                scenarioCard
                waveformCards.id("waveform")
                ResultCard(result: model.latestResult(.waveform), kind: .waveform)
                ResultCard(result: model.latestResult(.healthKit), kind: .healthKit)
                embeddingCard.id("embedding")
                evaluationCards.id("evaluation")
                referenceCard
                modelCard.id("models")
            }
            .task {
                // `-section evaluation` scrolls there for screenshots.
                if let s = UserDefaults.standard.string(forKey: "section") {
                    try? await Task.sleep(for: .seconds(1))
                    proxy.scrollTo(s, anchor: .top)
                }
            }
        }
        .sheet(isPresented: $addingReference) { ReferenceForm() }
    }

    private var scenarioCard: some View {
        Card("Simulation scenario", provenance: .synthetic) {
            Picker("Scenario", selection: Binding(get: { model.config.scenario },
                                                  set: { s in Task { await model.update { $0.scenario = s } } })) {
                ForEach(Scenario.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu).accessibilityIdentifier("scenarioPicker")
            Stepper("Seed \(model.config.seed)", value: Binding(get: { Int(model.config.seed) },
                                                                set: { v in Task { await model.update { $0.seed = UInt64(max(0, v)) } } }))
            VStack(alignment: .leading) {
                Text("Replay speed \(model.config.speed, specifier: "%.0f")×").font(.subheadline)
                Slider(value: Binding(get: { model.config.speed }, set: { v in Task { await model.update { $0.speed = v } } }), in: 1...20, step: 1)
            }
            Button("Run analysis now") { model.quickAnalysis() }.buttonStyle(.borderedProminent)
                .disabled(!model.config.simulatorMode).accessibilityIdentifier("runAnalysis")
            Text("Selections are sent to the paired Watch. Scenario names describe an arbitrary synthetic latent, not a medical state.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var waveformCards: some View {
        if let a = model.analysis, a.hasPPG {
            let n = min(a.time.count, 500)
            Card("Raw PPG · first 10 s", provenance: model.analysisProvenance) {
                SignalChart(time: Array(a.time.prefix(n)), series: [("signal", Array(a.raw.prefix(n)))], colors: ["signal": .gray]).frame(height: 100)
            }
            Card("Band-passed 0.5–8 Hz", provenance: model.analysisProvenance) {
                SignalChart(time: Array(a.time.prefix(n)), series: [("signal", Array(a.filtered.prefix(n)))]).frame(height: 100)
            }
            Card("Signal-quality index per 15 s window", provenance: model.analysisProvenance) {
                Chart(a.windows, id: \.startTime) { w in
                    BarMark(x: .value("start", "\(Int(w.startTime))s"), y: .value("SQI", w.quality.index))
                        .foregroundStyle(w.quality.isUsable ? .green : .red)
                    RuleMark(y: .value("threshold", DSP.usableSQI)).foregroundStyle(.secondary)
                }
                .chartYScale(domain: 0...1).frame(height: 100)
                Text("Green windows are used; red are excluded (\(a.usable.count)/\(a.windows.count) usable).").font(.caption)
            }
            Card("Pulse features (research variables)", provenance: model.analysisProvenance) {
                if let f = a.features {
                    feature("Heart rate", f.heartRate, "bpm"); feature("SDNN (15 s)", f.sdnnMs, "ms"); feature("RMSSD (15 s)", f.rmssdMs, "ms")
                    feature("Amplitude", f.amplitude, "a.u."); feature("Systolic upstroke", f.upstrokeMs, "ms")
                    feature("Width at 50%", f.widthHalfMs, "ms"); feature("Diastolic/systolic area", f.areaRatio, "")
                    if let s = a.spectral { feature("Dominant frequency", s.dominantHz, "Hz"); feature("Spectral entropy", s.entropy, "") }
                } else {
                    Text("No usable window, so no features.").font(.caption)
                }
            }
        } else {
            Card("Waveforms") { Text("No PPG waveform available for the current source.").font(.caption) }
        }
    }

    private func feature(_ name: String, _ value: Double, _ unit: String) -> some View {
        LabeledContent(name, value: "\(value.formatted(.number.precision(.fractionLength(2)))) \(unit)").font(.subheadline)
    }

    private var embeddingCard: some View {
        let r = model.latestResult(.waveform)
        return Card("Feature embedding · confidence", provenance: r?.provenance) {
            if let r, !r.embedding.isEmpty, r.projection.count == 2 {
                Chart(Array(r.embedding.prefix(48).enumerated()), id: \.offset) { i, v in
                    BarMark(x: .value("dim", i), y: .value("value", v)).foregroundStyle(.purple)
                }
                .frame(height: 80)
                LabeledContent("PCA coordinates", value: String(format: "%.2f, %.2f", r.projection[0], r.projection[1]))
                LabeledContent("Uncertainty (entropy)", value: r.uncertainty.map { String(format: "%.2f", $0) } ?? "—")
                LabeledContent("OOD distance", value: String(format: "%.2f (limit %.2f)", r.oodDistance ?? 0, model.inference.card?.waveform.oodThreshold ?? 0))
                LabeledContent("Inference latency", value: String(format: "%.1f ms for %d windows", r.latencyMs, r.windowsUsed))
                Text("First 48 of \(r.embedding.count) dimensions.").font(.caption2).foregroundStyle(.secondary)
            } else {
                Text("No embedding: the model abstained or has not run.").font(.caption)
            }
        }
    }

    @ViewBuilder private var evaluationCards: some View {
        if let card = model.inference.card {
            ForEach(card.evaluations) { EvaluationCard(evaluation: $0) }
            Card("Training loss") {
                ForEach(card.curves) { curve in
                    Text(curve.title).font(.caption.bold())
                    Chart {
                        ForEach(Array(curve.train.enumerated()), id: \.offset) { i, v in
                            LineMark(x: .value("epoch", i), y: .value("loss", v), series: .value("s", "train")).foregroundStyle(by: .value("s", "train"))
                        }
                        ForEach(Array(curve.validation.enumerated()), id: \.offset) { i, v in
                            LineMark(x: .value("epoch", i), y: .value("loss", v), series: .value("s", "validation")).foregroundStyle(by: .value("s", "validation"))
                        }
                    }
                    .frame(height: 90)
                }
            }
        }
        Card("Published reference (not our result)") {
            Text("Google Research, \"Opportunistically Detecting Signs of Hypertension on a Consumer Smartwatch\" reports, against 24-h ambulatory BP with 7 days of wear in 196 participants: sensitivity 65.8% (95% CI 54.0–76.3), specificity 90.0% (83.2–94.7).")
                .font(.caption)
            Text("Quoted from search excerpts of the publication, not checked against the full text. This app does not reproduce that study.")
                .font(.caption2).foregroundStyle(.orange)
        }
    }

    private var referenceCard: some View {
        Card("Reference blood pressure records") {
            if model.references.isEmpty { Text("None entered.").font(.caption).foregroundStyle(.secondary) }
            ForEach(model.references.suffix(8)) { r in
                HStack {
                    Text("\(r.systolic)/\(r.diastolic)").font(.body.monospacedDigit().bold())
                    VStack(alignment: .leading) {
                        Text(r.method.rawValue).font(.caption)
                        Text(r.date.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    ProvenanceBadge(r.provenance)
                }
            }
            Button("Add cuff or ABPM reading") { addingReference = true }.buttonStyle(.bordered)
            Text("Use a validated upper-arm cuff, seated and rested. Discuss readings with a clinician.").font(.caption2).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var modelCard: some View {
        if let card = model.inference.card {
            ForEach([("Model A · Waveform", card.waveform), ("Model B · HealthKit", card.healthKit)], id: \.0) { name, m in
                Card(name) {
                    LabeledContent("Version", value: m.version)
                    LabeledContent("Parameters", value: m.parameters.formatted())
                    LabeledContent("Core ML size", value: String(format: "%.1f MB", m.sizeMB))
                    LabeledContent("PyTorch parity", value: String(format: "max error %.1e", m.parityMaxError))
                    Text(m.trainingData).font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            Card("Model") { Text(model.inference.lastError ?? "No model card").font(.caption).foregroundStyle(.red) }
        }
    }
}

struct EvaluationCard: View {
    let evaluation: ModelCard.Evaluation
    @State private var expanded = false

    var body: some View {
        Card(evaluation.title) {
            Text(evaluation.kind == "synthetic" ? "SYNTHETIC EVALUATION" : "RETROSPECTIVE · REAL DATA · NOT PROSPECTIVE")
                .font(.caption2.bold()).foregroundStyle(evaluation.kind == "synthetic" ? .orange : .blue)
            Text("\(evaluation.dataset) · \(evaluation.participants) participants").font(.caption)
            ForEach(expanded ? evaluation.metrics : evaluation.metrics.filter { ["AUROC", "Sensitivity", "Specificity"].contains($0.name) }) { m in
                HStack {
                    Text(m.name).font(.subheadline)
                    Spacer()
                    Text(m.value, format: .number.precision(.fractionLength(3))).font(.subheadline.monospacedDigit().bold())
                    if let lo = m.low, let hi = m.high {
                        Text(String(format: "[%.2f–%.2f]", lo, hi)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            if expanded {
                if evaluation.confusion.count == 4 {
                    Grid(horizontalSpacing: 14, verticalSpacing: 4) {
                        GridRow { Text(""); Text("pred −"); Text("pred +") }
                        GridRow { Text("true −"); Text("\(evaluation.confusion[0])"); Text("\(evaluation.confusion[1])") }
                        GridRow { Text("true +"); Text("\(evaluation.confusion[2])"); Text("\(evaluation.confusion[3])") }
                    }
                    .font(.caption.monospacedDigit())
                }
                Text("Calibration (diagonal = perfect)").font(.caption.bold())
                Chart {
                    LineMark(x: .value("p", 0.0), y: .value("o", 0.0), series: .value("s", "ideal")).foregroundStyle(.gray)
                    LineMark(x: .value("p", 1.0), y: .value("o", 1.0), series: .value("s", "ideal")).foregroundStyle(.gray)
                    ForEach(evaluation.calibration) { b in
                        LineMark(x: .value("p", b.predicted), y: .value("o", b.observed), series: .value("s", "model"))
                        PointMark(x: .value("p", b.predicted), y: .value("o", b.observed))
                    }
                }
                .chartXScale(domain: 0...1).chartYScale(domain: 0...1).frame(height: 140)
            }
            Button(expanded ? "Less" : "All metrics, confusion matrix, calibration") { expanded.toggle() }.font(.caption)
            Text(evaluation.note).font(.caption2).foregroundStyle(.secondary)
        }
        .onAppear { if UserDefaults.standard.bool(forKey: "expandMetrics") { expanded = true } }
    }
}

struct ReferenceForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var systolic = 120
    @State private var diastolic = 80
    @State private var method = ReferenceBP.Method.upperArmCuff
    @State private var date = Date()

    var body: some View {
        NavigationStack {
            Form {
                Stepper("Systolic \(systolic) mmHg", value: $systolic, in: 60...260)
                Stepper("Diastolic \(diastolic) mmHg", value: $diastolic, in: 30...160)
                Picker("Method", selection: $method) { ForEach(ReferenceBP.Method.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                DatePicker("Measured", selection: $date, in: ...Date())
                if let e = model.errorMessage { Text(e).foregroundStyle(.red) }
            }
            .navigationTitle("Reference reading")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let provenance: DataProvenance = method == .synthetic ? .synthetic : .real
                        if model.addReference(ReferenceBP(date: date, systolic: systolic, diastolic: diastolic, method: method, provenance: provenance)) { dismiss() }
                    }
                }
            }
        }
    }
}
