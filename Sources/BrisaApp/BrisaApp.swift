import SwiftUI
import AppKit
import BrisaKit

@main
struct BrisaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(model: model)
        } label: {
            MenuBarLabel(state: model.menuBar)
        }
        .menuBarExtraStyle(.window)

        Window("Panel de ventiladores", id: "panel") {
            PanelView(model: model)
                .frame(minWidth: 880, minHeight: 620)
        }
        .defaultSize(width: 980, height: 700)

        Window("Ajustes de Brisa", id: "settings") {
            SettingsView(model: model)
                .frame(minWidth: 680, minHeight: 520)
        }
        .windowResizability(.contentMinSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu bar only: no Dock icon even when run outside a bundle.
        NSApp.setActivationPolicy(.accessory)
    }
}

struct MenuBarLabel: View {
    @ObservedObject var state: MenuBarState
    @AppStorage("menuBarItem") private var menuBarItem = "cpu"

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: state.values.emergency ? "flame.fill" : (menuBarItem == "fan" ? "wind" : "thermometer.medium"))
            Text(state.title(for: menuBarItem))
                .monospacedDigit()
        }
    }
}
