import Foundation

/// Maps raw SMC keys and HID sensor names to groups and readable names.
///
/// Apple does not document SMC keys; the prefixes below are the conventions
/// observed across Intel and Apple Silicon Macs and used by open-source tools.
/// Unknown keys still show up, under "Otros", so new chips (M6…) work out of the box.
public enum SensorClassifier {
    public static func group(smcKey key: String) -> SensorGroup? {
        guard key.utf8.count == 4, key.hasPrefix("T") else { return nil }
        let prefix = String(key.prefix(2))
        switch prefix {
        case "Tp", "Te", "Tc", "TC": return .cpu
        case "Tg", "TG": return .gpu
        case "Tm", "TM": return .memory
        case "TH", "Tn": return .storage
        case "TB": return .battery
        case "Ta", "TA": return .airflow
        case "Ts", "TS": return .enclosure
        case "TW": return .wireless
        case "TV", "Ti", "TI", "TP", "Tz", "TZ": return .power
        default: return .other
        }
    }

    private static let knownSMCNames: [String: String] = [
        "TB0T": "Batería",
        "TB1T": "Batería 1",
        "TB2T": "Batería 2",
        "TaLP": "Flujo de aire izquierdo",
        "TaRF": "Flujo de aire derecho",
        "TaLT": "Flujo de aire izquierdo (arriba)",
        "TaRT": "Flujo de aire derecho (arriba)",
        "Ts0P": "Reposamanos",
        "Ts1P": "Reposamanos 2",
        "Ts0S": "Carcasa inferior",
        "TW0P": "Wi‑Fi",
        "TH0x": "SSD",
        "TH0a": "SSD A",
        "TH0b": "SSD B",
        "TC0P": "CPU (proximidad)",
        "Tc0P": "CPU (proximidad)",
        "TG0P": "GPU (proximidad)",
        "Tg0P": "GPU (proximidad)",
        "Tm0P": "Memoria (proximidad)",
        "Tm1P": "Memoria 2 (proximidad)",
    ]

    public static func displayName(smcKey key: String, group: SensorGroup) -> String {
        if let known = knownSMCNames[key] { return known }
        switch group {
        case .cpu: return "CPU \(key)"
        case .gpu: return "GPU \(key)"
        default: return "\(group.displayName) \(key)"
        }
    }

    /// "PMU tcal" / "PMU2 tcal" are calibration references: they report a constant
    /// (51.8 °C on M6), not a temperature, and would mask the real hottest sensor.
    public static func isCalibration(hidName name: String) -> Bool {
        name.lowercased().hasSuffix("tcal")
    }

    public static func group(hidName name: String) -> SensorGroup {
        let n = name.lowercased()
        if n.contains("gpu") { return .gpu }
        if n.contains("pacc") || n.contains("eacc") || n.contains("cpu") || n.contains("pcore") || n.contains("ecore") { return .cpu }
        if n.contains("nand") || n.contains("ssd") { return .storage }
        if n.contains("battery") || n.contains("gas gauge") { return .battery }
        if n.contains("dram") || n.contains("memory") || n.contains("mem ") { return .memory }
        if n.contains("wifi") || n.contains("wlan") || n.contains("bluetooth") { return .wireless }
        if n.contains("ambient") || n.contains("airflow") { return .airflow }
        if n.contains("skin") || n.contains("palm") || n.contains("enclosure") { return .enclosure }
        if n.contains("tdie") || n.contains("tdev") || n.contains("soc") || n.contains("pmu") || n.contains("ane") { return .soc }
        return .other
    }

    public static func displayName(hidName name: String) -> String {
        let n = name.lowercased()
        if n.hasPrefix("pacc") { return name.replacingOccurrences(of: "pACC MTR Temp Sensor", with: "CPU P-core ") }
        if n.hasPrefix("eacc") { return name.replacingOccurrences(of: "eACC MTR Temp Sensor", with: "CPU E-core ") }
        if n.hasPrefix("gpu mtr") { return name.replacingOccurrences(of: "GPU MTR Temp Sensor", with: "GPU ") }
        if n.contains("gas gauge battery") { return "Batería (gas gauge)" }
        if n.hasPrefix("nand") { return "SSD " + name.dropFirst(4).trimmingCharacters(in: .whitespaces) }
        return name
    }
}
