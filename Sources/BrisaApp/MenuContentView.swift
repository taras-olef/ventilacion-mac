import SwiftUI
import Charts
import AppKit
import BrisaKit

struct MenuContentView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HeaderSection(model: model)

            if !model.connected {
                HelperBanner(openSettings: openSettings)
            }

            if let error = model.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HistoryChart(points: model.history)
                .frame(height: 70)

            FansSection(fans: model.status?.fans ?? [], alerts: model.status?.fanAlerts ?? [])

            Divider()

            ModeSection(model: model)

            if model.connected && !model.config.boostRules.isEmpty {
                BoostSection(model: model)
            }

            Divider()

            if let battery = model.status?.battery {
                BatterySection(battery: battery)
                Divider()
            }

            DisclosureGroup("Todos los sensores (\(model.status?.sensors.count ?? 0))") {
                SensorsList(sensors: model.status?.sensors ?? [])
                    .frame(maxHeight: 260)
            }
            .font(.callout)

            Divider()

            HStack {
                Button("Abrir panel") {
                    openWindow(id: "panel")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .buttonStyle(.borderedProminent)
                Button("Ajustes…", action: openSettings)
                Spacer()
                Button("Salir") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 370)
    }

    private func openSettings() {
        openWindow(id: "settings")
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - Header

struct HeaderSection: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let status = model.status
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                BigReading(title: "CPU", value: status?.hottestCPU?.celsius)
                BigReading(title: "GPU", value: status?.hottestGPU?.celsius)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(ThermalStateName.describe(status?.thermalState ?? "nominal"))
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(thermalColor(status?.thermalState).opacity(0.18), in: Capsule())
                        .foregroundStyle(thermalColor(status?.thermalState))
                    Text(status?.mode.summary ?? "")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if status?.emergency == true {
                Label("Temperatura crítica: ventiladores al máximo", systemImage: "flame.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
            }
            if let error = status?.controlError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func thermalColor(_ state: String?) -> Color {
        switch state {
        case "fair": return .yellow
        case "serious": return .orange
        case "critical": return .red
        default: return .green
        }
    }
}

struct BigReading: View {
    let title: String
    let value: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value.map { String(format: "%.0f°", $0) } ?? "—")
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(TemperatureColor.color(for: value))
        }
    }
}

enum TemperatureColor {
    static func color(for value: Double?) -> Color {
        guard let value else { return .secondary }
        switch value {
        case ..<60: return .primary
        case ..<80: return .yellow
        case ..<92: return .orange
        default: return .red
        }
    }
}

struct HelperBanner: View {
    let openSettings: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock.shield")
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 4) {
                Text("Modo solo lectura").font(.callout.weight(.semibold))
                Text("Para controlar los ventiladores instala el helper (se pide la contraseña de administrador una vez).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Instalar helper…", action: openSettings)
                    .controlSize(.small)
            }
        }
        .padding(8)
        .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - History

struct HistoryChart: View {
    let points: [HistoryPoint]

    var body: some View {
        Chart {
            ForEach(points) { point in
                if let cpu = point.cpu {
                    LineMark(x: .value("Hora", point.date), y: .value("°C", cpu))
                        .foregroundStyle(by: .value("Sensor", "CPU"))
                }
                if let gpu = point.gpu {
                    LineMark(x: .value("Hora", point.date), y: .value("°C", gpu))
                        .foregroundStyle(by: .value("Sensor", "GPU"))
                }
            }
        }
        .chartForegroundStyleScale(["CPU": Color.orange, "GPU": Color.purple])
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3))
        }
        .chartLegend(.hidden)
        .overlay(alignment: .topLeading) {
            Text("Últimos 10 min").font(.caption2).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Fans

struct FansSection: View {
    let fans: [FanInfo]
    let alerts: [FanAlert]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if fans.isEmpty {
                Text("Este Mac no tiene ventiladores controlables.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(fans) { fan in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Image(systemName: "wind")
                        Text(fan.name)
                        if fan.manual {
                            Text("manual").font(.caption2).padding(.horizontal, 4)
                                .background(.blue.opacity(0.15), in: Capsule())
                        }
                        Spacer()
                        Text(String(format: "%.0f RPM", fan.actualRPM)).monospacedDigit()
                    }
                    .font(.callout)
                    ProgressView(value: fan.loadPercent, total: 100)
                        .tint(fan.loadPercent > 80 ? .orange : .accentColor)
                    if let alert = alerts.first(where: { $0.fan == fan.index }) {
                        Text(alert.message).font(.caption2).foregroundStyle(.red)
                    }
                }
            }
        }
    }
}

