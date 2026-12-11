import SwiftUI
import CardioKit

/// `-demoTour YES`: walks through every watch feature for recordings, using the same model calls as the
/// buttons. Captions go to a file; the current segment number is drawn on screen so video and text stay aligned.
@MainActor
struct DemoTour {
    let model: AppModel
    let ui: WatchUI
    private final class Log { var captions: [String] = [] }
    private let log = Log()

    private func mark(_ caption: String) {
        log.captions.append(caption)
        ui.segment = log.captions.count
        let url = URL.documentsDirectory.appending(path: "tour.json")
        try? JSONEncoder().encode(log.captions).write(to: url)
    }
    private func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    private func go(_ page: WatchPage) { withAnimation(.easeInOut(duration: 0.5)) { ui.page = page } }
    private func scenario(_ s: Scenario, speed: Double = 8) async {
        await model.update({ $0.scenario = s; $0.speed = speed; $0.simulatorMode = true }, publish: false)
    }

    func run() async {
        ui.page = .overview
        await wait(5)    // let the launch animation finish before the first caption
        mark("Research consent comes first")
        await wait(4)
        // The recorder only emits a frame for a visible change, so mark and change happen together.
        mark("1 · Cardiovascular overview")
        model.consented = true
        await model.start()
        await scenario(.stable, speed: 1)
        model.quickAnalysis()
        await wait(5)

        go(.live)
        mark("2 · Live sensors: synthetic PPG and motion")
        model.startStreaming(duration: 60, record: false)
        await wait(8)
        ui.scrollToEnd(.live)
        await wait(3)
        model.stopStreaming()

        await scenario(.stable, speed: 8)
        go(.session)
        mark("3 · Guided 60 s session (replayed 8×)")
        await wait(2.5)
        model.startStreaming(duration: 60, record: true)
        for _ in 0..<200 {
            if case .finished = model.sessionState { break }
            await wait(0.2)
        }
        mark("3 · Session summary")
        ui.scrollToEnd(.session)
        await wait(4.5)

        go(.screening)
        mark("4 · AI screening: stable scenario")
        await wait(4)
        await scenario(.high)
        mark("4 · High synthetic scenario")
        await wait(4)
        await scenario(.motion)
        mark("Motion contaminated: the model abstains")
        await wait(4.5)
        await scenario(.missing)
        mark("Missing data: the model abstains")
        await wait(4)

        await scenario(.high)
        ui.trendIndex = 0
        ui.trendDays = 7
        go(.trends)
        mark("5 · Trends: heart rate, 7 days")
        await wait(3.5)
        ui.trendIndex = 1
        mark("5 · Trends: HRV")
        await wait(2.5)
        ui.trendIndex = 2
        ui.trendDays = 30
        mark("5 · Trends: activity, 30 days")
        await wait(3)
        ui.trendIndex = 3
        mark("5 · Trends: sleep, 30 days")
        await wait(3)

        go(.notifications)
        mark("6 · Simulated research notifications")
        await wait(2)
        withAnimation { ui.preview = .reminder }
        await wait(3.5)

        go(.settings)
        mark("7 · Settings: simulator mode and scenarios")
        await wait(3.5)
        ui.scrollToEnd(.settings)
        mark("7 · Consent, privacy and data deletion")
        await wait(4)

        go(.overview)
        mark("CardioSense AI · research demonstrator")
        await wait(3.5)
        mark("end")
    }
}
