import Foundation
import CBrisa
import BrisaKit

/// Collects temperatures from two sources:
/// 1. SMC keys starting with `T` (discovered by enumerating every key, so new chips work without a table).
/// 2. Apple Silicon HID temperature sensors (named sensors such as "PMU tdie1", "NAND CH0 temp").
public final class SensorReader: @unchecked Sendable {
    private let smc: SMC?
    private var smcKeys: [(key: String, group: SensorGroup)] = []
    public var includeHID = true
    public private(set) var discoveredAt: Date?

    public init(smc: SMC?) {
        self.smc = smc
        discover()
    }

    /// Scans all SMC keys for plausible temperature sensors (takes ~0.1–1 s).
    public func discover() {
        guard let smc else { return }
        var found: [(key: String, group: SensorGroup)] = []
        for key in smc.allKeys() where key.hasPrefix("T") {
            guard let group = SensorClassifier.group(smcKey: key),
                  let value = smc.number(key),
                  SensorReading.isPlausible(value) else { continue }
            found.append((key: key, group: group))
        }
        smcKeys = found
        discoveredAt = Date()
    }

    public var smcSensorCount: Int { smcKeys.count }

    public func read() -> [SensorReading] {
        var readings: [SensorReading] = []
        if let smc {
            for (key, group) in smcKeys {
                guard let value = smc.number(key), SensorReading.isPlausible(value) else { continue }
                readings.append(SensorReading(id: "smc:\(key)",
                                              name: SensorClassifier.displayName(smcKey: key, group: group),
                                              group: group, celsius: value, origin: .smc))
            }
        }
        if includeHID {
            var seen = Set<String>()
            for (name, value) in HIDTemperatures.read() where SensorReading.isPlausible(value) {
                guard !SensorClassifier.isCalibration(hidName: name), seen.insert(name).inserted else { continue }
                readings.append(SensorReading(id: "hid:\(name)",
                                              name: SensorClassifier.displayName(hidName: name),
                                              group: SensorClassifier.group(hidName: name),
                                              celsius: value, origin: .hid))
            }
        }
        return readings.sorted {
            ($0.group.sortOrder, $0.name) < ($1.group.sortOrder, $1.name)
        }
    }
}

public enum HIDTemperatures {
    public static func read() -> [(name: String, celsius: Double)] {
        let capacity = 256
        var buffer = [BrisaHIDSensor](repeating: BrisaHIDSensor(), count: capacity)
        let count = Int(brisa_hid_read_temperatures(&buffer, Int32(capacity)))
        guard count > 0 else { return [] }
        return buffer.prefix(count).map { sensor in
            let name = withUnsafeBytes(of: sensor.name) { raw -> String in
                let bytes = raw.prefix { $0 != 0 }
                return String(decoding: bytes, as: UTF8.self)
            }
            return (name, sensor.celsius)
        }
    }
}
