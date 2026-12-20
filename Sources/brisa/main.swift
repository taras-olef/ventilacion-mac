import Foundation
import BrisaKit
import BrisaHardware

setvbuf(stdout, nil, _IOLBF, 0)

// MARK: - Argument helpers

var args = Array(CommandLine.arguments.dropFirst())
let wantsJSON = args.contains("--json")
args.removeAll { $0 == "--json" }

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let value = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return value
}

func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("brisa: \(message)\n".utf8))
    exit(code)
}

func printJSON<T: Encodable>(_ value: T) {
    guard let data = try? IPCCodec.makeEncoder(pretty: true).encode(value) else { return }
    print(String(decoding: data, as: UTF8.self))
}

func pad(_ s: String, _ width: Int) -> String {
    s.count >= width ? s : s + String(repeating: " ", count: width - s.count)
}

func lpad(_ s: String, _ width: Int) -> String {
    s.count >= width ? s : String(repeating: " ", count: width - s.count) + s
}

func deg(_ v: Double?) -> String { v.map { String(format: "%.1f°C", $0) } ?? "—" }

// MARK: - Data access

/// Created on first use: discovering sensors enumerates every SMC key.
enum Local {
    static let monitor = LocalMonitor()
}

func currentStatus() -> DaemonStatus {
    if let response = try? DaemonClient.send(IPCRequest(command: .status), timeoutSeconds: 5),
       response.ok, let status = response.status {
        return status
    }
    return Local.monitor.snapshot()
}

func daemonOrFail() {
    guard DaemonClient.isRunning else {
        fail("""
        brisad is not running. Fan control needs the privileged daemon.
          Install it with:  sudo ./scripts/install-helper.sh <dir with brisad+brisa>
          or from the app:  Brisa → Ajustes → Helper → Instalar
        """)
    }
}

func sendMode(_ mode: ControlMode) {
    daemonOrFail()
    do {
        let response = try DaemonClient.call(IPCRequest(command: .setMode, mode: mode))
        print("Mode: \(mode.summary)")
        if let error = response.status?.controlError { print("⚠️  \(error)") }
    } catch {
        fail("\(error)")
    }
}

func fetchConfig() -> BrisaConfig {
    daemonOrFail()
    do {
        guard let config = try DaemonClient.call(IPCRequest(command: .getConfig)).config else { fail("no config returned") }
        return config
    } catch { fail("\(error)") }
}

func pushConfig(_ config: BrisaConfig) {
    do {
        try config.validate()
        _ = try DaemonClient.call(IPCRequest(command: .setConfig, config: config))
    } catch { fail("\(error)") }
}

// MARK: - Printing

func printFans(_ fans: [FanInfo]) {
    if fans.isEmpty {
        print("No fans reported by the SMC (fanless Mac?).")
        return
    }
    print("\(pad("FAN", 6))\(lpad("ACTUAL", 9))\(lpad("TARGET", 9))\(lpad("MIN", 8))\(lpad("MAX", 8))  MODE")
    for fan in fans {
        print("\(pad("#\(fan.index)", 6))"
              + lpad(String(format: "%.0f", fan.actualRPM), 9)
              + lpad(String(format: "%.0f", fan.targetRPM), 9)
              + lpad(String(format: "%.0f", fan.minRPM), 8)
              + lpad(String(format: "%.0f", fan.maxRPM), 8)
              + "  " + (fan.manual ? "manual" : "system"))
    }
}

func printSensors(_ sensors: [SensorReading], all: Bool) {
    for group in SensorGroup.allCases {
        let items = sensors.filter { $0.group == group }
        guard !items.isEmpty else { continue }
        let hottest = items.max { $0.celsius < $1.celsius }!
        print("\(group.displayName) — max \(deg(hottest.celsius)) (\(items.count) sensors)")
        if all {
            for s in items {
                print("    \(pad(s.name, 34)) \(lpad(deg(s.celsius), 8))   \(s.id)")
            }
        }
    }
}

