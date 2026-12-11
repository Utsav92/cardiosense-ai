#if canImport(HealthKit)
import Foundation
import HealthKit
#if os(iOS) || os(watchOS)
import CoreMotion
#endif

/// Real measurements. Read-only: the app never writes to Health.
/// Raw optical (PPG) data is not exposed by Apple, so `.ppg` is always unsupported here.
public final class HealthKitSensorProvider: SensorDataProvider {
    private let store = HKHealthStore()
    private var requested = false
    #if os(iOS) || os(watchOS)
    private let motion = CMMotionManager()
    #endif

    public init() { requested = UserDefaults.standard.bool(forKey: "healthKitRequested") }
    public var name: String { "HealthKit · this device" }
    public var provenance: DataProvenance { .real }

    private static let quantities: [(MetricKind, HKQuantityTypeIdentifier, HKUnit, HKStatisticsOptions)] = [
        (.heartRate, .heartRate, HKUnit.count().unitDivided(by: .minute()), .discreteAverage),
        (.restingHeartRate, .restingHeartRate, HKUnit.count().unitDivided(by: .minute()), .discreteAverage),
        (.hrvSDNN, .heartRateVariabilitySDNN, .secondUnit(with: .milli), .discreteAverage),
        (.respiratoryRate, .respiratoryRate, HKUnit.count().unitDivided(by: .minute()), .discreteAverage),
        (.bloodOxygen, .oxygenSaturation, .percent(), .discreteAverage),
        (.height, .height, .meterUnit(with: .centi), .discreteAverage),
        (.steps, .stepCount, .count(), .cumulativeSum),
        (.activeEnergy, .activeEnergyBurned, .kilocalorie(), .cumulativeSum),
    ]

    private var readTypes: Set<HKObjectType> {
        var set: Set<HKObjectType> = [HKCategoryType(.sleepAnalysis), HKSeriesType.heartbeat()]
        for q in Self.quantities { set.insert(HKQuantityType(q.1)) }
        return set
    }

    public func requestAuthorization() async throws {
        guard HKHealthStore.isHealthDataAvailable() else { throw ProviderError.unsupported("Health data") }
        try await store.requestAuthorization(toShare: [], read: readTypes)
        requested = true
        UserDefaults.standard.set(true, forKey: "healthKitRequested")
    }

    public func availability() async -> [MetricKind: SensorAvailability] {
        var out: [MetricKind: SensorAvailability] = [.ppg: .unsupported]
        #if os(iOS) || os(watchOS)
        out[.accelerometer] = motion.isAccelerometerAvailable ? .available : .unsupported
        out[.gyroscope] = motion.isGyroAvailable ? .available : .unsupported
        #else
        out[.accelerometer] = .unsupported; out[.gyroscope] = .unsupported
        #endif
        let kinds = Self.quantities.map(\.0) + [.sleepHours, .heartbeatSeries]
        guard HKHealthStore.isHealthDataAvailable(), requested else {
            for k in kinds { out[k] = HKHealthStore.isHealthDataAvailable() ? .notAuthorized : .unsupported }
            return out
        }
        // HealthKit hides read denial by design, so "no data" covers both denied and empty.
        let found = Set((try? await observations(since: Date().addingTimeInterval(-30 * 86400)))?.map(\.kind) ?? [])
        for k in kinds { out[k] = found.contains(k) ? .available : .noData }
        return out
    }

