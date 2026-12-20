import Foundation
import BrisaKit

/// Read-only, in-process monitoring (no daemon, no root needed).
/// Used by the CLI and the app when brisad is not installed.
public final class LocalMonitor: @unchecked Sendable {
    public let smc: SMC?
    public let fans: FanDriver?
    public let sensors: SensorReader
    private var health = FanHealthMonitor()

    public init() {
        let smc = try? SMC()
        self.smc = smc
        self.fans = smc.map { FanDriver(smc: $0) }
        self.sensors = SensorReader(smc: smc)
    }

    public func snapshot(includeBattery: Bool = true) -> DaemonStatus {
        let readings = sensors.read()
        let fanInfos = fans?.readFans() ?? []
        let anyManual = fanInfos.contains { $0.manual }
        var notes = ["brisad no está en marcha: solo lectura."]
        if smc == nil { notes.append("No se pudo abrir AppleSMC.") }
        return DaemonStatus(sensors: readings,
                            fans: fanInfos,
                            battery: includeBattery ? BatteryReader.read() : nil,
                            mode: anyManual ? ControlMode(kind: .rpm) : .system,
                            fanAlerts: health.update(fans: fanInfos, now: Date()),
                            thermalState: SystemInfo.thermalStateName(),
                            notes: notes,
                            fromDaemon: false)
    }
}
