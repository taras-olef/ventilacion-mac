import Foundation

public struct BrisaError: Error, CustomStringConvertible, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

// MARK: - Sensor source

/// Which temperature drives a curve or a boost rule.
public struct SensorSource: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Hottest sensor of a group (or of all compute groups when `group` is nil).
        case hottest
        /// One specific sensor by id (e.g. `smc:Tp09`).
        case sensor
    }

    public var kind: Kind
    public var group: SensorGroup?
    public var sensorID: String?

    public init(kind: Kind, group: SensorGroup? = nil, sensorID: String? = nil) {
        self.kind = kind
        self.group = group
        self.sensorID = sensorID
    }

    public static func hottest(_ group: SensorGroup?) -> SensorSource { SensorSource(kind: .hottest, group: group) }
    public static func sensor(_ id: String) -> SensorSource { SensorSource(kind: .sensor, sensorID: id) }
    public static let hottestCPU = hottest(.cpu)
    public static let hottestGPU = hottest(.gpu)
    public static let hottestAny = hottest(nil)

    public func temperature(in sensors: [SensorReading]) -> Double? {
        switch kind {
        case .sensor:
            guard let sensorID else { return nil }
            return sensors.first { $0.id == sensorID }?.celsius
        case .hottest:
            guard let group else { return sensors.hottest(in: SensorGroup.computeGroups)?.celsius }
            if let value = sensors.hottest(group)?.celsius { return value }
            // Some chips expose only SoC-level dies through HID: use them for "CPU".
            if group == .cpu { return sensors.hottest(.soc)?.celsius }
            return nil
        }
    }

    /// Compact textual form used by the CLI and pickers:
    /// `cpu`, `gpu`, `soc`, `any`, `sensor:<id>`.
    public var tag: String {
        switch kind {
        case .hottest: return group?.rawValue ?? "any"
        case .sensor: return "sensor:" + (sensorID ?? "")
        }
    }

    public init?(tag: String) {
        if tag == "any" { self = .hottestAny; return }
        if tag.hasPrefix("sensor:") {
            let id = String(tag.dropFirst("sensor:".count))
            guard !id.isEmpty else { return nil }
            self = .sensor(id)
            return
        }
        guard let group = SensorGroup(rawValue: tag) else { return nil }
        self = .hottest(group)
    }

    public var displayName: String {
        switch kind {
        case .hottest: return group.map { "\($0.displayName) más caliente" } ?? "Componente más caliente"
        case .sensor: return "Sensor \(sensorID ?? "?")"
        }
    }
}

// MARK: - Control mode

public struct ControlMode: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// macOS manages the fans (default, safest).
        case system
        /// All fans at their maximum speed.
        case max
        /// Fixed percentage of each fan's min→max range.
        case percent
        /// Fixed RPM (clamped to each fan's range).
        case rpm
        /// Temperature → speed curve.
        case curve
    }

    public var kind: Kind
    public var percent: Double?
    public var rpm: Int?
    public var curveName: String?

    public init(kind: Kind, percent: Double? = nil, rpm: Int? = nil, curveName: String? = nil) {
        self.kind = kind
        self.percent = percent
        self.rpm = rpm
        self.curveName = curveName
    }

    public static let system = ControlMode(kind: .system)
    public static let max = ControlMode(kind: .max)
    public static func percent(_ value: Double) -> ControlMode { ControlMode(kind: .percent, percent: value) }
    public static func rpm(_ value: Int) -> ControlMode { ControlMode(kind: .rpm, rpm: value) }
    public static func curve(_ name: String) -> ControlMode { ControlMode(kind: .curve, curveName: name) }

    public var summary: String {
        switch kind {
        case .system: return "Sistema (automático de macOS)"
        case .max: return "Máximo"
        case .percent: return "Manual \(Int((percent ?? 0).rounded())) %"
        case .rpm: return "Manual \(rpm ?? 0) RPM"
        case .curve: return "Curva «\(curveName ?? "?")»"
        }
    }
}

// MARK: - Curves

public struct CurvePoint: Codable, Hashable, Sendable {
    public var tempC: Double
    public var percent: Double

    public init(_ tempC: Double, _ percent: Double) {
        self.tempC = tempC
        self.percent = percent
    }
}

public struct FanCurve: Codable, Hashable, Identifiable, Sendable {
    public var name: String
    public var displayName: String
    public var source: SensorSource
    public var points: [CurvePoint]
    /// Temperature must drop this much before the curve follows it down (prevents fan "hunting").
    public var hysteresisC: Double
    /// Maximum speed change per second when speeding up / slowing down.
    public var rampUpPercentPerSecond: Double
    public var rampDownPercentPerSecond: Double

    public var id: String { name }

