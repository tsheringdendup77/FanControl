import Foundation
import SMCKit

// Privileged fan helper (installed setuid root).
//
//   smcfan list                 show fans
//   smcfan keys [prefix]        dump SMC keys (read-only)
//   smcfan set <fan> <rpm>      one-shot manual speed (real root/sudo only)
//   smcfan auto <fan|all>       one-shot return to system control
//   smcfan serve                watchdog mode used by the app (see below)
//
// Hardware-safety rules enforced here, independent of the app:
//   * Only the keys F<n>Md, F<n>Tg and Ftst can ever be written.
//   * Speeds are clamped to the fan's own SMC-reported min/max; if that range
//     can't be read or looks wrong, nothing is written.
//   * In serve mode, fans are handed back to macOS when the app exits, crashes,
//     is force-quit, or stops sending heartbeats for 10 s, and manual fans are
//     forced to max while the CPU/GPU stays at or above 100 °C (or no
//     temperature can be read at all).

setvbuf(stdout, nil, _IOLBF, 0)

func die(_ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(1)
}

let smc: SMC
do { smc = try SMC() } catch { die("\(error)") }
let fanCount = Int(smc.double("FNum") ?? 0)

struct HelperError: Error, CustomStringConvertible { let description: String }

// MARK: Safe write layer

/// The only SMC keys this program is allowed to write.
func isAllowedKey(_ key: String) -> Bool {
    if key == "Ftst" { return true }
    let c = Array(key)
    guard c.count == 4, c[0] == "F", let n = c[1].wholeNumberValue, c[1].isASCII else { return false }
    return n < fanCount && (key.hasSuffix("Md") || key.hasSuffix("Tg"))
}

func safeWrite(_ key: String, _ value: Double) throws {
    guard isAllowedKey(key) else { throw HelperError(description: "refusing to write non-fan key \(key)") }
    try smc.write(key, value: value)
}

func fanIndex(_ s: String?) throws -> Int {
    guard let s, let i = Int(s), i >= 0, i < fanCount else { throw HelperError(description: "invalid fan index (have \(fanCount) fans)") }
    return i
}

/// The fan's own supported range, or nil if it can't be trusted.
func fanRange(_ i: Int) -> ClosedRange<Double>? {
    guard let mn = smc.double("F\(i)Mn"), let mx = smc.double("F\(i)Mx"),
          mn > 0, mx > mn, mx <= 20000 else { return nil }
    return mn...mx
}

func isManual(_ i: Int) -> Bool { smc.double("F\(i)Md") == 1 }

/// Puts the fan into manual mode. On Apple Silicon the SMC refuses mode
/// changes until the "Ftst" unlock key is set.
func enterManual(_ i: Int) throws {
    let modeKey = "F\(i)Md"
    if (try? safeWrite(modeKey, 1)) != nil { return }
    if (try? smc.read("Ftst")) != nil { try? safeWrite("Ftst", 1) }
    for _ in 0..<40 {
        if (try? safeWrite(modeKey, 1)) != nil { return }
        usleep(250_000)
    }
    try safeWrite(modeKey, 1)
}

@discardableResult
func setRPM(_ i: Int, _ rpm: Double) throws -> Double {
    guard rpm.isFinite else { throw HelperError(description: "invalid rpm") }
    guard let range = fanRange(i) else { throw HelperError(description: "fan \(i) reports an invalid speed range; not changing it") }
    let clamped = min(range.upperBound, max(range.lowerBound, rpm))
    try enterManual(i)
    try safeWrite("F\(i)Tg", clamped)
    return clamped
}

func setAuto(_ targets: [Int]) throws {
    for i in targets where isManual(i) { try safeWrite("F\(i)Md", 0) }
    // Clear the unlock only once no fan is left in manual mode.
    if !(0..<fanCount).contains(where: isManual), (try? smc.read("Ftst")) != nil {
        try? safeWrite("Ftst", 0)
    }
}

func restoreAll() { try? setAuto(Array(0..<fanCount)) }

// MARK: Thermal guard

let guardTemp = 100.0        // Apple Silicon cores normally run in the 90s under load
let guardRelease = 90.0
let guardSustain = 3         // consecutive 1 s samples at/above guardTemp before acting
let intelKeys: Set = ["TC0P", "TC0D", "TC0E", "TC0F", "TG0P", "TG0D"]
let guardKeys: [String] = {
    let all = smc.allKeys().filter { $0.hasPrefix("T") && smc.double($0) != nil }
    let known = all.filter { $0.hasPrefix("Tp") || $0.hasPrefix("Tg") || intelKeys.contains($0) }
    // Unknown Mac model: fall back to every temperature sensor rather than none.
    return known.isEmpty ? all : known
}()
func hottest() -> Double? {
    guardKeys.compactMap { smc.double($0) }.filter { $0 > 5 && $0 < 150 }.max()
}

// MARK: Serve (watchdog) mode

nonisolated(unsafe) var gotSignal: Int32 = 0

/// Thread-safe hand-off of stdin data from the reader thread (nil = EOF).
final class Inbox: @unchecked Sendable {
    private let cond = NSCondition()
    private var items: [Data] = []
    private var eof = false
    func push(_ d: Data?) {
        cond.lock()
        if let d { items.append(d) } else { eof = true }
        cond.signal()
        cond.unlock()
    }
    func wait(timeout: TimeInterval) -> ([Data], Bool) {
        cond.lock(); defer { cond.unlock() }
        if items.isEmpty && !eof { _ = cond.wait(until: Date().addingTimeInterval(timeout)) }
        let out = items; items = []
        return (out, eof)
    }
}

