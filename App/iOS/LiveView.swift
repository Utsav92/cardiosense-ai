import SwiftUI
import UniformTypeIdentifiers
import CardioKit

struct LiveView: View {
    @Environment(AppModel.self) private var model
    @StateObject private var ble = BLESensor()
    @State private var importing = false

    var body: some View {
        let frames = model.live
        let time = frames.map(\.time)
        Page {
            Card("Collection", provenance: model.mode) {
                Text(model.provider.name).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(model.isStreaming ? "Stop" : "Start 60 s session") {
                        if model.isStreaming { model.stopStreaming() } else { model.startStreaming(record: true) }
                    }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("sessionButton")
                    Spacer()
                    Button("Import CSV/JSON") { importing = true }.buttonStyle(.bordered)
                }
                switch model.sessionState {
                case .running(let p):
                    ProgressView(value: p)
                    Label(model.liveMotionRMS > DSP.motionThresholdG ? "Movement detected — hold still" : "Steady",
                          systemImage: model.liveMotionRMS > DSP.motionThresholdG ? "figure.walk.motion" : "checkmark.circle")
                        .font(.caption)
                case .finished(let s):
                    Text("Done: \(s.usableWindows)/\(s.totalWindows) usable windows, mean SQI \(s.meanSQI, specifier: "%.2f")")
                        .font(.caption).accessibilityIdentifier("sessionDone")
                case .failed(let m): Text(m).font(.caption).foregroundStyle(.red)
                case .idle: EmptyView()
                }
                if let e = model.errorMessage { Text(e).font(.caption).foregroundStyle(.red) }
            }
            Card("PPG waveform", provenance: model.mode == .real ? nil : model.mode) {
                if frames.contains(where: { $0.ppg != nil }) {
                    SignalChart(time: time, series: [("signal", frames.map { $0.ppg ?? .nan })]).frame(height: 130)
                } else {
                    Text("No PPG source. Apple Watch does not expose raw optical signals; use an external sensor, an imported dataset or simulator mode.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Card("Accelerometer (g)", provenance: frames.contains { $0.accel != nil } ? model.mode : nil) {
                SignalChart(time: time, series: [("x", frames.map { $0.accel?.x ?? .nan }), ("y", frames.map { $0.accel?.y ?? .nan }),
                                                 ("z", frames.map { $0.accel?.z ?? .nan })],
                            colors: ["x": .red, "y": .green, "z": .blue]).frame(height: 130)
            }
            Card("Gyroscope (rad/s)", provenance: frames.contains { $0.gyro != nil } ? model.mode : nil) {
                SignalChart(time: time, series: [("x", frames.map { $0.gyro?.x ?? .nan }), ("y", frames.map { $0.gyro?.y ?? .nan }),
                                                 ("z", frames.map { $0.gyro?.z ?? .nan })],
                            colors: ["x": .red, "y": .green, "z": .blue]).frame(height: 110)
            }
            Card("Heart rate samples") {
                let hr = frames.filter { $0.heartRate != nil }
                SignalChart(time: hr.map(\.time), series: [("signal", hr.compactMap(\.heartRate))], colors: ["signal": .red]).frame(height: 90)
            }
            Card("External Bluetooth sensor", provenance: ble.deviceName == nil ? nil : .imported) {
                LabeledContent("Status", value: ble.status)
                if let n = ble.deviceName { LabeledContent("Device", value: n) }
                if let hr = ble.heartRate { LabeledContent("Heart rate", value: "\(hr) bpm") }
                if !ble.frames.isEmpty {
                    SignalChart(time: ble.frames.suffix(750).map(\.time), series: [("signal", ble.frames.suffix(750).map { $0.ppg ?? .nan })]).frame(height: 100)
                }
                HStack {
                    Button("Scan") { ble.start() }
                    Button("Stop") { ble.stop() }
                }
                .buttonStyle(.bordered)
                Text("Standard Heart Rate profile or the CardioSense PPG profile. Not verified with hardware.").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .json]) { result in
            if case .success(let url) = result { model.importRecording(url) }
        }
        .onAppear { if UserDefaults.standard.bool(forKey: "autoSession") { model.startStreaming(record: true) } }
    }
}
