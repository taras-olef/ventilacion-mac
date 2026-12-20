import SwiftUI
import Charts
import BrisaKit
import BrisaHardware

struct SettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        TabView {
            CurvesSettings(model: model)
                .tabItem { Label("Curvas", systemImage: "chart.xyaxis.line") }
            BoostSettings(model: model)
                .tabItem { Label("Auto Boost", systemImage: "bolt.fill") }
            AlertsSettings(model: model)
                .tabItem { Label("Alertas", systemImage: "bell") }
            GeneralSettings(model: model)
                .tabItem { Label("General", systemImage: "gearshape") }
            HelperSettings(model: model)
                .tabItem { Label("Helper", systemImage: "lock.shield") }
            AboutView()
                .tabItem { Label("Acerca de", systemImage: "info.circle") }
        }
        .padding()
        .overlay(alignment: .bottom) {
            if let error = model.lastError {
                Text(error)
                    .font(.caption)
                    .padding(8)
                    .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
                    .padding(.bottom, 4)
            }
        }
    }
}

/// Builds the list of choices for "which temperature drives this".
struct SourcePicker: View {
    let title: String
    @Binding var source: SensorSource
    let sensors: [SensorReading]

    var body: some View {
        Picker(title, selection: Binding(get: { source.tag }, set: { if let s = SensorSource(tag: $0) { source = s } })) {
            Text("CPU más caliente").tag("cpu")
            Text("GPU más caliente").tag("gpu")
            Text("SoC más caliente").tag("soc")
            Text("SSD más caliente").tag("storage")
            Text("Cualquier componente").tag("any")
            if !sensors.isEmpty {
                Divider()
                ForEach(sensors) { sensor in
                    Text("\(sensor.name) (\(Int(sensor.celsius))°)").tag("sensor:\(sensor.id)")
                }
            }
            if source.kind == .sensor, !sensors.contains(where: { "sensor:\($0.id)" == source.tag }) {
                Text(source.displayName).tag(source.tag)
            }
        }
    }
}

// MARK: - Curves

struct CurvesSettings: View {
    @ObservedObject var model: AppModel
    @State private var draft: BrisaConfig = .default
    @State private var selected: String?
    @State private var loaded = false

    private var selectedCurve: FanCurve? { draft.curves.first { $0.name == selected } }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading) {
                List(selection: $selected) {
                    ForEach(draft.curves) { curve in
                        Text(curve.displayName).tag(Optional(curve.name))
                    }
                }
                .frame(width: 170)
                HStack {
                    Button {
                        addCurve()
                    } label: { Image(systemName: "plus") }
                    Button {
                        deleteCurve()
                    } label: { Image(systemName: "minus") }
                    .disabled(selectedCurve == nil || draft.curves.count <= 1)
                }
            }

            if let curve = selectedCurve {
                CurveEditor(curve: binding(for: curve.name),
                            currentTemperature: curve.source.temperature(in: model.status?.sensors ?? []),
                            sensors: model.status?.sensors ?? [])
                    .id(curve.name)
            } else {
                Text("Elige una curva").foregroundStyle(.secondary)
                Spacer()
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                if !model.connected { Text("Instala el helper para guardar.").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Descartar") { reload() }
                Button("Guardar y usar esta curva") {
                    if let curve = selectedCurve { draft.mode = .curve(curve.name) }
                    model.save(config: draft)
                }
                .disabled(!model.connected || selectedCurve == nil)
                Button("Guardar") { model.save(config: draft) }
                    .keyboardShortcut("s")
                    .disabled(!model.connected)
                    .buttonStyle(.borderedProminent)
            }
            .padding(.top, 8)
        }
        .onAppear { if !loaded { reload() } }
    }

    /// Binding keyed by name (not index) so deleting curves can never read a stale index.
    private func binding(for name: String) -> Binding<FanCurve> {
        Binding(
            get: { draft.curves.first { $0.name == name } ?? FanCurve.presets[0] },
            set: { newValue in
                if let i = draft.curves.firstIndex(where: { $0.name == name }) { draft.curves[i] = newValue }
            })
    }

    private func reload() {
        draft = model.config
        loaded = true
        if selectedCurve == nil { selected = draft.curves.first?.name }
    }

    private func addCurve() {
        var n = 1
        while draft.curves.contains(where: { $0.name == "personalizada-\(n)" }) { n += 1 }
        var curve = selectedCurve ?? FanCurve.presets[1]
        curve.name = "personalizada-\(n)"
        curve.displayName = "Personalizada \(n)"
        draft.curves.append(curve)
        selected = curve.name
    }

    private func deleteCurve() {
        guard let name = selected else { return }
        selected = draft.curves.first { $0.name != name }?.name
        DispatchQueue.main.async {
            draft.curves.removeAll { $0.name == name }
            if draft.mode.kind == .curve && draft.mode.curveName == name { draft.mode = .system }
        }
    }
}

