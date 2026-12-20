import Foundation

public enum BrisaVersion {
    public static let current = "0.1.0"
}

public enum BrisaPaths {
    public static let daemonLabel = "io.brisa.daemon"
    public static let socket = "/var/run/brisad.sock"
    public static let configDirectory = "/Library/Application Support/Brisa"
    public static let configFile = configDirectory + "/config.json"
    public static let daemonBinary = "/Library/PrivilegedHelperTools/io.brisa.daemon"
    public static let launchdPlist = "/Library/LaunchDaemons/io.brisa.daemon.plist"
    public static let cliBinary = "/usr/local/bin/brisa"
    public static let daemonLog = "/var/log/brisad.log"
}

// MARK: - Sensors

public enum SensorGroup: String, Codable, CaseIterable, Hashable, Sendable {
    case cpu, gpu, soc, memory, storage, battery, airflow, enclosure, wireless, power, other

    /// Groups considered when looking for "the hottest component".
    public static let computeGroups: Set<SensorGroup> = [.cpu, .gpu, .soc, .memory, .storage]

    public var displayName: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .soc: return "SoC"
        case .memory: return "Memoria"
        case .storage: return "SSD"
        case .battery: return "Batería"
        case .airflow: return "Flujo de aire"
        case .enclosure: return "Carcasa"
        case .wireless: return "Wi‑Fi / Bluetooth"
        case .power: return "Alimentación"
        case .other: return "Otros"
        }
    }

    public var sortOrder: Int { SensorGroup.allCases.firstIndex(of: self) ?? 99 }
}

public enum SensorOrigin: String, Codable, Sendable {
    case smc, hid
}

public struct SensorReading: Codable, Hashable, Identifiable, Sendable {
    /// Stable identifier, e.g. `smc:Tp09` or `hid:PMU tdie1`.
    public var id: String
    public var name: String
    public var group: SensorGroup
    public var celsius: Double
    public var origin: SensorOrigin

    public init(id: String, name: String, group: SensorGroup, celsius: Double, origin: SensorOrigin) {
        self.id = id
        self.name = name
        self.group = group
        self.celsius = celsius
        self.origin = origin
    }

    /// Values outside this range are treated as invalid / inactive sensors.
    public static func isPlausible(_ celsius: Double) -> Bool {
        celsius.isFinite && celsius > 1 && celsius < 130
    }
}

public extension Array where Element == SensorReading {
    func hottest(in groups: Set<SensorGroup>) -> SensorReading? {
        filter { groups.contains($0.group) }.max { $0.celsius < $1.celsius }
    }

    func hottest(_ group: SensorGroup) -> SensorReading? {
        hottest(in: [group])
    }
}

// MARK: - Fans

public struct FanInfo: Codable, Hashable, Identifiable, Sendable {
    public var index: Int
    public var actualRPM: Double
    public var minRPM: Double
    public var maxRPM: Double
    public var targetRPM: Double
    /// True when the fan is under manual (Brisa) control.
    public var manual: Bool

    public var id: Int { index }

    public init(index: Int, actualRPM: Double, minRPM: Double, maxRPM: Double, targetRPM: Double, manual: Bool) {
        self.index = index
        self.actualRPM = actualRPM
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.targetRPM = targetRPM
        self.manual = manual
    }

    public var name: String { "Ventilador \(index + 1)" }

    /// Current speed as a 0–100 fraction of the fan's maximum.
    public var loadPercent: Double {
        guard maxRPM > 0 else { return 0 }
        return min(max(actualRPM / maxRPM * 100, 0), 100)
    }

    /// Maps 0–100 % to the fan's [min, max] RPM range.
    public func rpm(forPercent percent: Double) -> Int {
        let low = max(minRPM, 0)
        let high = max(maxRPM, low)
        let clamped = min(max(percent, 0), 100)
        return Int((low + (high - low) * clamped / 100).rounded())
    }

    public func clampRPM(_ rpm: Int) -> Int {
        let low = Int(max(minRPM, 0).rounded())
        let high = Int(max(maxRPM, minRPM).rounded())
        return min(max(rpm, low), high)
    }
}