    public init(name: String, displayName: String? = nil, source: SensorSource = .hottestCPU, points: [CurvePoint],
                hysteresisC: Double = 3, rampUpPercentPerSecond: Double = 25, rampDownPercentPerSecond: Double = 5) {
        self.name = name
        self.displayName = displayName ?? name
        self.source = source
        self.points = points
        self.hysteresisC = hysteresisC
        self.rampUpPercentPerSecond = rampUpPercentPerSecond
        self.rampDownPercentPerSecond = rampDownPercentPerSecond
    }

    enum CodingKeys: String, CodingKey {
        case name, displayName, source, points, hysteresisC, rampUpPercentPerSecond, rampDownPercentPerSecond
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? name
        source = try c.decodeIfPresent(SensorSource.self, forKey: .source) ?? .hottestCPU
        points = try c.decode([CurvePoint].self, forKey: .points)
        hysteresisC = try c.decodeIfPresent(Double.self, forKey: .hysteresisC) ?? 3
        rampUpPercentPerSecond = try c.decodeIfPresent(Double.self, forKey: .rampUpPercentPerSecond) ?? 25
        rampDownPercentPerSecond = try c.decodeIfPresent(Double.self, forKey: .rampDownPercentPerSecond) ?? 5
    }

    /// Linear interpolation between points; flat outside the defined range.
    public func percent(at temperature: Double) -> Double {
        let sorted = points.sorted { $0.tempC < $1.tempC }
        guard let first = sorted.first, let last = sorted.last else { return 0 }
        if temperature <= first.tempC { return first.percent }
        if temperature >= last.tempC { return last.percent }
        for (a, b) in zip(sorted, sorted.dropFirst()) where temperature >= a.tempC && temperature <= b.tempC {
            let span = b.tempC - a.tempC
            guard span > 0 else { return b.percent }
            return a.percent + (b.percent - a.percent) * (temperature - a.tempC) / span
        }
        return last.percent
    }

    public func validate() throws {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { throw BrisaError("La curva necesita un nombre.") }
        guard points.count >= 2 else { throw BrisaError("La curva «\(name)» necesita al menos 2 puntos.") }
        let sorted = points.sorted { $0.tempC < $1.tempC }
        for p in sorted {
            guard (0...130).contains(p.tempC) else { throw BrisaError("Temperatura fuera de rango en «\(name)»: \(p.tempC) °C") }
            guard (0...100).contains(p.percent) else { throw BrisaError("Porcentaje fuera de rango en «\(name)»: \(p.percent) %") }
        }
        for (a, b) in zip(sorted, sorted.dropFirst()) where a.tempC == b.tempC {
            throw BrisaError("La curva «\(name)» tiene dos puntos a \(a.tempC) °C.")
        }
        guard (0...20).contains(hysteresisC) else { throw BrisaError("Histéresis fuera de rango (0–20 °C).") }
        guard rampUpPercentPerSecond > 0, rampDownPercentPerSecond > 0 else { throw BrisaError("Las rampas deben ser > 0.") }
    }

    public static let presets: [FanCurve] = [
        FanCurve(name: "silencioso", displayName: "Silencioso",
                 points: [CurvePoint(55, 0), CurvePoint(70, 15), CurvePoint(80, 40), CurvePoint(90, 75), CurvePoint(96, 100)],
                 hysteresisC: 4, rampUpPercentPerSecond: 15, rampDownPercentPerSecond: 3),
        FanCurve(name: "equilibrado", displayName: "Equilibrado",
                 points: [CurvePoint(45, 0), CurvePoint(60, 25), CurvePoint(75, 55), CurvePoint(85, 85), CurvePoint(92, 100)]),
        FanCurve(name: "rendimiento", displayName: "Rendimiento",
                 points: [CurvePoint(40, 20), CurvePoint(55, 45), CurvePoint(70, 75), CurvePoint(80, 100)],
                 hysteresisC: 2, rampUpPercentPerSecond: 40, rampDownPercentPerSecond: 8),
    ]
}

// MARK: - Auto Boost

/// "When <source> reaches <trigger> °C, run the fans at least at <percent> % until it drops to <release> °C."
public struct BoostRule: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var enabled: Bool
    public var source: SensorSource
    public var triggerC: Double
    public var releaseC: Double
    public var percent: Double

    public init(id: String = UUID().uuidString, name: String, enabled: Bool = true, source: SensorSource = .hottestCPU,
                triggerC: Double, releaseC: Double? = nil, percent: Double = 100) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.source = source
        self.triggerC = triggerC
        self.releaseC = releaseC ?? (triggerC - 8)
        self.percent = percent
    }

    enum CodingKeys: String, CodingKey { case id, name, enabled, source, triggerC, releaseC, percent }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? name
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        source = try c.decodeIfPresent(SensorSource.self, forKey: .source) ?? .hottestCPU
        triggerC = try c.decode(Double.self, forKey: .triggerC)
        releaseC = try c.decodeIfPresent(Double.self, forKey: .releaseC) ?? (triggerC - 8)
        percent = try c.decodeIfPresent(Double.self, forKey: .percent) ?? 100
    }

    public func validate() throws {
        guard (30...125).contains(triggerC) else { throw BrisaError("Regla «\(name)»: el disparo debe estar entre 30 y 125 °C.") }
        guard releaseC < triggerC else { throw BrisaError("Regla «\(name)»: la temperatura de liberación debe ser menor que la de disparo.") }
        guard (0...100).contains(percent) else { throw BrisaError("Regla «\(name)»: porcentaje fuera de rango.") }
    }

    public static let defaults: [BoostRule] = [
        BoostRule(id: "cpu-caliente", name: "CPU caliente", enabled: false, source: .hottestCPU,
                  triggerC: 88, releaseC: 78, percent: 100),
        BoostRule(id: "ssd-caliente", name: "SSD caliente", enabled: false, source: .hottest(.storage),
                  triggerC: 70, releaseC: 62, percent: 60),
    ]
}