struct CurveEditor: View {
    @Binding var curve: FanCurve
    let currentTemperature: Double?
    let sensors: [SensorReading]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                TextField("Nombre visible", text: $curve.displayName)
                    .textFieldStyle(.roundedBorder)
                SourcePicker(title: "Temperatura de referencia", source: $curve.source, sensors: sensors)

                Chart {
                    ForEach(sortedPoints, id: \.tempC) { point in
                        LineMark(x: .value("°C", point.tempC), y: .value("%", point.percent))
                            .interpolationMethod(.linear)
                        PointMark(x: .value("°C", point.tempC), y: .value("%", point.percent))
                    }
                    if let t = currentTemperature {
                        RuleMark(x: .value("Ahora", t))
                            .foregroundStyle(.orange)
                            .annotation(position: .top) {
                                Text(String(format: "%.0f°", t)).font(.caption2).foregroundStyle(.orange)
                            }
                    }
                }
                .chartXScale(domain: 30...110)
                .chartYScale(domain: 0...100)
                .chartXAxisLabel("Temperatura (°C)")
                .chartYAxisLabel("Velocidad (%)")
                .frame(height: 200)

                Text("Puntos (temperatura → velocidad entre mínimo y máximo del ventilador)")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(curve.points.indices, id: \.self) { i in
                    HStack {
                        Stepper(value: point(i, \.tempC), in: 20...110, step: 1) {
                            Text("\(Int(point(i, \.tempC).wrappedValue)) °C").monospacedDigit().frame(width: 60, alignment: .leading)
                        }
                        Slider(value: point(i, \.percent), in: 0...100, step: 5)
                        Text("\(Int(point(i, \.percent).wrappedValue)) %").monospacedDigit().frame(width: 44, alignment: .trailing)
                        Button {
                            DispatchQueue.main.async {
                                if i < curve.points.count, curve.points.count > 2 { curve.points.remove(at: i) }
                            }
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .disabled(curve.points.count <= 2)
                    }
                }
                Button("Añadir punto") {
                    let last = curve.points.max { $0.tempC < $1.tempC }
                    curve.points.append(CurvePoint(min((last?.tempC ?? 60) + 5, 110), min((last?.percent ?? 50) + 10, 100)))
                }

                Divider()
                Stepper(value: $curve.hysteresisC, in: 0...15, step: 1) {
                    Text("Histéresis: \(Int(curve.hysteresisC)) °C (evita que los ventiladores suban y bajen sin parar)")
                }
                HStack {
                    Text("Aceleración máx.")
                    Slider(value: $curve.rampUpPercentPerSecond, in: 2...100, step: 1)
                    Text("\(Int(curve.rampUpPercentPerSecond)) %/s").monospacedDigit().frame(width: 60)
                }
                HStack {
                    Text("Deceleración máx.")
                    Slider(value: $curve.rampDownPercentPerSecond, in: 1...50, step: 1)
                    Text("\(Int(curve.rampDownPercentPerSecond)) %/s").monospacedDigit().frame(width: 60)
                }
            }
            .padding(.trailing, 8)
        }
    }

    private var sortedPoints: [CurvePoint] { curve.points.sorted { $0.tempC < $1.tempC } }

    /// Bounds-checked binding: rows may be re-rendered once more after a point is removed.
    private func point(_ i: Int, _ field: WritableKeyPath<CurvePoint, Double>) -> Binding<Double> {
        Binding(
            get: { i < curve.points.count ? curve.points[i][keyPath: field] : 0 },
            set: { if i < curve.points.count { curve.points[i][keyPath: field] = $0 } })
    }
}

