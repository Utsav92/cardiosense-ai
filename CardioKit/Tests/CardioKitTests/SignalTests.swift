import XCTest
@testable import CardioKit

final class SignalTests: XCTestCase {
    private func sine(_ hz: Double, seconds: Double = 15) -> [Double] {
        (0..<Int(seconds * 50)).map { sin(2 * .pi * hz * Double($0) / 50) }
    }
    private func rms(_ x: [Double]) -> Double { (x[100..<(x.count - 100)].map { $0 * $0 }.reduce(0, +) / Double(x.count - 200)).squareRoot() }

    func testBandpassPassesCardiacBandAndRejectsOutside() {
        XCTAssertGreaterThan(rms(DSP.bandpass(sine(1.5))), 0.65)
        XCTAssertLessThan(rms(DSP.bandpass(sine(0.05))), 0.05)
        XCTAssertLessThan(rms(DSP.bandpass(sine(20))), 0.08)
    }

    /// Reference values from SciPy (`cardiosense.dsp.bandpass`), so training and device filtering agree.
    func testBandpassMatchesSciPy() {
        let x = (0..<750).map { i -> Double in
            let t = Double(i) / 50
            return sin(2 * .pi * 1.2 * t) + 0.5 * sin(2 * .pi * 0.2 * t + 1) + 0.2 * sin(2 * .pi * 13 * t) + 2
        }
        let y = DSP.bandpass(x)
        for (i, v) in [(0, -0.0001035594), (1, 0.1622946208), (100, 0.5652456027), (375, -0.0104906759), (600, 0.5663987214), (749, 0.000120998)] {
            XCTAssertEqual(y[i], v, accuracy: 1e-8, "sample \(i)")
        }
    }

    func testBaselineRemoval() {
        let drifting = zip(sine(1.2), sine(0.08)).map { $0 + 3 * $1 }
        XCTAssertEqual(rms(DSP.removeBaseline(drifting)), rms(DSP.removeBaseline(sine(1.2))), accuracy: 0.1)
    }

    func testNormalization() {
        let z = DSP.normalize([1, 2, 3, 4, 5])
        XCTAssertEqual(z.reduce(0, +), 0, accuracy: 1e-9)
        XCTAssertEqual(z.map { $0 * $0 }.reduce(0, +) / 5, 1, accuracy: 1e-9)
        XCTAssertEqual(DSP.normalize([2, 2, 2]), [0, 0, 0])
    }

    func testPeaksAndIntervalsMatchKnownHeartRate() {
        for bpm in [55.0, 72, 96] {
            let frames = SyntheticSignal.frames(.init(latent: 0.2, heartRate: bpm, hrvMs: 5, noise: 0.01), seconds: 30, seed: 3)
            let f = DSP.pulseFeatures(DSP.bandpass(frames.map { $0.ppg! }))!
            XCTAssertEqual(f.heartRate, bpm, accuracy: 2.5)
            XCTAssertGreaterThan(f.upstrokeMs, 50)
            XCTAssertGreaterThan(f.widthHalfMs, 50)
            XCTAssertGreaterThan(f.amplitude, 0)
        }
    }

    func testSpectrumFindsDominantFrequency() {
        let s = DSP.spectralFeatures(sine(1.3))
        XCTAssertEqual(s.dominantHz, 1.3, accuracy: 0.05)
        XCTAssertGreaterThan(s.cardiacConcentration, 0.8)
        XCTAssertLessThan(s.entropy, 0.6)
    }

    func testAccelerometerMagnitude() {
        XCTAssertEqual(DSP.magnitude([Vector3(3, 4, 0)]), [5])
    }

    func testResampleSynchronisesAndKeepsGapsMissing() {
        let r = DSP.resample(times: [0, 0.04, 1.0], values: [0, 4, 9], fs: 50, start: 0, count: 51)
        XCTAssertEqual(r[1], 2, accuracy: 1e-9)
        XCTAssertTrue(r[25].isNaN)
        XCTAssertEqual(r[50], 9)
        XCTAssertEqual(DSP.fillGaps([.nan, 1, .nan, 3, .nan]), [1, 1, 2, 3, 3])
    }

    func testWindowingIsFifteenSecondsWithHalfOverlap() {
        let a = Pipeline.analyze(SyntheticSignal.frames(.scenario(.stable), seconds: 60, seed: 42))
        XCTAssertEqual(a.windows.map(\.startTime), [0, 7.5, 15, 22.5, 30, 37.5, 45])
        XCTAssertTrue(a.windows.allSatisfy { $0.ppg.count == 750 && $0.accel.count == 2250 })
    }

    func testQualitySeparatesScenarios() {
        func analyze(_ s: Scenario) -> RecordingAnalysis { Pipeline.analyze(SyntheticSignal.frames(.scenario(s), seconds: 60, seed: 42)) }
        for s in [Scenario.stable, .elevated, .high] { XCTAssertEqual(analyze(s).usable.count, 7, "\(s)") }
        let motion = analyze(.motion)
        XCTAssertEqual(motion.usable.count, 0)
        XCTAssertGreaterThan(motion.motionFraction, 0.9)
        XCTAssertLessThan(analyze(.missing).usable.count, 4)
        XCTAssertEqual(DSP.quality(rawPPG: [Double](repeating: 1, count: 750), accel: []).index, 0)
    }

    func testGeneratorIsDeterministic() {
        let p = SyntheticParameters.scenario(.elevated)
        XCTAssertEqual(SyntheticSignal.frames(p, seconds: 5, seed: 9), SyntheticSignal.frames(p, seconds: 5, seed: 9))
        XCTAssertNotEqual(SyntheticSignal.frames(p, seconds: 5, seed: 9), SyntheticSignal.frames(p, seconds: 5, seed: 10))
    }

    func testCSVImport() throws {
        let frames = try ResearchSensorProvider.parseCSV("time,ppg,ax,ay,az\n0.02,2,0,0,1\n0,1,0,0,1\n0.04,,0,0,1\n")
        XCTAssertEqual(frames.map(\.time), [0, 0.02, 0.04])
        XCTAssertNil(frames[2].ppg)
        XCTAssertThrowsError(try ResearchSensorProvider.parseCSV("ppg\n1\n"))
        XCTAssertThrowsError(try ResearchSensorProvider.parseCSV(""))
    }

    func testBluetoothPacketParsing() {
        XCTAssertEqual(BLESensor.parseHeartRate(Data([0x00, 72])), 72)
        XCTAssertEqual(BLESensor.parseHeartRate(Data([0x01, 0x2C, 0x01])), 300)
        XCTAssertNil(BLESensor.parseHeartRate(Data([0x01, 1])))
        let p = BLESensor.parsePPG(Data([0xE8, 0x03, 0, 0, 0xFF, 0xFF, 0x02, 0x00]))!
        XCTAssertEqual(p.millis, 1000)
        XCTAssertEqual(p.samples, [-1, 2])
        XCTAssertNil(BLESensor.parsePPG(Data([1, 2, 3])))
    }
}
