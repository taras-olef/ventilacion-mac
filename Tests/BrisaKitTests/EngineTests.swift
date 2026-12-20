import XCTest
@testable import BrisaKit

final class EngineTests: XCTestCase {
    let fans = [
        FanInfo(index: 0, actualRPM: 0, minRPM: 1000, maxRPM: 5000, targetRPM: 0, manual: false),
        FanInfo(index: 1, actualRPM: 0, minRPM: 1200, maxRPM: 6000, targetRPM: 0, manual: false),
    ]

    func cpu(_ t: Double) -> [SensorReading] {
        [SensorReading(id: "smc:Tp01", name: "CPU", group: .cpu, celsius: t, origin: .smc),
         SensorReading(id: "smc:Tg01", name: "GPU", group: .gpu, celsius: t - 10, origin: .smc),
         SensorReading(id: "smc:TB0T", name: "Batt", group: .battery, celsius: 30, origin: .smc)]
    }

    func config(_ mode: ControlMode, boost: [BoostRule] = []) -> BrisaConfig {
        BrisaConfig(mode: mode, boostRules: boost)
    }

    func testSystemModeReleasesFans() {
        var engine = ControlEngine()
        let d = engine.decide(config: config(.system), sensors: cpu(60), fans: fans, dt: 2)
        XCTAssertEqual(d.commands, [0: .system, 1: .system])
    }

    func testMaxMode() {
        var engine = ControlEngine()
        let d = engine.decide(config: config(.max), sensors: cpu(60), fans: fans, dt: 2)
        XCTAssertEqual(d.commands, [0: .rpm(5000), 1: .rpm(6000)])
    }

    func testPercentMapsToEachFanRange() {
        var engine = ControlEngine()
        let d = engine.decide(config: config(.percent(50)), sensors: cpu(60), fans: fans, dt: 2)
        XCTAssertEqual(d.commands, [0: .rpm(3000), 1: .rpm(3600)])
    }

    func testFixedRPMIsClampedToFanRange() {
        var engine = ControlEngine()
        let d = engine.decide(config: config(.rpm(5500)), sensors: cpu(60), fans: fans, dt: 2)
        XCTAssertEqual(d.commands, [0: .rpm(5000), 1: .rpm(5500)])
        let low = engine.decide(config: config(.rpm(100)), sensors: cpu(60), fans: fans, dt: 2)
        XCTAssertEqual(low.commands, [0: .rpm(1000), 1: .rpm(1200)])
    }

    func testFanWithoutRangeIsLeftToSystem() {
        var engine = ControlEngine()
        let broken = [FanInfo(index: 0, actualRPM: 0, minRPM: 0, maxRPM: 0, targetRPM: 0, manual: false)]
        let d = engine.decide(config: config(.max), sensors: cpu(60), fans: broken, dt: 2)
        XCTAssertEqual(d.commands, [0: .system])
    }

    func testCurveInterpolation() {
        let curve = FanCurve(name: "c", points: [CurvePoint(40, 0), CurvePoint(80, 100)])
        XCTAssertEqual(curve.percent(at: 30), 0)
        XCTAssertEqual(curve.percent(at: 60), 50)
        XCTAssertEqual(curve.percent(at: 90), 100)
        let unsorted = FanCurve(name: "u", points: [CurvePoint(80, 100), CurvePoint(40, 0)])
        XCTAssertEqual(unsorted.percent(at: 60), 50)
    }

    func testCurveRampsAndHysteresis() {
        let curve = FanCurve(name: "t", points: [CurvePoint(40, 0), CurvePoint(80, 100)],
                             hysteresisC: 5, rampUpPercentPerSecond: 10, rampDownPercentPerSecond: 5)
        let cfg = BrisaConfig(mode: .curve("t"), curves: [curve], boostRules: [])
        var engine = ControlEngine()

        // First sample: jump straight to the curve value (50 % at 60 °C).
        var d = engine.decide(config: cfg, sensors: cpu(60), fans: fans, dt: 2)
        XCTAssertEqual(d.curvePercent ?? -1, 50, accuracy: 0.001)

        // Temperature jumps to 80 °C → target 100 %, but ramp-up is 10 %/s * 2 s.
        d = engine.decide(config: cfg, sensors: cpu(80), fans: fans, dt: 2)
        XCTAssertEqual(d.curvePercent ?? -1, 70, accuracy: 0.001)

        // Small drop within hysteresis (80 → 77): target stays at 100 %, keeps ramping up.
        d = engine.decide(config: cfg, sensors: cpu(77), fans: fans, dt: 2)
        XCTAssertEqual(d.curvePercent ?? -1, 90, accuracy: 0.001)

        // Big drop (→ 50 °C): effective temp 55 °C → 37.5 %, ramp-down 5 %/s * 2 s.
        d = engine.decide(config: cfg, sensors: cpu(50), fans: fans, dt: 2)
        XCTAssertEqual(d.curvePercent ?? -1, 80, accuracy: 0.001)
    }