func serve() -> Never {
    signal(SIGTERM) { _ in gotSignal = 1 }
    signal(SIGINT) { _ in gotSignal = 1 }
    signal(SIGHUP) { _ in gotSignal = 1 }
    signal(SIGPIPE, SIG_IGN)

    let heartbeatTimeout: TimeInterval = 10
    var lastHeard = Date()
    var released = false          // fans were handed back after a missed heartbeat
    var guardActive = false
    var hotSamples = 0
    var buffer = Data()

    func shutdown(_ why: String) -> Never {
        restoreAll()
        FileHandle.standardError.write("smcfan: \(why), fans returned to system control\n".data(using: .utf8)!)
        exit(0)
    }

    func reply(_ s: String) { print(s) }

    func handle(_ line: String) {
        let parts = line.split(separator: " ").map(String.init)
        guard let cmd = parts.first else { return }
        do {
            switch cmd {
            case "ping":
                break
            case "set":
                let i = try fanIndex(parts.dropFirst().first)
                guard let rpm = Double(parts.dropFirst(2).first ?? "") else { throw HelperError(description: "missing rpm") }
                let target = guardActive ? (fanRange(i)?.upperBound ?? rpm) : rpm
                let applied = try setRPM(i, target)
                reply("ok set \(i) \(Int(applied))")
            case "auto":
                let t = parts.dropFirst().first
                if t == "all" { try setAuto(Array(0..<fanCount)); reply("ok auto all") }
                else { let i = try fanIndex(t); try setAuto([i]); reply("ok auto \(i)") }
            default:
                throw HelperError(description: "unknown command \(cmd)")
            }
        } catch {
            reply("err \(parts.dropFirst().first ?? "-") \(error)")
        }
    }

    // Read stdin on its own thread with blocking read(), which reliably reports
    // EOF for pipes and FIFOs (poll() does not report hang-up on FIFOs on macOS).
    let inbox = Inbox()
    Thread.detachNewThread {
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(STDIN_FILENO, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { inbox.push(nil); return }
            inbox.push(Data(chunk[0..<n]))
        }
    }

    while true {
        if gotSignal != 0 { shutdown("terminated") }

        let (chunks, eof) = inbox.wait(timeout: 1)
        if !chunks.isEmpty {
            for c in chunks { buffer.append(c) }
            lastHeard = Date()
            if released { released = false; reply("info heartbeat resumed") }
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...nl)
                handle(line.trimmingCharacters(in: .whitespaces))
            }
        }
        if eof { shutdown("app disconnected") }       // app quit, crashed or was killed

        // Heartbeat: if the app hangs, give the fans back to macOS.
        if !released, Date().timeIntervalSince(lastHeard) > heartbeatTimeout {
            restoreAll()
            released = true
            reply("info app not responding, fans returned to system control")
        }

        // Thermal guard: manual fans go to max while hot (with hysteresis).
        // If no temperature can be read at all, assume the worst.
        do {
            let t = hottest() ?? .infinity
            hotSamples = t >= guardTemp ? hotSamples + 1 : 0
            if hotSamples >= guardSustain, !guardActive {
                guardActive = true
                reply(t.isFinite ? "info thermal guard on at \(Int(t)) C" : "info thermal guard on: no temperature readings")
            } else if t < guardRelease, guardActive {
                guardActive = false
                reply("info thermal guard off")
            }
            if guardActive {
                for i in 0..<fanCount where isManual(i) {
                    if let mx = fanRange(i)?.upperBound, (smc.double("F\(i)Tg") ?? 0) < mx { try? safeWrite("F\(i)Tg", mx) }
                }
            }
        }
    }
}

// MARK: CLI

let args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else { die("usage: smcfan list | keys [prefix] | set <fan> <rpm> | auto <fan|all> | serve") }

do {
    switch cmd {
    case "list":
        print("fans \(fanCount)")
        for i in 0..<fanCount {
            let f = { (k: String) in smc.double("F\(i)\(k)").map { String(Int($0.rounded())) } ?? "?" }
            print("fan \(i) actual=\(f("Ac")) min=\(f("Mn")) max=\(f("Mx")) target=\(f("Tg")) mode=\(f("Md"))")
        }
    case "keys":
        let prefix = args.dropFirst().first ?? ""
        for k in smc.allKeys() where k.hasPrefix(prefix) {
            if let v = try? smc.read(k) {
                print("\(k) [\(v.type)] \(v.double.map { String(format: "%.2f", $0) } ?? v.bytes.map { String(format: "%02x", $0) }.joined())")
            }
        }
    case "set":
        // An unwatched one-shot change could leave fans in manual mode forever
        // with no thermal guard, so only real root (sudo) may do it. Everyone
        // else must use `serve`, which is watched and auto-restores.
        guard getuid() == 0 else { die("one-shot 'set' requires sudo; use 'smcfan serve' (fans auto-restore when it exits)") }
        let i = try fanIndex(args.dropFirst().first)
        guard let rpm = Double(args.dropFirst(2).first ?? "") else { die("missing rpm") }
        print("ok \(Int(try setRPM(i, rpm)))")
    case "auto":
        let t = args.dropFirst().first
        try setAuto(t == "all" ? Array(0..<fanCount) : [try fanIndex(t)])
        print("ok")
    case "serve":
        serve()
    default:
        die("unknown command \(cmd)")
    }
} catch {
    die("\(error)")
}
