import Foundation
import UserNotifications
import BrisaKit

/// Temperature and fan-failure alerts (TG Pro-style notifications).
final class Notifier {
    private var lastTemperatureAlert: Date?
    private var notifiedFanAlerts = Set<String>()
    private var notifiedEmergency = false

    /// UNUserNotificationCenter crashes outside an app bundle (e.g. `swift run`).
    private var available: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    private var defaults: UserDefaults { .standard }

    init() {
        defaults.register(defaults: [
            "alertsEnabled": true,
            "alertTemperature": 95.0,
            "alertCooldownMinutes": 10.0,
            "fanAlertsEnabled": true,
        ])
    }

    func requestAuthorization() {
        guard available else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func evaluate(_ status: DaemonStatus) {
        if defaults.bool(forKey: "alertsEnabled"), let hottest = status.hottestOverall {
            let threshold = defaults.double(forKey: "alertTemperature")
            let cooldown = defaults.double(forKey: "alertCooldownMinutes") * 60
            if hottest.celsius >= threshold,
               lastTemperatureAlert.map({ Date().timeIntervalSince($0) > cooldown }) ?? true {
                lastTemperatureAlert = Date()
                post(title: "Temperatura alta",
                     body: String(format: "%@ está a %.0f °C (umbral %.0f °C).", hottest.name, hottest.celsius, threshold))
            }
        }

        if status.emergency && !notifiedEmergency {
            post(title: "Modo de emergencia", body: "Temperatura crítica: ventiladores al máximo.")
        }
        notifiedEmergency = status.emergency

        if defaults.bool(forKey: "fanAlertsEnabled") {
            let current = Set(status.fanAlerts.map { "\($0.fan)-\($0.kind.rawValue)" })
            for alert in status.fanAlerts where !notifiedFanAlerts.contains("\(alert.fan)-\(alert.kind.rawValue)") {
                post(title: "Posible fallo de ventilador", body: alert.message)
            }
            notifiedFanAlerts = current
        }
    }

    func sendTest() {
        post(title: "Brisa", body: "Las notificaciones funcionan.")
    }

    private func post(title: String, body: String) {
        guard available else {
            print("[notification] \(title): \(body)")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
