import Foundation
import SMCKit

// Small CLI used by the app for privileged writes. Only touches fan keys.
// Usage:
//   smcfan list
//   smcfan keys [prefix]
//   smcfan auto <fan|all>
//   smcfan set <fan> <rpm>

func die(_ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(1)
}

let args = CommandLine.arguments.dropFirst()
guard let cmd = args.first else { die("usage: smcfan list | keys [prefix] | auto <fan|all> | set <fan> <rpm>") }
let smc: SMC
do { smc = try SMC() } catch { die("\(error)") }
let fanCount = Int(smc.double("FNum") ?? 0)

func fanIndex(_ s: String?) -> Int {
    guard let s, let i = Int(s), i >= 0, i < fanCount else { die("invalid fan index (have \(fanCount) fans)") }
    return i
}

/// Puts the fan into forced/manual mode. On Apple Silicon the SMC may refuse
/// mode changes until the "Ftst" (fan test) unlock key is set.
func enterManual(_ i: Int) throws {
    let modeKey = "F\(i)Md"
    if (try? smc.write(modeKey, value: 1)) != nil { return }
    if (try? smc.read("Ftst")) != nil { try? smc.write("Ftst", value: 1) }
    for _ in 0..<40 {
        if (try? smc.write(modeKey, value: 1)) != nil { return }
        usleep(250_000)
    }
    try smc.write(modeKey, value: 1)
}

func setAuto(_ i: Int) throws {
    try smc.write("F\(i)Md", value: 0)
}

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
    case "auto":
        let target = args.dropFirst().first
        let fans = target == "all" ? Array(0..<fanCount) : [fanIndex(target)]
        // Only fans that are actually in manual mode; the SMC rejects writes otherwise.
        for i in fans where smc.double("F\(i)Md") == 1 { try setAuto(i) }
        // Clear the unlock only when no fan is left in manual mode, otherwise
        // the other fans would be thrown back to system control too.
        let anyManual = (0..<fanCount).contains { smc.double("F\($0)Md") == 1 }
        if !anyManual, (try? smc.read("Ftst")) != nil { try? smc.write("Ftst", value: 0) }
        print("ok")
    case "set":
        let i = fanIndex(args.dropFirst().first)
        guard let rpm = Double(args.dropFirst(2).first ?? "") else { die("missing rpm") }
        let mn = smc.double("F\(i)Mn") ?? 0, mx = smc.double("F\(i)Mx") ?? 6000
        let clamped = max(mn, min(mx, rpm))
        try enterManual(i)
        try smc.write("F\(i)Tg", value: clamped)
        print("ok \(Int(clamped))")
    default:
        die("unknown command \(cmd)")
    }
} catch {
    die("\(error)")
}
