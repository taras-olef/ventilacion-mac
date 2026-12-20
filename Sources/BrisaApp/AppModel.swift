import Foundation
import SwiftUI
import BrisaKit
import BrisaHardware

struct HistoryPoint: Identifiable {
    let id = UUID()
    let date: Date
    let cpu: Double?
    let gpu: Double?
    var fanRPM: Double? = nil
}

/// Does all blocking work (socket calls, SMC reads) off the main thread.
final class HardwareBridge: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.brisa.app.io")
    private var local: LocalMonitor?

    struct Fetch {
        var status: DaemonStatus
        var config: BrisaConfig?
        var connected: Bool
    }

    func fetch(wantConfig: Bool, completion: @escaping (Fetch) -> Void) {
        queue.async {
            if let response = try? DaemonClient.send(IPCRequest(command: .status), timeoutSeconds: 4),
               response.ok, let status = response.status {
                var config: BrisaConfig?
                if wantConfig {
                    config = (try? DaemonClient.send(IPCRequest(command: .getConfig), timeoutSeconds: 4))?.config
                }
                let result = Fetch(status: status, config: config, connected: true)
                DispatchQueue.main.async { completion(result) }
                return
            }
            if self.local == nil { self.local = LocalMonitor() }
            let status = self.local!.snapshot()
            DispatchQueue.main.async { completion(Fetch(status: status, config: nil, connected: false)) }
        }
    }

    func send(_ request: IPCRequest, completion: @escaping (Result<IPCResponse, Error>) -> Void) {
        queue.async {
            let result = Result { try DaemonClient.call(request) }
            DispatchQueue.main.async { completion(result) }
        }
    }
}

final class AppModel: ObservableObject {
    @Published var status: DaemonStatus?
    @Published var config: BrisaConfig = .default
    @Published var connected = false
    @Published var lastError: String?
    @Published var history: [HistoryPoint] = []
    @Published var busy = false

    let bridge = HardwareBridge()
    let notifier = Notifier()
    private var timer: Timer?
    private var configLoaded = false

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        // Let macOS coalesce wake-ups with other timers: lower energy impact.
        timer?.tolerance = 0.5
        notifier.requestAuthorization()
    }

    // MARK: Menu bar label

    var menuBarTitle: String {
        guard let status else { return "—" }
        let item = UserDefaults.standard.string(forKey: "menuBarItem") ?? "cpu"
        let rpm = status.fans.first.map { String(format: "%.0f", $0.actualRPM) }
        switch item {
        case "gpu": return status.hottestGPU.map { String(format: "%.0f°", $0.celsius) } ?? "—"
        case "fan": return rpm.map { "\($0) rpm" } ?? "—"
        case "both":
            let t = status.hottestCPU.map { String(format: "%.0f°", $0.celsius) } ?? "—"
            return rpm.map { "\(t) · \($0)" } ?? t
        default: return status.hottestCPU.map { String(format: "%.0f°", $0.celsius) } ?? "—"
        }
    }

    // MARK: Refresh

    func refresh() {
        bridge.fetch(wantConfig: !configLoaded) { [weak self] result in
            guard let self else { return }
            self.status = result.status
            self.connected = result.connected
            if let config = result.config {
                self.config = config
                self.configLoaded = true
            }
            if !result.connected { self.configLoaded = false }
            self.history.append(HistoryPoint(date: result.status.timestamp,
                                              cpu: result.status.hottestCPU?.celsius,
                                              gpu: result.status.hottestGPU?.celsius,
                                              fanRPM: result.status.fans.map(\.actualRPM).max()))
            let cutoff = Date().addingTimeInterval(-600)
            self.history.removeAll { $0.date < cutoff }
            self.notifier.evaluate(result.status)
        }
    }

    // MARK: Actions

    func setMode(_ mode: ControlMode) {
        perform(IPCRequest(command: .setMode, mode: mode))
    }

    func releaseAll() {
        perform(IPCRequest(command: .releaseAll))
    }

    func save(config newConfig: BrisaConfig) {
        do {
            try newConfig.validate()
        } catch {
            lastError = "\(error)"
            return
        }
        perform(IPCRequest(command: .setConfig, config: newConfig))
    }

    func rediscoverSensors() {
        perform(IPCRequest(command: .rediscoverSensors))
    }

    private func perform(_ request: IPCRequest) {
        guard connected else {
            lastError = "Instala el helper (Ajustes → Helper) para controlar los ventiladores."
            return
        }
        busy = true
        bridge.send(request) { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .success(let response):
                self.lastError = nil
                if let config = response.config { self.config = config }
                if let status = response.status { self.status = status }
            case .failure(let error):
                self.lastError = "\(error)"
            }
        }
    }
}
