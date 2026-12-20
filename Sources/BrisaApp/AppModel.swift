import Foundation
import SwiftUI
import AppKit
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

/// The few values the menu bar icon shows. Kept apart from `AppModel` so that a refresh
/// with no window open redraws the icon only, and only when its text changes.
final class MenuBarState: ObservableObject {
    struct Values: Equatable {
        var cpu: String?
        var gpu: String?
        var rpm: String?
        var emergency = false
    }

    @Published private(set) var values = Values()

    func update(_ status: DaemonStatus) {
        let new = Values(cpu: status.hottestCPU.map { String(format: "%.0f°", $0.celsius) },
                         gpu: status.hottestGPU.map { String(format: "%.0f°", $0.celsius) },
                         rpm: status.fans.first.map { String(format: "%.0f", $0.actualRPM) },
                         emergency: status.emergency)
        if new != values { values = new }
    }

    func title(for item: String) -> String {
        switch item {
        case "gpu": return values.gpu ?? "—"
        case "fan": return values.rpm.map { "\($0) rpm" } ?? "—"
        case "both": return values.rpm.map { "\(values.cpu ?? "—") · \($0)" } ?? values.cpu ?? "—"
        default: return values.cpu ?? "—"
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

    let menuBar = MenuBarState()
    /// Collected while no window is visible; published when one appears.
    private var latestStatus: DaemonStatus?
    private var samples: [HistoryPoint] = []
    private var occlusionObserver: NSObjectProtocol?

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        // Let macOS coalesce wake-ups with other timers: lower energy impact.
        timer?.tolerance = 0.5
        notifier.requestAuthorization()
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let self, let window = notification.object as? NSWindow, Self.showsContent(window) else { return }
            self.publishLatest()
            self.refresh()
        }
    }

    /// True for the popover, panel and settings windows while on screen (not the status item itself).
    private static func showsContent(_ window: NSWindow) -> Bool {
        window.isVisible && window.occlusionState.contains(.visible)
            && window.className != "NSStatusBarWindow"
    }

    private func publishLatest() {
        if let latestStatus { status = latestStatus }
        history = samples
    }

    // MARK: Refresh

    func refresh() {
        bridge.fetch(wantConfig: !configLoaded) { [weak self] result in
            guard let self else { return }
            self.latestStatus = result.status
            self.menuBar.update(result.status)
            if self.connected != result.connected { self.connected = result.connected }
            if let config = result.config {
                self.config = config
                self.configLoaded = true
            }
            if !result.connected { self.configLoaded = false }
            self.samples.append(HistoryPoint(date: result.status.timestamp,
                                              cpu: result.status.hottestCPU?.celsius,
                                              gpu: result.status.hottestGPU?.celsius,
                                              fanRPM: result.status.fans.map(\.actualRPM).max()))
            let cutoff = Date().addingTimeInterval(-600)
            self.samples.removeAll { $0.date < cutoff }
            if NSApp.windows.contains(where: Self.showsContent) { self.publishLatest() }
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
                if let status = response.status {
                    self.latestStatus = status
                    self.status = status
                    self.menuBar.update(status)
                }
            case .failure(let error):
                self.lastError = "\(error)"
            }
        }
    }
}