// MARK: - Auto Boost

struct BoostSettings: View {
    @ObservedObject var model: AppModel
    @State private var draft: [BoostRule] = []
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Las reglas Auto Boost suben los ventiladores cuando un componente se calienta, sea cual sea el modo (también en «Sistema»). Si hay varias activas, gana la de mayor velocidad.")
                .font(.callout).foregroundStyle(.secondary)
            List {
                ForEach($draft) { $rule in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Toggle("", isOn: $rule.enabled).labelsHidden()
                            TextField("Nombre", text: $rule.name).textFieldStyle(.roundedBorder)
                            Button(role: .destructive) {
                                let id = rule.id
                                DispatchQueue.main.async { draft.removeAll { $0.id == id } }
                            } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                        }
                        SourcePicker(title: "Cuando", source: $rule.source, sensors: model.status?.sensors ?? [])
                        HStack {
                            Stepper(value: $rule.triggerC, in: 30...120, step: 1) { Text("llegue a \(Int(rule.triggerC)) °C") }
                            Stepper(value: $rule.releaseC, in: 20...115, step: 1) { Text("hasta bajar a \(Int(rule.releaseC)) °C") }
                        }
                        HStack {
                            Text("Velocidad mínima")
                            Slider(value: $rule.percent, in: 10...100, step: 5)
                            Text("\(Int(rule.percent)) %").monospacedDigit().frame(width: 44)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            HStack {
                Button("Añadir regla") {
                    draft.append(BoostRule(name: "Nueva regla", source: .hottestCPU, triggerC: 85, releaseC: 75, percent: 100))
                }
                Spacer()
                Button("Descartar") { draft = model.config.boostRules }
                Button("Guardar") {
                    var config = model.config
                    config.boostRules = draft
                    model.save(config: config)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.connected)
            }
        }
        .onAppear {
            if !loaded {
                draft = model.config.boostRules
                loaded = true
            }
        }
    }
}

// MARK: - Alerts

struct AlertsSettings: View {
    @ObservedObject var model: AppModel
    @AppStorage("alertsEnabled") private var alertsEnabled = true
    @AppStorage("alertTemperature") private var alertTemperature = 95.0
    @AppStorage("alertCooldownMinutes") private var alertCooldownMinutes = 10.0
    @AppStorage("fanAlertsEnabled") private var fanAlertsEnabled = true

