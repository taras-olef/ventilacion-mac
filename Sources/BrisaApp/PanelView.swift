import SwiftUI
import Charts
import AppKit
import BrisaKit

/// Full dashboard: everything at a glance in one window.
struct PanelView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    private var status: DaemonStatus? { model.status }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header

                if !model.connected {
                    HelperBanner(openSettings: { openWindow(id: "settings") })
                }
                if let error = model.lastError ?? status?.controlError {
                    Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                if status?.emergency == true {
                    Label("Temperatura crítica: ventiladores al máximo", systemImage: "flame.fill")
                        .font(.headline).foregroundStyle(.red)
                }

                statCards

                HStack(alignment: .top, spacing: 16) {
                    PanelCard(title: "Temperaturas (últimos 10 min)", systemImage: "chart.xyaxis.line") {
                        HistoryChart(points: model.history)
                            .frame(height: 190)
                    }
                    PanelCard(title: "Velocidad del ventilador", systemImage: "wind") {
                        FanHistoryChart(points: model.history)
                            .frame(height: 190)
                    }
                }

                HStack(alignment: .top, spacing: 16) {
                    PanelCard(title: "Ventiladores", systemImage: "wind.circle") {
                        fansGrid
                    }
                    PanelCard(title: "Control", systemImage: "slider.horizontal.3") {
                        ModeSection(model: model)
                        if model.connected && !model.config.boostRules.isEmpty {
                            Divider()
                            BoostSection(model: model)
                        }
                    }
                    .frame(width: 360)
                }

                PanelCard(title: "Sensores (\(status?.sensors.count ?? 0))", systemImage: "thermometer.medium") {
                    sensorsGrid
                }
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Brisa · Ventilador Mac").font(.largeTitle.bold())
                Text("\(SystemInfoCache.cpuBrand) · \(status?.mode.summary ?? "—")")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(model.connected ? "Control activo" : "Solo lectura")
                .font(.callout.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background((model.connected ? Color.green : Color.blue).opacity(0.15), in: Capsule())
            Button {
                openWindow(id: "settings")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Ajustes", systemImage: "gearshape")
            }
        }
    }

    // MARK: Stat cards

    private var statCards: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            StatCard(title: "CPU", value: temp(status?.hottestCPU?.celsius),
                     color: TemperatureColor.color(for: status?.hottestCPU?.celsius), icon: "cpu")
            StatCard(title: "GPU", value: temp(status?.hottestGPU?.celsius),
                     color: TemperatureColor.color(for: status?.hottestGPU?.celsius), icon: "square.stack.3d.up")
            StatCard(title: "SSD", value: temp(status?.sensors.hottest(.storage)?.celsius),
                     color: TemperatureColor.color(for: status?.sensors.hottest(.storage)?.celsius), icon: "internaldrive")
            StatCard(title: "Ventilador",
                     value: status?.fans.first.map { String(format: "%.0f rpm", $0.actualRPM) } ?? "—",
                     color: .primary, icon: "wind")
            StatCard(title: "Presión térmica",
                     value: ThermalStateName.describe(status?.thermalState ?? "nominal"),
                     color: (status?.thermalState ?? "nominal") == "nominal" ? .green : .orange, icon: "gauge")
            StatCard(title: "Batería",
                     value: status?.battery?.healthPercent.map { String(format: "%.0f %% salud", $0) } ?? "—",
                     color: .primary, icon: "battery.75")
        }
    }

    private func temp(_ v: Double?) -> String { v.map { String(format: "%.0f °C", $0) } ?? "—" }

    // MARK: Fans

    private var fansGrid: some View {
        let fans = status?.fans ?? []
        return HStack(spacing: 24) {
            if fans.isEmpty {
                Text("Este Mac no tiene ventiladores controlables.").foregroundStyle(.secondary)
            }
            ForEach(fans) { fan in
                VStack(spacing: 6) {
                    RingGauge(fraction: fan.loadPercent / 100,
                              label: String(format: "%.0f", fan.actualRPM),
                              caption: "rpm")
                        .frame(width: 110, height: 110)
                    Text(fan.name).font(.callout.weight(.semibold))
                    Text(String(format: "%.0f–%.0f rpm · %@", fan.minRPM, fan.maxRPM, fan.manual ? "manual" : "macOS"))
                        .font(.caption).foregroundStyle(.secondary)
                    if let alert = status?.fanAlerts.first(where: { $0.fan == fan.index }) {
                        Text(alert.message).font(.caption2).foregroundStyle(.red).multilineTextAlignment(.center)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Sensors

    private var sensorsGrid: some View {
        let sensors = status?.sensors ?? []
        let groups = SensorGroup.allCases.filter { g in sensors.contains { $0.group == g } }
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), alignment: .top)], alignment: .leading, spacing: 16) {
            ForEach(groups, id: \.self) { group in
                let items = sensors.filter { $0.group == group }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(group.displayName).font(.callout.weight(.semibold))
                        Spacer()
                        if let max = items.map(\.celsius).max() {
                            Text(String(format: "máx %.0f °C", max)).font(.caption).foregroundStyle(TemperatureColor.color(for: max))
                        }
                    }
                    ForEach(items.prefix(12)) { sensor in
                        HStack {
                            Text(sensor.name).lineLimit(1).font(.caption)
                            Spacer()
                            TemperatureBar(celsius: sensor.celsius).frame(width: 60, height: 5)
                            Text(String(format: "%.1f°", sensor.celsius))
                                .font(.caption.monospacedDigit())
                                .frame(width: 42, alignment: .trailing)
                        }
                    }
                    if items.count > 12 {
                        Text("+\(items.count - 12) más").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

// MARK: - Components

/// CPU brand string read once (sysctl), not on every redraw.
enum SystemInfoCache {
    static let cpuBrand: String = {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        guard size > 0 else { return "Mac" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }()
}

struct PanelCard<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage)
                .font(.headline)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
    }
}

struct StatCard: View {
    let title: String
    let value: String
    let color: Color
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
    }
}

struct RingGauge: View {
    let fraction: Double
    let label: String
    let caption: String

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 10)
            Circle()
                .trim(from: 0, to: min(max(fraction, 0), 1))
                .stroke(fraction > 0.8 ? Color.orange : Color.accentColor,
                        style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.6), value: fraction)
            VStack(spacing: 0) {
                Text(label).font(.title3.weight(.semibold)).monospacedDigit()
                Text(caption).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

struct TemperatureBar: View {
    let celsius: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(TemperatureColor.color(for: celsius) == .primary ? Color.accentColor : TemperatureColor.color(for: celsius))
                    .frame(width: geo.size.width * min(max((celsius - 20) / 90, 0), 1))
            }
        }
    }
}

struct FanHistoryChart: View {
    let points: [HistoryPoint]

    var body: some View {
        Chart {
            ForEach(points) { point in
                if let rpm = point.fanRPM {
                    AreaMark(x: .value("Hora", point.date), y: .value("rpm", rpm))
                        .foregroundStyle(.linearGradient(colors: [.accentColor.opacity(0.35), .accentColor.opacity(0.02)],
                                                         startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Hora", point.date), y: .value("rpm", rpm))
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .chartYAxis { AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) }
    }
}
