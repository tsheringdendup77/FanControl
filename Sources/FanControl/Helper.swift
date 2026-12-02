import Foundation

/// The privileged helper is the `smcfan` CLI installed setuid-root, since
/// writing SMC keys requires root.
enum Helper {
    static let installedPath = "/Library/Application Support/FanControl/smcfan"
    static var bundledPath: String? { Bundle.main.path(forResource: "smcfan", ofType: nil) }

    static var isInstalled: Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: installedPath),
              (attrs[.ownerAccountID] as? NSNumber)?.intValue == 0,
              let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue, perms & 0o4000 != 0
        else { return false }
        // Reinstall if the bundled copy differs (app was updated).
        if let b = bundledPath, let a = FileManager.default.contents(atPath: b),
           let i = FileManager.default.contents(atPath: installedPath), a != i { return false }
        return true
    }

    struct InstallError: Error, CustomStringConvertible { let description: String }

    static func install() throws {
        guard let src = bundledPath else { throw InstallError(description: "Helper missing from app bundle") }
        let dir = (installedPath as NSString).deletingLastPathComponent
        // Write a new file and rename it into place. Overwriting a signed binary in
        // place makes the kernel reject its pages (SIGKILL, "cs_invalid_page").
        let tmp = installedPath + ".new"
        let sh = "mkdir -p '\(dir)' && rm -f '\(tmp)' && cp '\(src)' '\(tmp)' && chown root:wheel '\(tmp)' && chmod 4755 '\(tmp)' && mv -f '\(tmp)' '\(installedPath)'"
        let script = "do shell script \"\(sh.replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges with prompt \"FanControl needs to install a helper to change fan speeds.\""
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        if let err { throw InstallError(description: (err[NSAppleScript.errorMessage] as? String) ?? "Install cancelled") }
    }

    static let killedMessage = "The helper was blocked by macOS. Click Install Helper to reinstall it."

    private static let queue = DispatchQueue(label: "fancontrol.helper")

    static func run(_ args: [String], completion: @escaping @Sendable (String?) -> Void) {
        queue.async { completion(runSync(args)) }
    }

    /// Returns nil on success, otherwise an error message.
    @discardableResult
    static func runSync(_ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: installedPath)
        p.arguments = args
        let errPipe = Pipe()
        p.standardError = errPipe
        p.standardOutput = Pipe()
        do { try p.run() } catch { return "\(error)" }
        p.waitUntilExit()
        if p.terminationReason == .uncaughtSignal { return killedMessage }
        if p.terminationStatus == 0 { return nil }
        let msg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return msg.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