func printBattery(_ battery: BatteryInfo?) {
    guard let b = battery else {
        print("Battery: none")
        return
    }
    var parts: [String] = []
    if let c = b.chargePercent { parts.append(String(format: "%.0f%%", c)) }
    if let h = b.healthPercent { parts.append(String(format: "health %.0f%%", h)) }
    if let cycles = b.cycleCount {
        parts.append("\(cycles)" + (b.designCycleCount.map { "/\($0)" } ?? "") + " cycles")
    }
    if let t = b.temperatureC { parts.append(deg(t)) }
    parts.append(b.isCharging ? "charging" : (b.externalPower ? "on AC" : "on battery"))
    print("Battery: " + parts.joined(separator: " · ") + ""
          + (b.condition == nil ? "" : " — condition: \(b.conditionDescription)"))
}

func printStatus(_ status: DaemonStatus) {
    print("Brisa \(BrisaVersion.current) — \(SystemInfo.cpuBrand()) (\(SystemInfo.modelIdentifier()))")
    print("Daemon: " + (status.fromDaemon ? "running" : "not running (read-only)"))
    if status.fromDaemon {
        print("Mode:   \(status.mode.summary)" + (status.curvePercent.map { String(format: " → %.0f%%", $0) } ?? ""))
        if !status.activeBoosts.isEmpty { print("Boost:  active (\(status.activeBoosts.joined(separator: ", ")))") }
        if status.emergency { print("‼️  EMERGENCY: critical temperature, fans at maximum") }
        if let error = status.controlError { print("⚠️  \(error)") }
    }
    print("Thermal pressure: \(ThermalStateName.describe(status.thermalState))")
    print("CPU \(deg(status.hottestCPU?.celsius)) · GPU \(deg(status.hottestGPU?.celsius)) · hottest \(deg(status.hottestOverall?.celsius))")
    print("")
    printFans(status.fans)
    for alert in status.fanAlerts { print("⚠️  \(alert.message)") }
    print("")
    printSensors(status.sensors, all: false)
    print("")
    printBattery(status.battery)
}

// MARK: - Commands

let usage = """
brisa — fan control and thermal monitor for Apple Silicon Macs

STATUS
  brisa [status]                 summary: mode, temperatures, fans, battery
  brisa sensors                  every temperature sensor
  brisa fans                     fan speeds
  brisa battery                  battery health
  brisa watch [--interval 2]     live view (Ctrl+C to quit)
  brisa log [--interval 5] [--out file.csv] [--duration 600]

CONTROL (needs the brisad daemon)
  brisa auto                     give the fans back to macOS
  brisa max                      all fans at maximum
  brisa set <percent>%           fixed speed, e.g. brisa set 60%
  brisa set <rpm>                fixed RPM, e.g. brisa set 3500
  brisa curve <name>             follow a temperature curve
  brisa curves                   list curves
  brisa curve-edit <name> <temp:pct,...> [--source cpu|gpu|soc|any|sensor:<id>]
  brisa curve-delete <name>
  brisa boost list
  brisa boost add <name> --trigger 85 [--release 75] [--percent 100] [--source cpu]
  brisa boost enable|disable|remove <id>
  brisa critical <°C>            emergency temperature (fans to max), default 100

TOOLS
  brisa diag [--shutdowns]       diagnostics report (fans, sensors, battery, shutdown causes)
  brisa probe                    test whether fan control works on this Mac
  brisa debug keys [prefix]      dump raw SMC keys (great for hardware reports)
  brisa debug fans               raw fan keys
  brisa config [show|export <file>|import <file>]
  brisa version

Add --json to status/sensors/fans/battery for machine-readable output.
"""

let command = args.first ?? "status"
if !args.isEmpty { args.removeFirst() }

