import Foundation
import SMCKit
import Observation
import AppKit

enum FanMode: String, Codable, CaseIterable, Identifiable {
    case auto, fixed, sensor
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Auto"
        case .fixed: return "Constant RPM"
        case .sensor: return "Sensor-based"
        }
    }
}

struct FanConfig: Codable, Equatable {
    var mode: FanMode = .auto
    var rpm: Double = 3000
    var sensorID: String = "cpu"
    var startTemp: Double = 50
    var maxTemp: Double = 85
}

struct FanState: Identifiable {
    let id: Int
    var actual: Double = 0
    var min: Double = 0
    var max: Double = 6000
    var target: Double = 0
    var smcMode: Int = 0
    var name: String { id == 0 ? "Left fan" : id == 1 ? "Right fan" : "Fan \(id + 1)" }
}

struct Sensor: Identifiable {
    let id: String
    let name: String
    let keys: [String]
    let useMax: Bool
    var value: Double?
}

/// Sensor groups for Apple Silicon Macs. Missing keys are simply skipped.
private let sensorGroups: [(id: String, name: String, match: (String) -> Bool, useMax: Bool)] = [
    ("cpu", "CPU (hottest core)", { $0.hasPrefix("Tp") }, true),
    ("gpu", "GPU (hottest)", { $0.hasPrefix("Tg") }, true),
    ("ssd", "SSD", { $0 == "TH0x" || $0 == "TH0a" }, true),
    ("battery", "Battery", { ["TB0T", "TB1T", "TB2T"].contains($0) }, false),
    ("wifi", "Wi-Fi module", { $0 == "TW0P" }, true),
    ("cpu-intel", "CPU Proximity", { ["TC0P", "TC0D", "TC0E", "TC0F"].contains($0) }, true),
    ("gpu-intel", "GPU Proximity", { ["TG0P", "TG0D"].contains($0) }, true),
]

@MainActor
@Observable
final class AppModel {
    var fans: [FanState] = []
    var sensors: [Sensor] = []
    var configs: [Int: FanConfig] = [:] { didSet { save(); applyControl(force: true) } }
    var helperInstalled = Helper.isInstalled
    /// Saved "Custom" speed applied to all fans from the menu bar.
    var customRPM: Double = UserDefaults.standard.object(forKey: "customRPM") as? Double ?? 3500 {
        didSet {
            UserDefaults.standard.set(customRPM, forKey: "customRPM")
            if isAll(rpm: oldValue) { setAllFixed(customRPM) }
        }
    }
    var lastError: String?

    @ObservationIgnored private var smc: SMC?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastSent: [Int: Double] = [:]   // -1 means "auto sent"
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var inFlight: Set<Int> = []        // fans with a helper call running
    @ObservationIgnored private let helper = HelperConnection()
    /// Above this temperature every manually controlled fan runs at max.
    static let safetyTemp: Double = 100
    static let safetyRelease: Double = 90
    var safetyActive = false
    @ObservationIgnored private var hotTicks = 0

