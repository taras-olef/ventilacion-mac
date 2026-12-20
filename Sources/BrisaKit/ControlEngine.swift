import Foundation

/// What the daemon should do with one fan.
public enum FanCommand: Equatable, Hashable, Sendable {
    /// Hand the fan back to macOS.
    case system
    /// Hold the fan at this RPM.
    case rpm(Int)
}

public struct EngineDecision: Equatable, Sendable {
    public var commands: [Int: FanCommand]
    public var activeBoosts: [String]
    public var emergency: Bool
    public var curvePercent: Double?
    public var notes: [String]
}

/// Pure, deterministic control logic. Given the sensors, the fans and the
/// configuration it decides what every fan should do. It keeps a little state
/// (hysteresis, ramping, latched boost rules, emergency latch) between calls.
///
/// Priority: emergency (max) ≥ boost rules ≥ base mode; the highest RPM wins.
/// Anything that cannot be decided safely falls back to `.system`.
public struct ControlEngine: Sendable {
    public private(set) var activeBoostIDs: Set<String> = []
    public private(set) var emergency = false
    private var curveName: String?
    private var curveEffectiveTemp: Double?
    private var curveOutput: Double?

    public init() {}

    public mutating func reset() {
        activeBoostIDs = []
        emergency = false
        curveName = nil
        curveEffectiveTemp = nil
        curveOutput = nil
    }

    public mutating func decide(config: BrisaConfig, sensors: [SensorReading], fans: [FanInfo], dt: Double) -> EngineDecision {
        let dt = min(max(dt, 0), 10)
        var notes: [String] = []

        // 1. Emergency latch.
        let hottest = SensorSource.hottestAny.temperature(in: sensors)
        if config.safety.emergencyMaxEnabled, let t = hottest {
            if t >= config.safety.criticalC {
                if !emergency { notes.append(String(format: "Emergencia: %.0f °C ≥ %.0f °C → máximo", t, config.safety.criticalC)) }
                emergency = true
            } else if emergency && t <= config.safety.criticalC - config.safety.recoveryMarginC {
                emergency = false
            }
        } else {
            emergency = false
        }

        // 2. Base mode.
        var basePercent: Double?
        var baseRPM: Int?
        switch config.mode.kind {
        case .system:
            resetCurve()
        case .max:
            resetCurve()
            basePercent = 100
        case .percent:
            resetCurve()
            basePercent = min(max(config.mode.percent ?? 50, 0), 100)
        case .rpm:
            resetCurve()
            baseRPM = config.mode.rpm
        case .curve:
            if let curve = config.curve(named: config.mode.curveName),
               let t = curve.source.temperature(in: sensors) {
                basePercent = evaluate(curve: curve, temperature: t, dt: dt)
            } else {
                resetCurve()
                notes.append("Sin lectura para la curva → control del sistema")
            }
        }

        // 3. Auto Boost rules (latched with hysteresis).
        var boostPercent: Double?
        var nowActive = Set<String>()
        for rule in config.boostRules where rule.enabled {
            guard let t = rule.source.temperature(in: sensors) else { continue }
            let wasActive = activeBoostIDs.contains(rule.id)
            let active = wasActive ? t > rule.releaseC : t >= rule.triggerC
            if active {
                nowActive.insert(rule.id)
                boostPercent = max(boostPercent ?? 0, rule.percent)
            }
        }
        activeBoostIDs = nowActive

        // 4. Per-fan commands: highest request wins, nothing → system.
        var commands: [Int: FanCommand] = [:]
        for fan in fans {
            guard fan.maxRPM > 0 else {
                commands[fan.index] = .system
                continue
            }
            var candidates: [Int] = []
            if let p = basePercent { candidates.append(fan.rpm(forPercent: p)) }
            if let r = baseRPM { candidates.append(fan.clampRPM(r)) }
            if let p = boostPercent { candidates.append(fan.rpm(forPercent: p)) }
            if emergency { candidates.append(Int(fan.maxRPM.rounded())) }
            commands[fan.index] = candidates.max().map { .rpm($0) } ?? .system
        }

        return EngineDecision(
            commands: commands,
            activeBoosts: config.boostRules.filter { nowActive.contains($0.id) }.map(\.id),
            emergency: emergency,
            curvePercent: config.mode.kind == .curve ? curveOutput : nil,
            notes: notes
        )
    }

    private mutating func resetCurve() {
        curveName = nil
        curveEffectiveTemp = nil
        curveOutput = nil
    }

    private mutating func evaluate(curve: FanCurve, temperature t: Double, dt: Double) -> Double {
        if curveName != curve.name {
            resetCurve()
            curveName = curve.name
        }
        // Hysteresis: follow rises immediately, follow drops only beyond the band.
        var effective = curveEffectiveTemp ?? t
        if t >= effective {
            effective = t
        } else if effective - t > curve.hysteresisC {
            effective = t + curve.hysteresisC
        }
        curveEffectiveTemp = effective

        let target = curve.percent(at: effective)
        guard let previous = curveOutput else {
            curveOutput = target
            return target
        }
        let output: Double
        if target > previous {
            output = min(target, previous + curve.rampUpPercentPerSecond * dt)
        } else {
            output = max(target, previous - curve.rampDownPercentPerSecond * dt)
        }
        curveOutput = output
        return output
    }
}

/// Detects fans that should spin but do not (TG Pro-style fan diagnostics).
public struct FanHealthMonitor: Sendable {
    public var stallGraceSeconds: TimeInterval = 15
    public var lowGraceSeconds: TimeInterval = 30
    private var stalledSince: [Int: Date] = [:]
    private var lowSince: [Int: Date] = [:]

    public init() {}

    public mutating func reset() {
        stalledSince = [:]
        lowSince = [:]
    }

    public mutating func update(fans: [FanInfo], now: Date) -> [FanAlert] {
        var alerts: [FanAlert] = []
        for fan in fans {
            let expectsSpin = fan.targetRPM >= 500
            let stalled = expectsSpin && fan.actualRPM < 100
            let low = !stalled && fan.manual && expectsSpin && fan.actualRPM < fan.targetRPM * 0.5

            if stalled {
                let since = stalledSince[fan.index] ?? now
                stalledSince[fan.index] = since
                if now.timeIntervalSince(since) >= stallGraceSeconds {
                    alerts.append(FanAlert(fan: fan.index, kind: .stalled, since: since))
                }
            } else {
                stalledSince[fan.index] = nil
            }

            if low {
                let since = lowSince[fan.index] ?? now
                lowSince[fan.index] = since
                if now.timeIntervalSince(since) >= lowGraceSeconds {
                    alerts.append(FanAlert(fan: fan.index, kind: .belowTarget, since: since))
                }
            } else {
                lowSince[fan.index] = nil
            }
        }
        return alerts
    }
}