// MARK: - Mode

struct ModeSection: View {
    @ObservedObject var model: AppModel
    @State private var manualPercent: Double = 50

    private enum Choice: String, CaseIterable, Identifiable {
        case system = "Sistema"
        case curve = "Curva"
        case manual = "Manual"
        case max = "Máx."
        var id: String { rawValue }
    }

    private var choice: Choice {
        switch model.config.mode.kind {
        case .system: return .system
        case .curve: return .curve
        case .percent, .rpm: return .manual
        case .max: return .max
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Modo", selection: Binding(get: { choice }, set: select)) {
                ForEach(Choice.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(!model.connected || model.busy)

            switch choice {
            case .curve:
                Picker("Curva", selection: Binding(
                    get: { model.config.mode.curveName ?? model.config.curves.first?.name ?? "" },
                    set: { model.setMode(.curve($0)) })) {
                    ForEach(model.config.curves) { Text($0.displayName).tag($0.name) }
                }
                if let p = model.status?.curvePercent {
                    Text(String(format: "Velocidad según curva: %.0f %%", p))
                        .font(.caption).foregroundStyle(.secondary)
                }
            case .manual:
                HStack {
                    Slider(value: $manualPercent, in: 0...100, step: 5, onEditingChanged: { editing in
                        if !editing { model.setMode(.percent(manualPercent)) }
                    })
                    Text("\(Int(manualPercent)) %").monospacedDigit().frame(width: 44, alignment: .trailing)
                }
            case .system:
                Text("macOS decide la velocidad. Las reglas Auto Boost siguen activas.")
                    .font(.caption).foregroundStyle(.secondary)
            case .max:
                Text("Todos los ventiladores al máximo.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear {
            if let p = model.config.mode.percent { manualPercent = p }
        }
    }

    private func select(_ newChoice: Choice) {
        switch newChoice {
        case .system: model.releaseAll()
        case .max: model.setMode(.max)
        case .manual: model.setMode(.percent(manualPercent))
        case .curve:
            let name = model.config.curve(named: "equilibrado")?.name ?? model.config.curves.first?.name
            if let name { model.setMode(.curve(name)) }
        }
    }
}

// MARK: - Boost

struct BoostSection: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Auto Boost").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(model.config.boostRules) { rule in
                Toggle(isOn: Binding(get: { rule.enabled }, set: { toggle(rule, $0) })) {
                    HStack {
                        Text(rule.name)
                        if model.status?.activeBoosts.contains(rule.id) == true {
                            Text("activo").font(.caption2).foregroundStyle(.orange)
                        }
                        Spacer()
                        Text("≥ \(Int(rule.triggerC))° → \(Int(rule.percent)) %")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)
                .font(.callout)
            }
        }
    }

    private func toggle(_ rule: BoostRule, _ enabled: Bool) {
        var config = model.config
        guard let i = config.boostRules.firstIndex(where: { $0.id == rule.id }) else { return }
        config.boostRules[i].enabled = enabled
        model.save(config: config)
    }
}

// MARK: - Battery

struct BatterySection: View {
    let battery: BatteryInfo

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: battery.isCharging ? "battery.100.bolt" : "battery.75")
            VStack(alignment: .leading, spacing: 2) {
                Text(battery.condition == nil ? "Batería" : "Batería: \(battery.conditionDescription)").font(.callout)
                Text(details).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var details: String {
        var parts: [String] = []
        if let h = battery.healthPercent { parts.append(String(format: "Salud %.0f %%", h)) }
        if let c = battery.cycleCount { parts.append("\(c) ciclos") }
        if let t = battery.temperatureC { parts.append(String(format: "%.1f °C", t)) }
        if let charge = battery.chargePercent { parts.append(String(format: "Carga %.0f %%", charge)) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Sensors

struct SensorsList: View {
    let sensors: [SensorReading]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(SensorGroup.allCases, id: \.self) { group in
                    let items = sensors.filter { $0.group == group }
                    if !items.isEmpty {
                        Text(group.displayName).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(items) { sensor in
                            HStack {
                                Text(sensor.name).lineLimit(1)
                                Spacer()
                                Text(String(format: "%.1f °C", sensor.celsius))
                                    .monospacedDigit()
                                    .foregroundStyle(TemperatureColor.color(for: sensor.celsius))
                            }
                            .font(.caption)
                        }
                    }
                }
            }
            .padding(.trailing, 6)
        }
    }
}
