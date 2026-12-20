import Foundation
import IOKit
import IOKit.ps
import BrisaKit

public enum BatteryReader {
    /// Reads AppleSmartBattery from the IORegistry. Returns nil on Macs without a battery.
    public static func read() -> BatteryInfo? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let dict = unmanaged?.takeRetainedValue() as? [String: Any] else { return nil }

        // macOS 27 moved the raw capacities into the nested "BatteryData" dictionary.
        let nested = dict["BatteryData"] as? [String: Any] ?? [:]
        func int(_ key: String) -> Int? { ((dict[key] ?? nested[key]) as? NSNumber)?.intValue }
        func bool(_ key: String) -> Bool { (dict[key] as? NSNumber)?.boolValue ?? false }

        guard bool("BatteryInstalled") || int("CycleCount") != nil else { return nil }

        let design = int("DesignCapacity")
        let rawMax = int("AppleRawMaxCapacity") ?? int("NominalChargeCapacity")
        var health: Double?
        if let design, let rawMax, design > 0 { health = min(Double(rawMax) / Double(design) * 100, 120) }

        var charge: Double?
        if let current = int("CurrentCapacity"), let max = int("MaxCapacity"), max > 0 {
            charge = Double(current) / Double(max) * 100
        }

        // Temperature is reported in hundredths of a degree Celsius.
        let temperature = int("Temperature").map { Double($0) / 100 }

        return BatteryInfo(cycleCount: int("CycleCount"),
                           designCycleCount: int("DesignCycleCount9C"),
                           designCapacity: design,
                           maxCapacity: rawMax,
                           healthPercent: health,
                           chargePercent: charge,
                           temperatureC: temperature,
                           isCharging: bool("IsCharging"),
                           externalPower: bool("ExternalConnected"),
                           condition: condition())
    }

    /// "Good", "Fair", "Poor"/"Check Battery" as reported by the power-sources API.
    static func condition() -> String? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any] else { continue }
            if let health = description[kIOPSBatteryHealthKey] as? String { return health }
        }
        return nil
    }
}
