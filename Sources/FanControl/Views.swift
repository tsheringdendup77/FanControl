import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) var model

    var body: some View {
        VStack(spacing: 0) {
            if !model.helperInstalled {
                HelperBanner()
            }
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Fans").font(.headline)
                    ScrollView {
                        VStack(spacing: 12) {
                            if model.fans.isEmpty {
                                Text("No fans found. This Mac may be fanless.").foregroundStyle(.secondary)
                            }
                            ForEach(model.fans) { fan in FanCard(fan: fan) }
                        }
                    }
                    HStack {
                        Button("All Auto") { model.setAllAuto() }
                        Button("All Max") { model.setAllMax() }
                    }
                    .disabled(!model.helperInstalled)
                }
                .padding(16)
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Sensors").font(.headline)
                    ForEach(model.sensors) { s in
                        HStack {
                            Text(s.name)
                            Spacer()
                            Text(s.value.map { String(format: "%.0f °C", $0) } ?? "—")
                                .monospacedDigit()
                                .foregroundStyle(tempColor(s.value))
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
                .frame(minWidth: 230, idealWidth: 260, maxWidth: 320, maxHeight: .infinity, alignment: .topLeading)
            }
            if model.safetyActive {
                Label("Over \(Int(AppModel.safetyTemp)) °C — fans forced to max for safety", systemImage: "thermometer.high")
                    .font(.caption).foregroundStyle(.orange).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let err = model.lastError {
                Text(err).font(.caption).foregroundStyle(.red).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 660, idealWidth: 720, minHeight: 600, idealHeight: 640)
    }
}

func tempColor(_ t: Double?) -> Color {
    guard let t else { return .secondary }
    return t >= 85 ? .red : t >= 70 ? .orange : .primary
}

struct HelperBanner: View {
    @Environment(AppModel.self) var model
    var body: some View {
        HStack {
            Image(systemName: "lock.shield")
            Text("Changing fan speeds needs a one-time helper install (admin password).")
            Spacer()
            Button("Install Helper") { model.installHelper() }.buttonStyle(.borderedProminent)
        }
        .padding(10)
        .background(.yellow.opacity(0.15))
    }
}

struct FanCard: View {
    @Environment(AppModel.self) var model
    let fan: FanState

    var body: some View {
        let binding = Binding<FanConfig>(
            get: { model.config(fan.id) },
            set: { model.configs[fan.id] = $0 }
        )
        let cfg = binding.wrappedValue

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "fan")
                    .rotationEffect(.degrees(fan.actual > 0 ? 360 : 0))
                    .animation(fan.actual > 0 ? .linear(duration: max(0.2, 2000 / fan.actual)).repeatForever(autoreverses: false) : .default, value: fan.actual > 0)
                Text(fan.name).bold()
                Spacer()
                Text("\(Int(fan.actual)) RPM").monospacedDigit().font(.title3)
            }
            ProgressView(value: min(max(fan.actual, 0), fan.max), total: fan.max)
            Text("Range \(Int(fan.min))–\(Int(fan.max)) RPM" + (fan.smcMode == 1 ? " · manual" : " · system"))
                .font(.caption).foregroundStyle(.secondary)

            Picker("Mode", selection: binding.mode) {
                ForEach(FanMode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(!model.helperInstalled)

            switch cfg.mode {
            case .auto:
                Text("Controlled by macOS.").font(.caption).foregroundStyle(.secondary)
            case .fixed:
                HStack {
                    Slider(value: binding.rpm, in: fan.min...max(fan.min + 1, fan.max), step: 50)
                    Text("\(Int(cfg.rpm))").monospacedDigit().frame(width: 50, alignment: .trailing)
                }
            case .sensor:
                Picker("Sensor", selection: binding.sensorID) {
                    ForEach(model.sensors) { Text($0.name).tag($0.id) }
                }
                Stepper("Start increasing at \(Int(cfg.startTemp)) °C", value: binding.startTemp, in: 20...(cfg.maxTemp - 5), step: 1)
                Stepper("Full speed at \(Int(cfg.maxTemp)) °C", value: binding.maxTemp, in: (cfg.startTemp + 5)...105, step: 1)
                if let t = model.temperature(cfg.sensorID), let rpm = model.desiredRPM(fan) {
                    Text("Now \(Int(t)) °C → \(Int(rpm)) RPM").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.5)))
    }
}

struct MenuView: View {
    @Environment(AppModel.self) var model
    @Environment(\.openWindow) var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.fans) { fan in
                HStack {
                    Text(fan.name)
                    Spacer()
                    Text("\(Int(fan.actual)) RPM").monospacedDigit()
                    Text(model.config(fan.id).mode.label).font(.caption).foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
                }
            }
            Divider()
            ForEach(model.sensors.prefix(4)) { s in
                HStack {
                    Text(s.name)
                    Spacer()
                    Text(s.value.map { String(format: "%.0f °C", $0) } ?? "—").monospacedDigit().foregroundStyle(tempColor(s.value))
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    PresetButton(title: "Auto", active: model.isAllAuto) { model.setAllAuto() }
                    PresetButton(title: "Custom · \(Int(model.customRPM))", active: model.isAll(rpm: model.customRPM) && !model.isAllMax) {
                        model.setAllFixed(model.customRPM)
                    }
                    PresetButton(title: "Max", active: model.isAllMax) { model.setAllMax() }
                }
                HStack {
                    Text("Custom").font(.caption).foregroundStyle(.secondary)
                    Slider(value: Binding(get: { model.customRPM }, set: { model.customRPM = ($0 / 100).rounded() * 100 }),
                           in: model.customRange)
                    TextField("RPM", value: Binding(get: { model.customRPM },
                                                    set: { model.customRPM = min(model.customRange.upperBound, max(model.customRange.lowerBound, $0)) }),
                              format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 60)
                        .multilineTextAlignment(.trailing)
                }
            }
            .disabled(!model.helperInstalled)
            if !model.helperInstalled {
                Text("Install the helper in the main window to change speeds.").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button("Open FanControl…") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(12)
        .frame(width: 320)
    }
}

struct PresetButton: View {
    let title: String
    let active: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(active ? .accentColor : .gray.opacity(0.35))
        .controlSize(.large)
    }
}
