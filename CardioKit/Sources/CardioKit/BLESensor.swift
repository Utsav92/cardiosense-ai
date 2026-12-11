#if canImport(CoreBluetooth)
import Foundation
import CoreBluetooth

/// External sensors. Two profiles only:
///  • the standard Bluetooth Heart Rate service (heart rate and RR intervals, no waveform);
///  • the CardioSense PPG profile (docs/BLE_PPG_PROFILE.md) for a research board streaming raw PPG.
/// Not verified against physical hardware.
public final class BLESensor: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    public static let heartRateService = CBUUID(string: "180D")
    static let heartRateMeasurement = CBUUID(string: "2A37")
    public static let ppgService = CBUUID(string: "7C1A0001-5B2E-4F9B-9C3D-2A6E1F0B8D41")
    static let ppgStream = CBUUID(string: "7C1A0002-5B2E-4F9B-9C3D-2A6E1F0B8D41")

    @Published public private(set) var status = "Idle"
    @Published public private(set) var deviceName: String?
    @Published public private(set) var heartRate: Int?
    @Published public private(set) var frames: [SensorFrame] = []

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var firstMillis: UInt32?

    public func start() {
        frames = []; firstMillis = nil
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) } else { scan() }
        status = "Scanning…"
    }
    public func stop() {
        central?.stopScan()
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        peripheral = nil; status = "Stopped"
    }
    private func scan() {
        guard central?.state == .poweredOn else { status = "Bluetooth unavailable"; return }
        central?.scanForPeripherals(withServices: [Self.ppgService, Self.heartRateService])
    }
    public func centralManagerDidUpdateState(_ c: CBCentralManager) { scan() }
    public func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        peripheral = p; c.stopScan(); c.connect(p)
    }
    public func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        deviceName = p.name ?? "Unnamed sensor"; status = "Connected"; p.delegate = self
        p.discoverServices([Self.ppgService, Self.heartRateService])
    }
    public func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) { status = "Disconnected" }
    public func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        p.services?.forEach { p.discoverCharacteristics([Self.ppgStream, Self.heartRateMeasurement], for: $0) }
    }
    public func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        s.characteristics?.forEach { p.setNotifyValue(true, for: $0) }
    }
    public func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard let data = c.value else { return }
        if c.uuid == Self.heartRateMeasurement { heartRate = Self.parseHeartRate(data) }
        if c.uuid == Self.ppgStream, let packet = Self.parsePPG(data) {
            if firstMillis == nil { firstMillis = packet.millis }
            let base = Double(packet.millis &- firstMillis!) / 1000
            frames += packet.samples.enumerated().map { SensorFrame(time: base + Double($0.offset) / CardioSense.sampleRate, ppg: Double($0.element)) }
            if frames.count > 30_000 { frames.removeFirst(frames.count - 30_000) }
        }
    }

    public static func parseHeartRate(_ data: Data) -> Int? {
        let b = [UInt8](data)
        guard b.count >= 2 else { return nil }
        if b[0] & 1 == 0 { return Int(b[1]) }
        return b.count >= 3 ? Int(b[1]) | Int(b[2]) << 8 : nil
    }

    /// uint32 LE milliseconds, then N × int16 LE samples at 50 Hz.
    public static func parsePPG(_ data: Data) -> (millis: UInt32, samples: [Int16])? {
        let b = [UInt8](data)
        guard b.count >= 6, (b.count - 4) % 2 == 0 else { return nil }
        let millis = (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[$1]) << (8 * $1) }
        let samples = stride(from: 4, to: b.count, by: 2).map { Int16(bitPattern: UInt16(b[$0]) | UInt16(b[$0 + 1]) << 8) }
        return (millis, samples)
    }
}
#endif