// MARK: - Safety

public struct SafetySettings: Codable, Hashable, Sendable {
    /// Above this temperature every fan goes to maximum, whatever the mode.
    public var criticalC: Double
    /// Emergency ends once the temperature is `criticalC - recoveryMarginC` or lower.
    public var recoveryMarginC: Double
    public var emergencyMaxEnabled: Bool

    public init(criticalC: Double = 100, recoveryMarginC: Double = 8, emergencyMaxEnabled: Bool = true) {
        self.criticalC = criticalC
        self.recoveryMarginC = recoveryMarginC
        self.emergencyMaxEnabled = emergencyMaxEnabled
    }

    enum CodingKeys: String, CodingKey { case criticalC, recoveryMarginC, emergencyMaxEnabled }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        criticalC = try c.decodeIfPresent(Double.self, forKey: .criticalC) ?? 100
        recoveryMarginC = try c.decodeIfPresent(Double.self, forKey: .recoveryMarginC) ?? 8
        emergencyMaxEnabled = try c.decodeIfPresent(Bool.self, forKey: .emergencyMaxEnabled) ?? true
    }
}

// MARK: - Config

public struct BrisaConfig: Codable, Hashable, Sendable {
    public var version: Int
    public var mode: ControlMode
    public var curves: [FanCurve]
    public var boostRules: [BoostRule]
    public var safety: SafetySettings
    public var pollIntervalSeconds: Double

    public init(version: Int = 1, mode: ControlMode = .system, curves: [FanCurve] = FanCurve.presets,
                boostRules: [BoostRule] = BoostRule.defaults, safety: SafetySettings = SafetySettings(),
                pollIntervalSeconds: Double = 2) {
        self.version = version
        self.mode = mode
        self.curves = curves
        self.boostRules = boostRules
        self.safety = safety
        self.pollIntervalSeconds = pollIntervalSeconds
    }

    public static let `default` = BrisaConfig()

    enum CodingKeys: String, CodingKey { case version, mode, curves, boostRules, safety, pollIntervalSeconds }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        mode = try c.decodeIfPresent(ControlMode.self, forKey: .mode) ?? .system
        curves = try c.decodeIfPresent([FanCurve].self, forKey: .curves) ?? FanCurve.presets
        boostRules = try c.decodeIfPresent([BoostRule].self, forKey: .boostRules) ?? BoostRule.defaults
        safety = try c.decodeIfPresent(SafetySettings.self, forKey: .safety) ?? SafetySettings()
        pollIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .pollIntervalSeconds) ?? 2
    }

    public func curve(named name: String?) -> FanCurve? {
        guard let name else { return nil }
        return curves.first { $0.name == name }
    }

    public func validate() throws {
        guard (0.5...30).contains(pollIntervalSeconds) else { throw BrisaError("El intervalo debe estar entre 0,5 y 30 s.") }
        var names = Set<String>()
        for curve in curves {
            try curve.validate()
            guard names.insert(curve.name).inserted else { throw BrisaError("Hay dos curvas llamadas «\(curve.name)».") }
        }
        var ids = Set<String>()
        for rule in boostRules {
            try rule.validate()
            guard ids.insert(rule.id).inserted else { throw BrisaError("Hay dos reglas con id «\(rule.id)».") }
        }
        try validate(mode: mode)
        guard (60...120).contains(safety.criticalC) else { throw BrisaError("La temperatura crítica debe estar entre 60 y 120 °C.") }
        guard (1...30).contains(safety.recoveryMarginC) else { throw BrisaError("El margen de recuperación debe estar entre 1 y 30 °C.") }
    }

    public func validate(mode: ControlMode) throws {
        switch mode.kind {
        case .system, .max: break
        case .percent:
            guard let p = mode.percent, (0...100).contains(p) else { throw BrisaError("El porcentaje debe estar entre 0 y 100.") }
        case .rpm:
            guard let r = mode.rpm, (0...20000).contains(r) else { throw BrisaError("RPM fuera de rango.") }
        case .curve:
            guard curve(named: mode.curveName) != nil else {
                throw BrisaError("No existe la curva «\(mode.curveName ?? "")».")
            }
        }
    }
}
