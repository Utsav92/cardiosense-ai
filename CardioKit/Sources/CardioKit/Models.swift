import Foundation

public enum CardioSense {
    public static let disclaimer = "Research use only. Not a medical device. Does not measure blood pressure, diagnose hypertension, or guide medication."
    public static let sampleRate: Double = 50
    public static let windowSeconds: Double = 15
    public static let windowSamples = 750
    public static let hopSamples = 375          // 50 % overlap
    public static let appGroup = "group.com.cardiosense.research"
}

/// Where a value came from. Carried by every record, never inferred.
public enum DataProvenance: String, Codable, CaseIterable, Sendable {
    case real, imported, synthetic
    public var label: String {
        switch self {
        case .real: return "REAL"
        case .imported: return "IMPORTED"
        case .synthetic: return "SYNTHETIC"
        }
    }
}

public enum MetricKind: String, Codable, CaseIterable, Sendable {
    case heartRate, restingHeartRate, hrvSDNN, respiratoryRate, bloodOxygen
    case height, steps, activeEnergy, sleepHours, heartbeatSeries
    case accelerometer, gyroscope, ppg

    public var title: String {
        switch self {
        case .heartRate: return "Heart Rate"
        case .restingHeartRate: return "Resting HR"
        case .hrvSDNN: return "HRV (SDNN)"
        case .respiratoryRate: return "Respiratory Rate"
        case .bloodOxygen: return "Blood Oxygen"
        case .height: return "Height"
        case .steps: return "Steps"
        case .activeEnergy: return "Active Energy"
        case .sleepHours: return "Sleep"
        case .heartbeatSeries: return "Heartbeat Series"
        case .accelerometer: return "Accelerometer"
        case .gyroscope: return "Gyroscope"
        case .ppg: return "PPG waveform"
        }
    }

    public var unit: String {
        switch self {
        case .heartRate, .restingHeartRate: return "bpm"
        case .hrvSDNN: return "ms"
        case .respiratoryRate: return "br/min"
        case .bloodOxygen: return "%"
        case .height: return "cm"
        case .steps: return "steps"
        case .activeEnergy: return "kcal"
        case .sleepHours: return "h"
        case .heartbeatSeries: return "beats"
        case .accelerometer: return "g"
        case .gyroscope: return "rad/s"
        case .ppg: return "a.u."
        }
    }
}

public enum SensorAvailability: String, Codable, Sendable {
    case available, notAuthorized, unsupported, noData
    public var label: String {
        switch self {
        case .available: return "Available"
        case .notAuthorized: return "Not requested"
        case .unsupported: return "Unsupported"
        case .noData: return "No data"
        }
    }
}

public struct HealthObservation: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var kind: MetricKind
    public var value: Double
    public var date: Date
    public var provenance: DataProvenance
    public var source: String

    public init(id: String, kind: MetricKind, value: Double, date: Date, provenance: DataProvenance, source: String) {
        self.id = id; self.kind = kind; self.value = value; self.date = date
        self.provenance = provenance; self.source = source
    }
}

public struct Vector3: Codable, Hashable, Sendable {
    public var x, y, z: Double
    public init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }
    public var magnitude: Double { (x * x + y * y + z * z).squareRoot() }
}

/// One time-stamped multimodal sample. `nil` means the modality was not observed.
public struct SensorFrame: Codable, Hashable, Sendable {
    public var time: Double              // seconds from recording start
    public var ppg: Double?
    public var accel: Vector3?           // g, gravity included
    public var gyro: Vector3?            // rad/s
    public var heartRate: Double?
    public init(time: Double, ppg: Double? = nil, accel: Vector3? = nil, gyro: Vector3? = nil, heartRate: Double? = nil) {
        self.time = time; self.ppg = ppg; self.accel = accel; self.gyro = gyro; self.heartRate = heartRate
    }
}

public struct ReferenceBP: Codable, Identifiable, Hashable, Sendable {
    public enum Method: String, Codable, CaseIterable, Sendable {
        case upperArmCuff = "Upper-arm cuff"
        case ambulatory24h = "24-h ambulatory"
        case office = "Office"
        case synthetic = "Synthetic placeholder"
    }
    public var id: String
    public var date: Date
    public var systolic: Int
    public var diastolic: Int
    public var method: Method
    public var provenance: DataProvenance
    public init(id: String = UUID().uuidString, date: Date, systolic: Int, diastolic: Int, method: Method, provenance: DataProvenance) {
        self.id = id; self.date = date; self.systolic = systolic; self.diastolic = diastolic
        self.method = method; self.provenance = provenance
    }
    public var isPlausible: Bool { (60...260).contains(systolic) && (30...160).contains(diastolic) && systolic > diastolic }
}

