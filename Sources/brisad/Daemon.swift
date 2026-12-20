import Foundation
import BrisaKit
import BrisaHardware

/// Owns the control loop. Everything that touches the SMC runs on `queue`.
final class Daemon: @unchecked Sendable {
    let queue = DispatchQueue(label: "io.brisa.daemon.control")

    private let smc: SMC
    private let fans: FanDriver
    private let sensors: SensorReader
    private let configURL: URL
    private let socketPath: String

    private var config: BrisaConfig
    private var engine = ControlEngine()
    private var health = FanHealthMonitor()
    private var applied: [Int: FanCommand] = [:]
    private var lastWrite: [Int: Date] = [:]
    private var retryAfter: [Int: Date] = [:]
    private var lastTick: Date?
    private var tickCount = 0
    private var status: DaemonStatus?
    private var controlError: String?
    private var lastNotes: [String] = []

    private var timer: DispatchSourceTimer?
    private var server: UnixSocketServer?
    private var power: PowerEvents?

    /// Re-write manual targets this often: firmware may silently take control back.
    private let reassertInterval: TimeInterval = 10
    /// After a failed write, wait before trying again (unlocking can block for seconds).
    private let failureBackoff: TimeInterval = 60

    init(configPath: String, socketPath: String) throws {
        let smc = try SMC()
        self.smc = smc
        fans = FanDriver(smc: smc)
        sensors = SensorReader(smc: smc)
        let url = URL(fileURLWithPath: configPath)
        configURL = url
        self.socketPath = socketPath
        config = Daemon.loadConfig(at: url)
    }

    // MARK: Lifecycle

    func start() throws {
        log("brisad \(BrisaVersion.current) on \(SystemInfo.cpuBrand()) (\(SystemInfo.modelIdentifier()))")
        log("fans: \(fans.fanCount()), SMC temperature sensors: \(sensors.smcSensorCount), strategy: \(fans.strategyDescription)")
        queue.sync {
            // Clean slate: a previous instance may have crashed while holding the fans.
            let errors = fans.releaseAll()
            errors.forEach { log("release on start: \($0)") }
            applied = [:]
        }
        let server = UnixSocketServer(path: socketPath) { [weak self] data, uid in
            self?.handle(data, peerUID: uid) ?? Data()
        }
        try server.start()
        self.server = server

        let power = PowerEvents { [weak self] event in self?.powerEvent(event) }
        if !power.start() { log("warning: could not register for sleep/wake notifications") }
        self.power = power

        queue.async { self.scheduleTimer() }
        log("mode: \(config.mode.summary)")
    }

    /// Hands every fan back to macOS. Safe to call more than once.
    func shutdown() {
        queue.sync {
            timer?.cancel()
            timer = nil
            let errors = fans.releaseAll()
            errors.forEach { log("release on exit: \($0)") }
            applied = [:]
        }
        server?.stop()
        log("stopped, fans returned to macOS")
    }

    func reloadFromDisk() {
        queue.async {
            self.config = Daemon.loadConfig(at: self.configURL)
            self.engine.reset()
            self.scheduleTimer()
            self.log("configuration reloaded")
        }
    }

    private func scheduleTimer() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: config.pollIntervalSeconds, leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    // MARK: Control loop

    private func tick() {
        let now = Date()
        let dt = lastTick.map { now.timeIntervalSince($0) } ?? config.pollIntervalSeconds
        lastTick = now
        tickCount += 1
        // Re-scan sensors every ~30 min (some appear only under load).
        if tickCount % max(Int(1800 / config.pollIntervalSeconds), 1) == 0 { sensors.discover() }

        let readings = sensors.read()
        let fanInfos = fans.readFans()
        let decision = engine.decide(config: config, sensors: readings, fans: fanInfos, dt: dt)
        if decision.notes != lastNotes {
            decision.notes.forEach { log($0) }
            lastNotes = decision.notes
        }
        apply(decision.commands, now: now)

        status = DaemonStatus(sensors: readings,
                              fans: fans.readFans(),
                              battery: tickCount % 15 == 1 || status?.battery == nil ? BatteryReader.read() : status?.battery,
                              mode: config.mode,
                              activeBoosts: decision.activeBoosts,
                              emergency: decision.emergency,
                              curvePercent: decision.curvePercent,
                              fanAlerts: health.update(fans: fanInfos, now: now),
                              thermalState: SystemInfo.thermalStateName(),
                              controlError: controlError,
                              unlockMethod: fans.unlockMethod,
                              notes: decision.notes,
                              fromDaemon: true)
    }