public struct FanAlert: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Fan should be spinning but reports ~0 RPM.
        case stalled
        /// Fan spins well below the requested speed.
        case belowTarget
    }

    public var fan: Int
    public var kind: Kind
    public var since: Date

    public init(fan: Int, kind: Kind, since: Date) {
        self.fan = fan
        self.kind = kind
        self.since = since
    }

    public var message: String {
        switch kind {
        case .stalled: return "El ventilador \(fan + 1) debería girar pero marca 0 RPM."
        case .belowTarget: return "El ventilador \(fan + 1) gira muy por debajo de la velocidad pedida."
        }
    }
}

// MARK: - Battery

public struct BatteryInfo: Codable, Hashable, Sendable {
    public var cycleCount: Int?
    public var designCycleCount: Int?
    public var designCapacity: Int?
    public var maxCapacity: Int?
    public var healthPercent: Double?
    public var chargePercent: Double?
    public var temperatureC: Double?
    public var isCharging: Bool
    public var externalPower: Bool
    /// System health string, e.g. "Good" / "Check Battery".
    public var condition: String?

    public init(cycleCount: Int? = nil, designCycleCount: Int? = nil, designCapacity: Int? = nil,
                maxCapacity: Int? = nil, healthPercent: Double? = nil, chargePercent: Double? = nil,
                temperatureC: Double? = nil, isCharging: Bool = false, externalPower: Bool = false,
                condition: String? = nil) {
        self.cycleCount = cycleCount
        self.designCycleCount = designCycleCount
        self.designCapacity = designCapacity
        self.maxCapacity = maxCapacity
        self.healthPercent = healthPercent
        self.chargePercent = chargePercent
        self.temperatureC = temperatureC
        self.isCharging = isCharging
        self.externalPower = externalPower
        self.condition = condition
    }

    public var conditionDescription: String {
        switch condition?.lowercased() {
        case "good"?: return "Normal"
        case "fair"?: return "Aceptable"
        case "poor"?, "check battery"?: return "Revisar batería"
        case nil: return "Desconocido"
        default: return condition ?? "Desconocido"
        }
    }
}

// MARK: - Status

public struct DaemonStatus: Codable, Sendable {
    public var version: String
    public var timestamp: Date
    public var sensors: [SensorReading]
    public var fans: [FanInfo]
    public var battery: BatteryInfo?
    public var mode: ControlMode
    public var activeBoosts: [String]
    public var emergency: Bool
    public var curvePercent: Double?
    public var fanAlerts: [FanAlert]
    public var thermalState: String
    public var controlError: String?
    public var unlockMethod: String?
    public var notes: [String]
    /// False when the status was produced locally without the privileged daemon.
    public var fromDaemon: Bool

    public init(version: String = BrisaVersion.current, timestamp: Date = Date(), sensors: [SensorReading] = [],
                fans: [FanInfo] = [], battery: BatteryInfo? = nil, mode: ControlMode = .system,
                activeBoosts: [String] = [], emergency: Bool = false, curvePercent: Double? = nil,
                fanAlerts: [FanAlert] = [], thermalState: String = "nominal", controlError: String? = nil,
                unlockMethod: String? = nil, notes: [String] = [], fromDaemon: Bool = true) {
        self.version = version
        self.timestamp = timestamp
        self.sensors = sensors
        self.fans = fans
        self.battery = battery
        self.mode = mode
        self.activeBoosts = activeBoosts
        self.emergency = emergency
        self.curvePercent = curvePercent
        self.fanAlerts = fanAlerts
        self.thermalState = thermalState
        self.controlError = controlError
        self.unlockMethod = unlockMethod
        self.notes = notes
        self.fromDaemon = fromDaemon
    }

    public var hottestCPU: SensorReading? { sensors.hottest(.cpu) ?? sensors.hottest(.soc) }
    public var hottestGPU: SensorReading? { sensors.hottest(.gpu) }
    public var hottestOverall: SensorReading? { sensors.hottest(in: SensorGroup.computeGroups) }
}

public enum ThermalStateName {
    public static func describe(_ raw: String) -> String {
        switch raw {
        case "nominal": return "Normal"
        case "fair": return "Templado"
        case "serious": return "Alto (posible throttling)"
        case "critical": return "Crítico (throttling)"
        default: return raw
        }
    }
}
