// Writes synthetic training shards using the exact preprocessing the app uses at inference time.
//   cardio-gen <outDir> [subjects] [seed]
import Foundation
import CardioKit

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: cardio-gen <outDir> [subjects] [seed]"); exit(2) }
let out = URL(fileURLWithPath: args[1], isDirectory: true)
let subjects = args.count > 2 ? Int(args[2]) ?? 2000 : 2000
let seed = args.count > 3 ? UInt64(args[3]) ?? 7 : 7
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func writer(_ name: String) throws -> FileHandle {
    let url = out.appendingPathComponent(name)
    FileManager.default.createFile(atPath: url.path, contents: nil)
    return try FileHandle(forWritingTo: url)
}
func write(_ h: FileHandle, _ v: [Float]) throws { try v.withUnsafeBytes { try h.write(contentsOf: Data($0)) } }

let ppg = try writer("ppg.f32"), accel = try writer("accel.f32"), daily = try writer("daily.f32")
let meta = try writer("meta.csv"), dailyMeta = try writer("daily_meta.csv")
try meta.write(contentsOf: Data("subject,label,latent,height,has_accel,motion,sqi,heart_rate\n".utf8))
try dailyMeta.write(contentsOf: Data("subject,label,latent,coverage\n".utf8))

var rng = SeededRNG(seed: seed)
var kept = 0
let end = Date(timeIntervalSince1970: 1_800_000_000)
for subject in 0..<subjects {
    let z = rng.uniform()
    let label = rng.uniform() < 1 / (1 + exp(-9 * (z - 0.55))) ? 1 : 0
    let p = SyntheticParameters(latent: z, heartRate: rng.uniform(52, 98), hrvMs: rng.uniform(15, 80),
                                noise: rng.uniform(0.005, 0.07), motionBursts: rng.uniform() < 0.15 ? rng.uniform(0, 0.12) : 0,
                                hasAccel: rng.uniform() < 0.85, heightCm: rng.uniform(150, 195))
    let frames = SyntheticSignal.frames(p, seconds: 37.5, seed: rng.next())
    for w in Pipeline.analyze(frames).windows where w.quality.isUsable {
        try write(ppg, w.ppg)
        try write(accel, w.accel)
        try meta.write(contentsOf: Data("\(subject),\(label),\(z),\(p.heightCm),\(w.hasAccel ? 1 : 0),\(w.quality.motionRMS),\(w.quality.index),\(p.heartRate)\n".utf8))
        kept += 1
    }
    // Model B history: same arbitrary latent structure as the app's generator, per subject.
    var history = SyntheticSignal.history(.stable, seed: rng.next(), days: 14, endingAt: end)
    let shift = z - SyntheticParameters.scenario(.stable).latent
    let offsets: [MetricKind: Double] = [.restingHeartRate: 8, .heartRate: 8, .hrvSDNN: -18, .steps: -3500, .sleepHours: -0.9]
    let between: [MetricKind: Double] = [.restingHeartRate: 4, .heartRate: 4, .hrvSDNN: 7, .steps: 1500, .sleepHours: 0.5]
    var personal: [MetricKind: Double] = [:]
    for k in DailyFeatures.metrics { personal[k] = rng.gaussian() * between[k]! }
    let missingness = rng.uniform(0, 0.4)
    history = history.compactMap { o in
        guard rng.uniform() > missingness else { return nil }
        var o = o
        o.value += (offsets[o.kind] ?? 0) * shift + (personal[o.kind] ?? 0)
        return o
    }
    let f = DailyFeatures.build(history, endingAt: end)
    try write(daily, f.values)
    try dailyMeta.write(contentsOf: Data("\(subject),\(label),\(z),\(f.coverage)\n".utf8))
}
print("subjects \(subjects), usable waveform windows \(kept)")