public struct SessionSummary: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var date: Date
    public var durationSeconds: Double
    public var totalWindows: Int
    public var usableWindows: Int
    public var meanSQI: Double
    public var motionFraction: Double
    public var heartRate: Double?
    public var sdnnMs: Double?
    public var provenance: DataProvenance
    public var source: String
    public var device: String
    /// Scenario and seed of synthetic records; nil otherwise.
    public var context: String?
    public init(id: String = UUID().uuidString, date: Date, durationSeconds: Double, totalWindows: Int, usableWindows: Int,
                meanSQI: Double, motionFraction: Double, heartRate: Double?, sdnnMs: Double?,
                provenance: DataProvenance, source: String, device: String) {
        self.id = id; self.date = date; self.durationSeconds = durationSeconds; self.totalWindows = totalWindows
        self.usableWindows = usableWindows; self.meanSQI = meanSQI; self.motionFraction = motionFraction
        self.heartRate = heartRate; self.sdnnMs = sdnnMs; self.provenance = provenance
        self.source = source; self.device = device
    }
}

public enum Scenario: String, Codable, CaseIterable, Identifiable, Sendable {
    case stable, elevated, high, motion, missing
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .stable: return "Stable patterns"
        case .elevated: return "Elevated exp. score"
        case .high: return "High exp. score"
        case .motion: return "Motion contaminated"
        case .missing: return "Missing data"
        }
    }
}

public struct SimulationConfig: Codable, Hashable, Sendable {
    public var scenario: Scenario
    public var seed: UInt64
    public var speed: Double
    public var simulatorMode: Bool
    public var updated: Date
    public init(scenario: Scenario = .stable, seed: UInt64 = 42, speed: Double = 4, simulatorMode: Bool = true, updated: Date = .distantPast) {
        self.scenario = scenario; self.seed = seed; self.speed = speed
        self.simulatorMode = simulatorMode; self.updated = updated
    }
    /// Identifies which synthetic data belongs to this configuration.
    public var dataKey: String { "\(scenario.rawValue)-\(seed)" }
}

public enum ModelKind: String, Codable, Sendable {
    case waveform, healthKit
    public var title: String { self == .waveform ? "Model A · Waveform" : "Model B · HealthKit" }
}

public enum AbstentionReason: String, Codable, Sendable {
    case notValidatedForRealData, insufficientData, lowSignalQuality, outOfDistribution, noPPG, modelUnavailable, invalidInput
    public var message: String {
        switch self {
        case .notValidatedForRealData: return "No model validated for real or imported data. The bundled demo model was trained on synthetic signals only."
        case .insufficientData: return "Not enough data for a result."
        case .lowSignalQuality: return "Signal quality too low (motion or noise)."
        case .outOfDistribution: return "Input is unlike the training data."
        case .noPPG: return "No PPG waveform source. Apple Watch does not expose raw optical signals."
        case .modelUnavailable: return "Model could not be loaded."
        case .invalidInput: return "Input failed validation."
        }
    }
}

public struct InferenceResult: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var date: Date
    public var model: ModelKind
    public var modelVersion: String
    public var score: Double?            // nil when abstaining
    public var lower: Double?
    public var upper: Double?
    public var uncertainty: Double?      // 0 (certain) ... 1 (maximal entropy)
    public var oodDistance: Double?
    public var windowsUsed: Int
    public var windowsTotal: Int
    public var abstention: AbstentionReason?
    public var latencyMs: Double
    public var provenance: DataProvenance
    public var embedding: [Double]
    public var projection: [Double]      // 2-D PCA of the embedding
    public var context: String?          // scenario and seed of synthetic input

    public var band: String {
        guard let score else { return "No result" }
        if score < 0.4 { return "Lower" }
        if score < 0.7 { return "Elevated" }
        return "High"
    }
    /// Every surface that shows a number must show this next to it.
    public var caveat: String { provenance == .synthetic ? "Synthetic demo score. No clinical meaning." : "Experimental. Not a clinical finding." }
}