    public func observations(since: Date) async throws -> [HealthObservation] {
        guard requested, HKHealthStore.isHealthDataAvailable() else { return [] }
        var out: [HealthObservation] = []
        let calendar = Calendar.current
        let anchor = calendar.startOfDay(for: since)
        let predicate = HKQuery.predicateForSamples(withStart: anchor, end: Date())
        for (kind, id, unit, options) in Self.quantities where kind != .height {
            let descriptor = HKStatisticsCollectionQueryDescriptor(
                predicate: .quantitySample(type: HKQuantityType(id), predicate: predicate),
                options: options, anchorDate: anchor, intervalComponents: DateComponents(day: 1))
            guard let collection = try? await descriptor.result(for: store) else { continue }
            for stat in collection.statistics() {
                let quantity = options == .cumulativeSum ? stat.sumQuantity() : stat.averageQuantity()
                guard var v = quantity?.doubleValue(for: unit) else { continue }
                if kind == .bloodOxygen { v *= 100 }
                out.append(HealthObservation(id: "hk-\(kind.rawValue)-\(Int(stat.startDate.timeIntervalSince1970))",
                                             kind: kind, value: v, date: stat.startDate, provenance: .real, source: "HealthKit daily"))
            }
        }
        let height = HKSampleQueryDescriptor(predicates: [.quantitySample(type: HKQuantityType(.height))],
                                             sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)], limit: 1)
        if let s = try? await height.result(for: store).first {
            out.append(HealthObservation(id: s.uuid.uuidString, kind: .height, value: s.quantity.doubleValue(for: .meterUnit(with: .centi)),
                                         date: s.endDate, provenance: .real, source: s.sourceRevision.source.name))
        }
        let sleep = HKSampleQueryDescriptor(predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: predicate)],
                                            sortDescriptors: [SortDescriptor(\.startDate)])
        if let samples = try? await sleep.result(for: store) {
            let asleep = HKCategoryValueSleepAnalysis.allAsleepValues.map(\.rawValue)
            var nights: [Date: [(Date, Date)]] = [:]
            for s in samples where asleep.contains(s.value) {
                nights[calendar.startOfDay(for: s.endDate), default: []].append((s.startDate, s.endDate))
            }
            for (day, spans) in nights {
                // Merge overlapping sources so a night is not counted twice.
                var total = 0.0, edge = Date.distantPast
                for (a, b) in spans.sorted(by: { $0.0 < $1.0 }) where b > edge {
                    total += b.timeIntervalSince(max(a, edge)); edge = b
                }
                out.append(HealthObservation(id: "hk-sleep-\(Int(day.timeIntervalSince1970))", kind: .sleepHours,
                                             value: total / 3600, date: day, provenance: .real, source: "HealthKit sleep"))
            }
        }
        let series = HKSampleQueryDescriptor(predicates: [.sample(type: HKSeriesType.heartbeat(), predicate: predicate)],
                                             sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)], limit: 20)
        if let found = try? await series.result(for: store) {
            for case let s as HKHeartbeatSeriesSample in found {
                out.append(HealthObservation(id: s.uuid.uuidString, kind: .heartbeatSeries, value: Double(s.count),
                                             date: s.startDate, provenance: .real, source: s.sourceRevision.source.name))
            }
        }
        return out.sorted { $0.date < $1.date }
    }

    /// Beat-to-beat intervals (ms) of the most recent heartbeat series, skipping flagged gaps.
    public func latestBeatIntervals() async throws -> [Double] {
        let query = HKSampleQueryDescriptor(predicates: [.sample(type: HKSeriesType.heartbeat())],
                                            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)], limit: 1)
        guard let sample = try await query.result(for: store).first as? HKHeartbeatSeriesSample else { return [] }
        let beats = HKHeartbeatSeriesQueryDescriptor(sample)
        var previous: Double?, out: [Double] = []
        for try await beat in beats.results(for: store) {
            let t = beat.timeIntervalSinceStart
            if let p = previous, !beat.precededByGap { out.append((t - p) * 1000) }
            previous = t
        }
        return out
    }

    /// Foreground-only Core Motion plus whatever heart-rate samples HealthKit publishes meanwhile.
    public func frames(duration: Double) -> AsyncStream<[SensorFrame]> {
        AsyncStream { continuation in
            #if os(iOS) || os(watchOS)
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            let collector = HeartRateCollector()
            let heartQuery = HKAnchoredObjectQuery(type: HKQuantityType(.heartRate),
                                                   predicate: HKQuery.predicateForSamples(withStart: Date(), end: nil),
                                                   anchor: nil, limit: HKObjectQueryNoLimit) { _, s, _, _, _ in collector.add(s) }
            heartQuery.updateHandler = { _, s, _, _, _ in collector.add(s) }
            if requested { store.execute(heartQuery) }
            guard motion.isDeviceMotionAvailable else { continuation.finish(); return }
            motion.deviceMotionUpdateInterval = 1 / CardioSense.sampleRate
            var start: TimeInterval?
            var batch: [SensorFrame] = []
            motion.startDeviceMotionUpdates(to: queue) { [motion, store] data, _ in
                guard let d = data else { return }
                if start == nil { start = d.timestamp }
                let t = d.timestamp - start!
                let a = d.userAcceleration, g = d.gravity, r = d.rotationRate
                batch.append(SensorFrame(time: t, accel: Vector3(a.x + g.x, a.y + g.y, a.z + g.z),
                                         gyro: Vector3(r.x, r.y, r.z), heartRate: collector.take()))
                if batch.count >= 10 { continuation.yield(batch); batch = [] }
                if t >= duration { motion.stopDeviceMotionUpdates(); store.stop(heartQuery); continuation.finish() }
            }
            continuation.onTermination = { [motion, store] _ in motion.stopDeviceMotionUpdates(); store.stop(heartQuery) }
            #else
            continuation.finish()
            #endif
        }
    }
}

private final class HeartRateCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: Double?
    func add(_ samples: [HKSample]?) {
        guard let s = samples?.compactMap({ $0 as? HKQuantitySample }).last else { return }
        lock.lock(); latest = s.quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute())); lock.unlock()
    }
    func take() -> Double? {
        lock.lock(); defer { latest = nil; lock.unlock() }
        return latest
    }
}
#endif