switch command {
case "status":
    let status = currentStatus()
    if wantsJSON { printJSON(status) } else { printStatus(status) }

case "sensors":
    let status = currentStatus()
    if wantsJSON { printJSON(status.sensors) } else { printSensors(status.sensors, all: true) }

case "fans":
    let status = currentStatus()
    if wantsJSON { printJSON(status.fans) } else { printFans(status.fans) }

case "battery":
    let battery = BatteryReader.read()
    if wantsJSON { printJSON(battery) } else { printBattery(battery) }

case "watch":
    let interval = Double(option("--interval") ?? "2") ?? 2
    while true {
        let status = currentStatus()
        print("\u{1B}[2J\u{1B}[H", terminator: "")
        printStatus(status)
        Thread.sleep(forTimeInterval: max(interval, 0.5))
    }

case "log":
    let interval = Double(option("--interval") ?? "5") ?? 5
    let duration = Double(option("--duration") ?? "0") ?? 0
    let outPath = option("--out")
    var handle: FileHandle?
    if let outPath {
        FileManager.default.createFile(atPath: outPath, contents: nil)
        handle = FileHandle(forWritingAtPath: outPath)
        if handle == nil { fail("cannot write \(outPath)") }
    }
    func emit(_ line: String) {
        if let handle { handle.write(Data((line + "\n").utf8)) } else { print(line) }
    }
    let first = currentStatus()
    let fanCount = first.fans.count
    let groups = SensorGroup.allCases.filter { g in first.sensors.contains { $0.group == g } }
    var header = ["timestamp"] + groups.map { "\($0.rawValue)_max_c" }
    header += (0..<fanCount).map { "fan\($0)_rpm" }
    header += ["mode", "thermal_state", "battery_c"]
    emit(header.joined(separator: ","))
    let started = Date()
    let formatter = ISO8601DateFormatter()
    while duration <= 0 || Date().timeIntervalSince(started) < duration {
        let s = currentStatus()
        var row = [formatter.string(from: s.timestamp)]
        row += groups.map { g in s.sensors.hottest(g).map { String(format: "%.1f", $0.celsius) } ?? "" }
        row += (0..<fanCount).map { i in i < s.fans.count ? String(format: "%.0f", s.fans[i].actualRPM) : "" }
        row += [s.mode.kind.rawValue, s.thermalState, s.battery?.temperatureC.map { String(format: "%.1f", $0) } ?? ""]
        emit(row.joined(separator: ","))
        Thread.sleep(forTimeInterval: max(interval, 0.5))
    }

case "auto", "system":
    daemonOrFail()
    do {
        _ = try DaemonClient.call(IPCRequest(command: .releaseAll))
        print("Fans returned to macOS (system mode).")
    } catch { fail("\(error)") }

case "max":
    sendMode(.max)

case "set":
    guard let raw = args.first else { fail("usage: brisa set <percent>% | <rpm>") }
    if raw.hasSuffix("%") {
        guard let p = Double(raw.dropLast()), (0...100).contains(p) else { fail("percent must be 0–100") }
        sendMode(.percent(p))
    } else {
        guard let rpm = Int(raw), rpm > 0 else { fail("invalid RPM: \(raw)") }
        sendMode(.rpm(rpm))
    }

case "curve":
    guard let name = args.first else { fail("usage: brisa curve <name>  (see: brisa curves)") }
    sendMode(.curve(name))

case "curves":
    let config = fetchConfig()
    for curve in config.curves {
        let points = curve.points.sorted { $0.tempC < $1.tempC }
            .map { String(format: "%.0f°→%.0f%%", $0.tempC, $0.percent) }.joined(separator: "  ")
        let active = config.mode.kind == .curve && config.mode.curveName == curve.name ? " (active)" : ""
        print("\(pad(curve.name, 14)) [\(curve.source.tag)] \(points)\(active)")
    }

case "curve-edit":
    guard args.count >= 2 else { fail("usage: brisa curve-edit <name> <temp:pct,temp:pct,...> [--source cpu]") }
    let name = args[0]
    let sourceTag = option("--source")
    let points: [CurvePoint] = args[1].split(separator: ",").compactMap { pair in
        let parts = pair.split(separator: ":")
        guard parts.count == 2, let t = Double(parts[0]), let p = Double(parts[1]) else { return nil }
        return CurvePoint(t, p)
    }
    guard points.count >= 2 else { fail("need at least two temp:percent points") }
    var config = fetchConfig()
    var source = SensorSource.hottestCPU
    if let sourceTag {
        guard let parsed = SensorSource(tag: sourceTag) else { fail("unknown source \(sourceTag)") }
        source = parsed
    }
    if let i = config.curves.firstIndex(where: { $0.name == name }) {
        config.curves[i].points = points
        if sourceTag != nil { config.curves[i].source = source }
    } else {
        config.curves.append(FanCurve(name: name, source: source, points: points))
    }
    pushConfig(config)
    print("Curve '\(name)' saved. Activate it with: brisa curve \(name)")

case "curve-delete":
    guard let name = args.first else { fail("usage: brisa curve-delete <name>") }
    var config = fetchConfig()
    if config.mode.kind == .curve && config.mode.curveName == name { fail("curve is active; switch mode first") }
    config.curves.removeAll { $0.name == name }
    pushConfig(config)
    print("Curve '\(name)' deleted.")

case "boost":
    let sub = args.first ?? "list"
    if !args.isEmpty { args.removeFirst() }
    var config = fetchConfig()
    switch sub {
    case "list":
        if config.boostRules.isEmpty { print("No Auto Boost rules.") }
        for r in config.boostRules {
            print("\(r.enabled ? "●" : "○") \(pad(r.id, 16)) \(r.name): \(r.source.tag) ≥ \(Int(r.triggerC))°C → ≥\(Int(r.percent))% until ≤ \(Int(r.releaseC))°C")
        }
    case "add":
        guard let name = args.first else { fail("usage: brisa boost add <name> --trigger 85 [--release 75] [--percent 100] [--source cpu]") }
        guard let trigger = option("--trigger").flatMap({ Double($0) }) else { fail("--trigger <°C> is required") }
        let release = option("--release").flatMap({ Double($0) })
        let percent = option("--percent").flatMap({ Double($0) }) ?? 100
        var source = SensorSource.hottestCPU
        if let tag = option("--source") {
            guard let parsed = SensorSource(tag: tag) else { fail("unknown source \(tag)") }
            source = parsed
        }
        let id = name.lowercased().replacingOccurrences(of: " ", with: "-")
        config.boostRules.removeAll { $0.id == id }
        config.boostRules.append(BoostRule(id: id, name: name, source: source, triggerC: trigger, releaseC: release, percent: percent))
        pushConfig(config)
        print("Rule '\(id)' added.")
    case "enable", "disable":
        guard let id = args.first, let i = config.boostRules.firstIndex(where: { $0.id == id }) else { fail("unknown rule") }
        config.boostRules[i].enabled = sub == "enable"
        pushConfig(config)
        print("Rule '\(id)' \(sub)d.")
    case "remove":
        guard let id = args.first else { fail("usage: brisa boost remove <id>") }
        config.boostRules.removeAll { $0.id == id }
        pushConfig(config)
        print("Rule '\(id)' removed.")
    default:
        fail("unknown boost subcommand \(sub)")
    }

case "critical":
    guard let t = args.first.flatMap({ Double($0) }) else { fail("usage: brisa critical <°C>") }
    var config = fetchConfig()
    config.safety.criticalC = t
    pushConfig(config)
    print(String(format: "Emergency temperature set to %.0f°C.", t))

case "config":
    let sub = args.first ?? "show"
    switch sub {
    case "show":
        printJSON(fetchConfig())
    case "path":
        print(BrisaPaths.configFile)
    case "export":
        guard args.count >= 2 else { fail("usage: brisa config export <file>") }
        let data = try IPCCodec.makeEncoder(pretty: true).encode(fetchConfig())
        try data.write(to: URL(fileURLWithPath: args[1]))
        print("Exported to \(args[1])")
    case "import":
        guard args.count >= 2, let data = FileManager.default.contents(atPath: args[1]) else { fail("usage: brisa config import <file>") }
        do {
            let config = try IPCCodec.makeDecoder().decode(BrisaConfig.self, from: data)
            daemonOrFail()
            pushConfig(config)
            print("Configuration imported.")
        } catch { fail("invalid config: \(error)") }
    default:
        fail("unknown config subcommand \(sub)")
    }

case "diag":
    let includeShutdowns = flag("--shutdowns")
    let status = currentStatus()
    print("== Brisa diagnostics ==")
    print("Mac: \(SystemInfo.cpuBrand()) · \(SystemInfo.modelIdentifier()) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
    print("Daemon: \(status.fromDaemon ? "running" : "NOT running")" + (status.unlockMethod.map { " · unlock: \($0)" } ?? ""))
    if let driver = Local.monitor.fans { print("Fan control strategy: \(driver.strategyDescription)") }
    print("Thermal pressure: \(ThermalStateName.describe(status.thermalState))")
    print("")
    print("[Fans]")
    if status.fans.isEmpty { print("  none detected") }
    for fan in status.fans {
        let ok = !status.fanAlerts.contains { $0.fan == fan.index }
        print(String(format: "  #%ld  %@  %.0f RPM (range %.0f–%.0f)", fan.index, ok ? "OK " : "BAD", fan.actualRPM, fan.minRPM, fan.maxRPM))
    }
    for alert in status.fanAlerts { print("  ⚠️  \(alert.message)") }
    print("")
    print("[Sensors]")
    let bySource = Dictionary(grouping: status.sensors, by: \.origin)
    print("  SMC: \(bySource[.smc]?.count ?? 0)  HID: \(bySource[.hid]?.count ?? 0)")
    if status.sensors.isEmpty { print("  ⚠️  no temperature sensors found") }
    if let hot = status.hottestOverall {
        print("  hottest: \(hot.name) \(deg(hot.celsius))" + (hot.celsius >= 95 ? "  ⚠️ very hot" : ""))
    }
    print("")
    print("[Battery]")
    printBattery(status.battery)
    if let b = status.battery, let h = b.healthPercent, h < 80 {
        print("  ⚠️  capacity below 80% of design: consider a battery service")
    }
    if includeShutdowns {
        print("")
        print("[Previous shutdown causes, last 7 days]")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = ["show", "--last", "7d", "--style", "compact", "--predicate",
                             "eventMessage CONTAINS \"Previous shutdown cause\""]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").filter { $0.contains("Previous shutdown cause") }
            if lines.isEmpty { print("  none recorded") }
            for line in lines.suffix(20) {
                let code = line.components(separatedBy: "Previous shutdown cause:").last?.trimmingCharacters(in: .whitespaces) ?? "?"
                let date = line.prefix(19)
                print("  \(date)  cause \(code): \(ShutdownCause.describe(code))")
            }
        } catch {
            print("  could not run log(1): \(error)")
        }
    } else {
        print("")
        print("(add --shutdowns to list unexpected shutdown causes; it takes a few seconds)")
    }

case "probe":
    // Verifies manual control end-to-end: request ~60 %, watch the fans react, restore.
    if DaemonClient.isRunning {
        let before = (try? DaemonClient.call(IPCRequest(command: .getConfig)).config?.mode) ?? .system
        print("Requesting 60% through brisad…")
        sendMode(.percent(60))
        Thread.sleep(forTimeInterval: 8)
        let status = currentStatus()
        printFans(status.fans)
        let reacted = status.fans.contains { $0.manual && $0.actualRPM > $0.minRPM * 0.9 }
        print(reacted ? "✅ Manual control works on this Mac (\(status.unlockMethod ?? "?"))."
                      : "❌ Fans did not react. Please open a hardware report with `brisa debug fans` output.")
        if let error = status.controlError { print("   error: \(error)") }
        sendMode(before)
    } else {
        guard SystemInfo.isRoot else { fail("run `sudo brisa probe` or install the daemon first") }
        guard let driver = Local.monitor.fans else { fail("cannot open AppleSMC") }
        let fans = driver.readFans()
        guard !fans.isEmpty else { fail("no fans") }
        print("Strategy: \(driver.strategyDescription)")
        do {
            for fan in fans {
                let rpm = fan.rpm(forPercent: 60)
                print("Fan \(fan.index): setting \(rpm) RPM…")
                try driver.setTarget(fan: fan.index, rpm: rpm)
            }
            for second in 1...8 {
                Thread.sleep(forTimeInterval: 1)
                let now = driver.readFans().map { String(format: "%.0f", $0.actualRPM) }.joined(separator: " / ")
                print("  t+\(second)s  \(now) RPM")
            }
            print("✅ Unlock method: \(driver.unlockMethod ?? "?")")
        } catch {
            print("❌ \(error)")
        }
        driver.releaseAll()
        print("Fans returned to macOS.")
    }

case "debug":
    let sub = args.first ?? "fans"
    guard let smc = Local.monitor.smc else { fail("cannot open AppleSMC") }
    switch sub {
    case "keys":
        let prefix = args.count > 1 ? args[1] : ""
        for key in smc.allKeys() where key.hasPrefix(prefix) {
            guard let value = try? smc.read(key) else { print("\(key)  <unreadable>"); continue }
            let number = value.number.map { String(format: "%.3f", $0) } ?? ""
            print("\(key)  [\(value.type)] \(lpad(number, 12))   \(value.hex)")
        }
    case "fans":
        print("Model: \(SystemInfo.modelIdentifier()) · \(SystemInfo.cpuBrand())")
        if let driver = Local.monitor.fans { print("Strategy: \(driver.strategyDescription)") }
        let count = Int(smc.number("FNum") ?? 0)
        var keys = ["FNum", "Ftst", "FS! "]
        for i in 0..<max(count, 1) {
            keys += ["F\(i)Ac", "F\(i)Mn", "F\(i)Mx", "F\(i)Tg", "F\(i)Md", "F\(i)md", "F\(i)St", "F\(i)ID"]
        }
        for key in keys {
            if let value = try? smc.read(key) {
                print("\(pad(key, 6)) [\(value.type)] \(lpad(value.number.map { String(format: "%.2f", $0) } ?? "", 10))   \(value.hex)")
            } else {
                print("\(pad(key, 6)) —")
            }
        }
    default:
        fail("usage: brisa debug keys [prefix] | brisa debug fans")
    }

case "version", "--version", "-v":
    print("brisa \(BrisaVersion.current)")

case "help", "--help", "-h":
    print(usage)

default:
    print(usage)
    exit(1)
}

// MARK: - Shutdown causes

enum ShutdownCause {
    /// Community-documented meanings (Apple does not publish an official table).
    static func describe(_ code: String) -> String {
        switch code {
        case "5": return "normal shutdown"
        case "3": return "hard shutdown (power button held)"
        case "0": return "power lost"
        case "-3", "-86", "-95": return "thermal: a temperature sensor exceeded its limit"
        case "-60": return "bad master directory block"
        case "-61", "-62": return "watchdog: system became unresponsive"
        case "-74": return "battery temperature exceeded limit"
        case "-112": return "memory or hardware fault"
        case "-128": return "unknown (often memory related)"
        default: return "unknown"
        }
    }
}