    init() {
        do { smc = try SMC() } catch { lastError = "\(error)" }
        discoverSensors()
        loadConfigs()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
                self?.applyControl(force: false)
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lastSent = [:]; self?.applyControl(force: true) }
        }
    }

    // MARK: Reading

    private func discoverSensors() {
        guard let smc else { return }
        let tempKeys = smc.allKeys().filter { k in
            k.hasPrefix("T") && (try? smc.read(k))?.type == "flt "
        }
        sensors = sensorGroups.compactMap { g in
            let keys = tempKeys.filter(g.match)
            return keys.isEmpty ? nil : Sensor(id: g.id, name: g.name, keys: keys, useMax: g.useMax)
        }
    }

    func refresh() {
        guard let smc else { return }
        let n = Int(smc.double("FNum") ?? 0)
        fans = (0..<n).map { i in
            FanState(id: i,
                     actual: smc.double("F\(i)Ac") ?? 0,
                     min: smc.double("F\(i)Mn") ?? 0,
                     max: smc.double("F\(i)Mx") ?? 6000,
                     target: smc.double("F\(i)Tg") ?? 0,
                     smcMode: Int(smc.double("F\(i)Md") ?? 0))
        }
        for idx in sensors.indices {
            let vals = sensors[idx].keys.compactMap { smc.double($0) }.filter { $0 > 5 && $0 < 130 }
            sensors[idx].value = vals.isEmpty ? nil
                : sensors[idx].useMax ? vals.max() : vals.reduce(0, +) / Double(vals.count)
        }
    }

    func temperature(_ id: String) -> Double? { sensors.first { $0.id == id }?.value }

    // MARK: Control

    func config(_ fan: Int) -> FanConfig { configs[fan] ?? FanConfig() }

    func desiredRPM(_ fan: FanState) -> Double? {
        let c = config(fan.id)
        if c.mode != .auto, safetyActive { return fan.max }
        switch c.mode {
        case .auto: return nil
        case .fixed: return c.rpm
        case .sensor:
            guard let t = temperature(c.sensorID) else { return fan.max }  // fail safe: full speed
            let span = Swift.max(1, c.maxTemp - c.startTemp)
            let frac = Swift.min(1, Swift.max(0, (t - c.startTemp) / span))
            return fan.min + (fan.max - fan.min) * frac
        }
    }

    func applyControl(force: Bool) {
        guard loaded, helperInstalled else { return }
        guard ensureHelper() else { return }
        helper.send("ping")   // heartbeat for the helper's watchdog

        // Thermal safety: on after two readings (~4 s) at >= 100 °C, off below 90 °C.
        // (The helper enforces the same rule on its own.)
        let hottest = sensors.filter { ["cpu", "gpu", "cpu-intel", "gpu-intel"].contains($0.id) }.compactMap(\.value).max() ?? 0
        hotTicks = hottest >= Self.safetyTemp ? hotTicks + 1 : 0
        if hotTicks >= 2 { safetyActive = true } else if hottest < Self.safetyRelease { safetyActive = false }

        for fan in fans where !inFlight.contains(fan.id) {
            if let rpm = desiredRPM(fan) {
                let rounded = (rpm / 50).rounded() * 50
                let prev = lastSent[fan.id]
                let drifted = fan.smcMode != 1   // e.g. SMC reset it after sleep
                if force || drifted || prev == nil || prev == -1 || abs(prev! - rounded) >= 50 {
                    lastSent[fan.id] = rounded
                    send(fan.id, "set \(fan.id) \(Int(rounded))")
                }
            } else if let prev = lastSent[fan.id], prev != -1 {
                lastSent[fan.id] = -1
                send(fan.id, "auto \(fan.id)")
            } else if lastSent[fan.id] == nil, fan.smcMode == 1 {
                // Left in manual mode by a previous crash/force-quit: hand it back.
                lastSent[fan.id] = -1
                send(fan.id, "auto \(fan.id)")
            }
        }
    }

    /// Starts the watchdog helper if needed. Returns false if it can't run.
    private func ensureHelper() -> Bool {
        if helper.isRunning { return true }
        helper.onLine = { [weak self] line in self?.handleHelperLine(line) }
        helper.onExit = { [weak self] killed in
            guard let self else { return }
            self.inFlight.removeAll()
            self.lastSent = [:]   // helper restored auto on exit; re-apply on next tick
            if killed { self.lastError = Helper.killedMessage; self.helperInstalled = false }
        }
        do { try helper.start(); return true } catch {
            lastError = "\(error)"
            return false
        }
    }

    private func handleHelperLine(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
        guard let kind = parts.first else { return }
        switch kind {
        case "ok":
            // "ok set <fan> <rpm>" / "ok auto <fan|all>"
            if parts.count > 2, let fan = Int(parts[2].split(separator: " ").first ?? "") { inFlight.remove(fan) }
            if parts.count > 2, parts[2] == "all" { inFlight.removeAll() }
            lastError = nil
        case "err":
            // "err <fan> <message>"
            if parts.count > 1, let fan = Int(parts[1]) { inFlight.remove(fan); lastSent[fan] = nil }
            lastError = parts.count > 2 ? parts[2] : line
        default:
            break   // "info …" lines
        }
    }

    private func send(_ fan: Int, _ command: String) {
        inFlight.insert(fan)
        if !helper.send(command) { inFlight.remove(fan); lastSent[fan] = nil }
    }

    func setAllAuto() {
        var c = configs
        for f in fans { c[f.id, default: FanConfig()].mode = .auto }
        configs = c
    }

    func setAllMax() {
        var c = configs
        for f in fans { c[f.id, default: FanConfig()].mode = .fixed; c[f.id]!.rpm = f.max }
        configs = c
    }

    func setAllFixed(_ rpm: Double) {
        var c = configs
        for f in fans {
            c[f.id, default: FanConfig()].mode = .fixed
            c[f.id]!.rpm = Swift.min(f.max, Swift.max(f.min, rpm))
        }
        configs = c
    }

    /// True when every fan is in Constant RPM mode at this speed.
    func isAll(rpm: Double) -> Bool {
        !fans.isEmpty && fans.allSatisfy {
            let c = config($0.id)
            return c.mode == .fixed && abs(c.rpm - Swift.min($0.max, Swift.max($0.min, rpm))) < 1
        }
    }

    var isAllAuto: Bool { fans.allSatisfy { config($0.id).mode == .auto } }
    var isAllMax: Bool { !fans.isEmpty && fans.allSatisfy { config($0.id).mode == .fixed && config($0.id).rpm >= $0.max } }
    var customRange: ClosedRange<Double> {
        let lo = fans.map(\.min).max() ?? 1000, hi = fans.map(\.max).min() ?? 6000
        return lo...Swift.max(lo + 100, hi)
    }

    /// Called on quit: hand fans back to macOS.
    func restoreAuto() {
        if helper.isRunning { helper.stop() }
        else if helperInstalled { _ = Helper.runOnce(["auto", "all"]) }
    }

    func installHelper() {
        do {
            try Helper.install()
            helperInstalled = Helper.isInstalled
            lastError = nil
            lastSent = [:]
            applyControl(force: true)
        } catch {
            lastError = "\(error)"
        }
    }

    // MARK: Persistence

    private func save() {
        if let d = try? JSONEncoder().encode(configs) { UserDefaults.standard.set(d, forKey: "fanConfigs") }
    }

    private func loadConfigs() {
        if let d = UserDefaults.standard.data(forKey: "fanConfigs"),
           let c = try? JSONDecoder().decode([Int: FanConfig].self, from: d) {
            configs = c
        }
        loaded = true
        applyControl(force: true)
    }
}