    var body: some View {
        Form {
            Section("Temperatura") {
                Toggle("Avisarme cuando un componente se caliente", isOn: $alertsEnabled)
                Stepper(value: $alertTemperature, in: 60...110, step: 1) {
                    Text("Umbral: \(Int(alertTemperature)) °C")
                }
                .disabled(!alertsEnabled)
                Stepper(value: $alertCooldownMinutes, in: 1...120, step: 1) {
                    Text("No repetir durante \(Int(alertCooldownMinutes)) min")
                }
                .disabled(!alertsEnabled)
            }
            Section("Ventiladores") {
                Toggle("Avisarme si un ventilador parece averiado (no gira o gira muy lento)", isOn: $fanAlertsEnabled)
            }
            Section {
                Button("Enviar notificación de prueba") { model.notifier.sendTest() }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - General

struct GeneralSettings: View {
    @ObservedObject var model: AppModel
    @AppStorage("menuBarItem") private var menuBarItem = "cpu"
    @State private var critical: Double = 100
    @State private var emergencyEnabled = true
    @State private var interval: Double = 2

    var body: some View {
        Form {
            Section("Barra de menús") {
                Picker("Mostrar", selection: $menuBarItem) {
                    Text("Temperatura de la CPU").tag("cpu")
                    Text("Temperatura de la GPU").tag("gpu")
                    Text("RPM del ventilador").tag("fan")
                    Text("CPU + RPM").tag("both")
                }
            }
            Section("Seguridad") {
                Toggle("Modo de emergencia (ventiladores al máximo)", isOn: $emergencyEnabled)
                Stepper(value: $critical, in: 60...120, step: 1) {
                    Text("Temperatura crítica: \(Int(critical)) °C")
                }
                .disabled(!emergencyEnabled)
                Text("Al pasar a modo Sistema, detener el helper o dormir el Mac, los ventiladores vuelven a macOS. Cerrar la app no cambia el modo: lo mantiene el helper.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Muestreo") {
                Stepper(value: $interval, in: 1...10, step: 1) {
                    Text("Leer sensores cada \(Int(interval)) s")
                }
                Button("Volver a buscar sensores") { model.rediscoverSensors() }
                    .disabled(!model.connected)
            }
            Section {
                Button("Guardar") {
                    var config = model.config
                    config.safety.criticalC = critical
                    config.safety.emergencyMaxEnabled = emergencyEnabled
                    config.pollIntervalSeconds = interval
                    model.save(config: config)
                }
                .disabled(!model.connected)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            critical = model.config.safety.criticalC
            emergencyEnabled = model.config.safety.emergencyMaxEnabled
            interval = model.config.pollIntervalSeconds
        }
    }
}

// MARK: - Helper

struct HelperSettings: View {
    @ObservedObject var model: AppModel
    @State private var message: String?
    @State private var working = false

    var body: some View {
        Form {
            Section("Estado") {
                LabeledContent("Helper instalado", value: HelperInstaller.isInstalled ? "Sí" : "No")
                LabeledContent("Daemon en marcha", value: model.connected ? "Sí" : "No")
                if let method = model.status?.unlockMethod {
                    LabeledContent("Método de control", value: method)
                }
                LabeledContent("Mac", value: "\(SystemInfo.cpuBrand()) · \(SystemInfo.modelIdentifier())")
                LabeledContent("Versión", value: BrisaVersion.current)
            }
            Section("Instalación") {
                Text("El helper (brisad) es un pequeño servicio que corre como root y es el único que escribe en el SMC. La app y la CLI le hablan por un socket local.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(HelperInstaller.isInstalled ? "Reinstalar / actualizar" : "Instalar helper") { run(install: true) }
                    Button("Desinstalar", role: .destructive) { run(install: false) }
                        .disabled(!HelperInstaller.isInstalled)
                    if working { ProgressView().controlSize(.small) }
                }
                if let message { Text(message).font(.caption) }
            }
        }
        .formStyle(.grouped)
    }

    private func run(install: Bool) {
        working = true
        message = nil
        DispatchQueue.global().async {
            let result = Result {
                if install { try HelperInstaller.install() } else { try HelperInstaller.uninstall() }
            }
            DispatchQueue.main.async {
                working = false
                switch result {
                case .success: message = install ? "Helper instalado." : "Helper desinstalado; los ventiladores vuelven a macOS."
                case .failure(let error): message = "Error: \(error)"
                }
                model.refresh()
            }
        }
    }
}

// MARK: - About

struct AboutView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Brisa \(BrisaVersion.current)").font(.title2.bold())
            Text("Control de ventiladores y monitor térmico open source para Macs con Apple Silicon. Licencia MIT.")
            Text("Escrito desde cero. Agradecimientos a los proyectos open source que documentaron cómo funciona el SMC en Apple Silicon: Stats (exelban), macfanctl (2dubu), CurveFan, agoodkind/macos-smc-fan y MenuMeters. Ver CREDITS.md.")
                .font(.callout).foregroundStyle(.secondary)
            Text("Aviso: modificar los ventiladores es responsabilidad tuya. Brisa limita las velocidades al rango que reporta el propio hardware y devuelve el control a macOS al detenerse o antes de dormir.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .padding()
    }
}