    private func apply(_ commands: [Int: FanCommand], now: Date) {
        var errors: [String] = []
        for (fan, command) in commands.sorted(by: { $0.key < $1.key }) {
            if let until = retryAfter[fan], until > now, command != .system { continue }
            let previous = applied[fan]
            do {
                switch command {
                case .system:
                    if previous != .system {
                        try fans.release(fan: fan)
                        applied[fan] = .system
                        lastWrite[fan] = now
                    }
                case .rpm(let rpm):
                    let stale = now.timeIntervalSince(lastWrite[fan] ?? .distantPast) >= reassertInterval
                    if previous != command || stale {
                        try fans.setTarget(fan: fan, rpm: rpm)
                        if previous != command { log("fan \(fan) → \(rpm) RPM") }
                        applied[fan] = command
                        lastWrite[fan] = now
                    }
                }
                retryAfter[fan] = nil
            } catch {
                errors.append("ventilador \(fan): \(error)")
                applied[fan] = nil
                retryAfter[fan] = now.addingTimeInterval(failureBackoff)
                log("fan \(fan) error: \(error)")
            }
        }
        if !commands.isEmpty, commands.values.allSatisfy({ $0 == .system }) {
            fans.resetTestUnlockIfNeeded()
        }
        controlError = errors.isEmpty ? nil : errors.joined(separator: "; ")
    }

    // MARK: Sleep / wake

    private func powerEvent(_ event: PowerEvents.Event) {
        switch event {
        case .willSleep:
            queue.sync {
                fans.releaseAll()
                applied = [:]
                engine.reset()
            }
            log("sleeping: fans returned to macOS")
        case .didWake:
            queue.async {
                self.fans.invalidateUnlockState()
                self.applied = [:]
                self.retryAfter = [:]
                self.lastTick = nil
                self.log("woke up: re-applying \(self.config.mode.summary)")
                self.tick()
            }
        }
    }

    // MARK: IPC

    private func handle(_ data: Data, peerUID: uid_t?) -> Data {
        let response: IPCResponse
        do {
            let request = try IPCCodec.makeDecoder().decode(IPCRequest.self, from: data)
            let authorized = peerUID == 0 || peerUID == SystemInfo.consoleUID()
            if request.command.requiresAuthorization && !authorized {
                response = .failure("No autorizado: solo root o el usuario con sesión iniciada pueden cambiar los ventiladores.")
            } else {
                response = queue.sync { process(request) }
            }
        } catch {
            response = .failure("Petición no válida: \(error)")
        }
        return (try? IPCCodec.makeEncoder().encode(response)) ?? Data()
    }

    /// Runs on `queue`.
    private func process(_ request: IPCRequest) -> IPCResponse {
        switch request.command {
        case .ping:
            return IPCResponse(ok: true)
        case .status:
            if status == nil { tick() }
            return IPCResponse(ok: true, status: status)
        case .getConfig:
            return IPCResponse(ok: true, config: config)
        case .setConfig:
            guard let newConfig = request.config else { return .failure("Falta la configuración.") }
            do {
                try newConfig.validate()
                let intervalChanged = newConfig.pollIntervalSeconds != config.pollIntervalSeconds
                config = newConfig
                try save()
                log("configuration updated, mode: \(config.mode.summary)")
                if intervalChanged { scheduleTimer() } else { tick() }
                return IPCResponse(ok: true, status: status, config: config)
            } catch {
                return .failure("\(error)")
            }
        case .setMode:
            guard let mode = request.mode else { return .failure("Falta el modo.") }
            do {
                try config.validate(mode: mode)
                config.mode = mode
                try save()
                retryAfter = [:]
                log("mode → \(mode.summary)")
                tick()
                return IPCResponse(ok: true, status: status, config: config)
            } catch {
                return .failure("\(error)")
            }
        case .releaseAll:
            config.mode = .system
            try? save()
            fans.releaseAll()
            applied = [:]
            engine.reset()
            tick()
            return IPCResponse(ok: true, status: status, config: config)
        case .rediscoverSensors:
            sensors.discover()
            tick()
            return IPCResponse(ok: true, status: status)
        }
    }

    // MARK: Persistence

    private static func loadConfig(at url: URL) -> BrisaConfig {
        guard let data = try? Data(contentsOf: url) else { return .default }
        do {
            let config = try IPCCodec.makeDecoder().decode(BrisaConfig.self, from: data)
            try config.validate()
            return config
        } catch {
            FileHandle.standardError.write(Data("brisad: invalid config at \(url.path) (\(error)); using defaults\n".utf8))
            return .default
        }
    }

    private func save() throws {
        let directory = configURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        let data = try IPCCodec.makeEncoder(pretty: true).encode(config)
        try data.write(to: configURL, options: .atomic)
        chmod(configURL.path, 0o644)
    }

    private func log(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        print("[\(stamp)] \(message)")
    }
}