    func testCurveWithoutSensorFallsBackToSystem() {
        let cfg = BrisaConfig(mode: .curve("equilibrado"))
        var engine = ControlEngine()
        let d = engine.decide(config: cfg, sensors: [], fans: fans, dt: 2)
        XCTAssertEqual(d.commands, [0: .system, 1: .system])
        XCTAssertFalse(d.notes.isEmpty)
    }

    func testBoostLatchesWithHysteresis() {
        let rule = BoostRule(id: "b", name: "b", source: .hottestCPU, triggerC: 85, releaseC: 75, percent: 100)
        let cfg = config(.system, boost: [rule])
        var engine = ControlEngine()

        XCTAssertEqual(engine.decide(config: cfg, sensors: cpu(84), fans: fans, dt: 2).commands[0], .system)
        XCTAssertEqual(engine.decide(config: cfg, sensors: cpu(85), fans: fans, dt: 2).commands[0], .rpm(5000))
        // Stays on between release and trigger.
        let mid = engine.decide(config: cfg, sensors: cpu(80), fans: fans, dt: 2)
        XCTAssertEqual(mid.commands[0], .rpm(5000))
        XCTAssertEqual(mid.activeBoosts, ["b"])
        // Releases at/below release temperature.
        XCTAssertEqual(engine.decide(config: cfg, sensors: cpu(75), fans: fans, dt: 2).commands[0], .system)
    }

    func testDisabledBoostIsIgnored() {
        let rule = BoostRule(id: "b", name: "b", enabled: false, triggerC: 50, percent: 100)
        var engine = ControlEngine()
        let d = engine.decide(config: config(.system, boost: [rule]), sensors: cpu(90), fans: fans, dt: 2)
        XCTAssertEqual(d.commands[0], .system)
    }

    func testHighestRequestWins() {
        let rule = BoostRule(id: "b", name: "b", triggerC: 70, percent: 75)
        var engine = ControlEngine()
        // Base 25 % vs boost 75 % → boost wins.
        let d = engine.decide(config: config(.percent(25), boost: [rule]), sensors: cpu(80), fans: fans, dt: 2)
        XCTAssertEqual(d.commands[0], .rpm(4000))
    }

    func testEmergencyOverridesEverythingAndLatches() {
        var cfg = config(.percent(0))
        cfg.safety = SafetySettings(criticalC: 95, recoveryMarginC: 8)
        var engine = ControlEngine()

        var d = engine.decide(config: cfg, sensors: cpu(96), fans: fans, dt: 2)
        XCTAssertTrue(d.emergency)
        XCTAssertEqual(d.commands, [0: .rpm(5000), 1: .rpm(6000)])

        d = engine.decide(config: cfg, sensors: cpu(90), fans: fans, dt: 2)
        XCTAssertTrue(d.emergency, "stays latched until below critical - margin")

        d = engine.decide(config: cfg, sensors: cpu(87), fans: fans, dt: 2)
        XCTAssertFalse(d.emergency)
        XCTAssertEqual(d.commands[0], .rpm(1000))
    }

    func testEmergencyCanBeDisabled() {
        var cfg = config(.system)
        cfg.safety.emergencyMaxEnabled = false
        var engine = ControlEngine()
        let d = engine.decide(config: cfg, sensors: cpu(110), fans: fans, dt: 2)
        XCTAssertFalse(d.emergency)
        XCTAssertEqual(d.commands[0], .system)
    }

    func testBatteryDoesNotCountAsHottestComponent() {
        let sensors = [SensorReading(id: "b", name: "Batt", group: .battery, celsius: 99, origin: .smc)]
        XCTAssertNil(SensorSource.hottestAny.temperature(in: sensors))
    }

    func testCPUFallsBackToSoCSensors() {
        let sensors = [SensorReading(id: "hid:PMU tdie1", name: "die", group: .soc, celsius: 70, origin: .hid)]
        XCTAssertEqual(SensorSource.hottestCPU.temperature(in: sensors), 70)
    }
}

final class FanHealthTests: XCTestCase {
    func testStallDetectedAfterGracePeriod() {
        var monitor = FanHealthMonitor()
        let fan = FanInfo(index: 0, actualRPM: 0, minRPM: 1000, maxRPM: 5000, targetRPM: 3000, manual: true)
        let t0 = Date(timeIntervalSince1970: 1000)
        XCTAssertTrue(monitor.update(fans: [fan], now: t0).isEmpty)
        XCTAssertTrue(monitor.update(fans: [fan], now: t0.addingTimeInterval(10)).isEmpty)
        let alerts = monitor.update(fans: [fan], now: t0.addingTimeInterval(16))
        XCTAssertEqual(alerts.map(\.kind), [.stalled])
    }

    func testIdleFanWithZeroTargetIsHealthy() {
        var monitor = FanHealthMonitor()
        let fan = FanInfo(index: 0, actualRPM: 0, minRPM: 1000, maxRPM: 5000, targetRPM: 0, manual: false)
        let t0 = Date()
        _ = monitor.update(fans: [fan], now: t0)
        XCTAssertTrue(monitor.update(fans: [fan], now: t0.addingTimeInterval(100)).isEmpty)
    }

    func testRecoveryClearsAlert() {
        var monitor = FanHealthMonitor()
        var fan = FanInfo(index: 0, actualRPM: 0, minRPM: 1000, maxRPM: 5000, targetRPM: 3000, manual: true)
        let t0 = Date()
        _ = monitor.update(fans: [fan], now: t0)
        XCTAssertFalse(monitor.update(fans: [fan], now: t0.addingTimeInterval(20)).isEmpty)
        fan.actualRPM = 2950
        XCTAssertTrue(monitor.update(fans: [fan], now: t0.addingTimeInterval(22)).isEmpty)
    }
}

final class ConfigTests: XCTestCase {
    func testDefaultConfigIsValid() throws {
        try BrisaConfig.default.validate()
    }

    func testMissingFieldsUseDefaults() throws {
        let json = #"{"mode":{"kind":"max"}}"#.data(using: .utf8)!
        let config = try IPCCodec.makeDecoder().decode(BrisaConfig.self, from: json)
        XCTAssertEqual(config.mode, .max)
        XCTAssertEqual(config.curves, FanCurve.presets)
        XCTAssertEqual(config.pollIntervalSeconds, 2)
    }

    func testRejectsUnknownCurveInMode() {
        let config = BrisaConfig(mode: .curve("nope"))
        XCTAssertThrowsError(try config.validate())
    }

    func testRejectsBadCurves() {
        var config = BrisaConfig.default
        config.curves.append(FanCurve(name: "x", points: [CurvePoint(50, 10)]))
        XCTAssertThrowsError(try config.validate())
        config.curves[config.curves.count - 1].points = [CurvePoint(50, 10), CurvePoint(50, 20)]
        XCTAssertThrowsError(try config.validate())
        config.curves[config.curves.count - 1].points = [CurvePoint(50, 10), CurvePoint(60, 120)]
        XCTAssertThrowsError(try config.validate())
    }

    func testRejectsBadBoostRule() {
        var config = BrisaConfig.default
        config.boostRules = [BoostRule(name: "x", triggerC: 70, releaseC: 80)]
        XCTAssertThrowsError(try config.validate())
    }

    func testSensorSourceTags() {
        XCTAssertEqual(SensorSource(tag: "cpu"), .hottestCPU)
        XCTAssertEqual(SensorSource(tag: "any"), .hottestAny)
        XCTAssertEqual(SensorSource(tag: "sensor:smc:Tp09"), .sensor("smc:Tp09"))
        XCTAssertNil(SensorSource(tag: "nope"))
        for source in [SensorSource.hottestGPU, .hottestAny, .sensor("hid:PMU tdie1")] {
            XCTAssertEqual(SensorSource(tag: source.tag), source)
        }
    }

    func testIPCRoundTrip() throws {
        let status = DaemonStatus(sensors: [SensorReading(id: "smc:Tp01", name: "CPU", group: .cpu, celsius: 55, origin: .smc)],
                                  fans: [FanInfo(index: 0, actualRPM: 2000, minRPM: 1000, maxRPM: 5000, targetRPM: 2000, manual: true)],
                                  mode: .curve("equilibrado"))
        let response = IPCResponse(ok: true, status: status, config: .default)
        let line = try IPCCodec.encodeLine(response)
        XCTAssertEqual(line.last, 0x0A)
        let decoded = try IPCCodec.makeDecoder().decode(IPCResponse.self, from: line.dropLast())
        XCTAssertEqual(decoded.status?.fans, status.fans)
        XCTAssertEqual(decoded.status?.mode, .curve("equilibrado"))
        XCTAssertEqual(decoded.config, .default)
    }

    func testAuthorizationMatrix() {
        XCTAssertFalse(IPCCommand.status.requiresAuthorization)
        XCTAssertFalse(IPCCommand.getConfig.requiresAuthorization)
        XCTAssertTrue(IPCCommand.setMode.requiresAuthorization)
        XCTAssertTrue(IPCCommand.setConfig.requiresAuthorization)
        XCTAssertTrue(IPCCommand.releaseAll.requiresAuthorization)
    }
}
