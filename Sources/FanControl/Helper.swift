import Foundation

/// The privileged helper is the `smcfan` CLI installed setuid-root, since
/// writing SMC keys requires root. The app keeps one `smcfan serve` process
/// running; it acts as a watchdog that hands fans back to macOS if the app
/// quits, crashes, is force-quit or hangs.
enum Helper {
    static let installedPath = "/Library/Application Support/FanControl/smcfan"
    static var bundledPath: String? { Bundle.main.path(forResource: "smcfan", ofType: nil) }
    static let killedMessage = "The helper was blocked by macOS. Click Install Helper to reinstall it."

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

    /// POSIX shell single-quoting: safe for any path, including ones containing quotes.
    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// An AppleScript string literal with backslashes and quotes escaped.
    static func appleScriptString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    struct InstallError: Error, CustomStringConvertible { let description: String }

    static func install() throws {
        guard let src = bundledPath else { throw InstallError(description: "Helper missing from app bundle") }
        let dir = (installedPath as NSString).deletingLastPathComponent
        // Write a new file and rename it into place. Overwriting a signed binary in
        // place makes the kernel reject its pages (SIGKILL, "cs_invalid_page").
        let tmp = installedPath + ".new"
        let q = shellQuote
        let sh = "mkdir -p \(q(dir)) && rm -f \(q(tmp)) && cp \(q(src)) \(q(tmp)) && chown root:wheel \(q(tmp)) && chmod 4755 \(q(tmp)) && mv -f \(q(tmp)) \(q(installedPath))"
        let script = "do shell script \(appleScriptString(sh)) with administrator privileges with prompt \"FanControl needs to install a helper to change fan speeds.\""
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        if let err { throw InstallError(description: (err[NSAppleScript.errorMessage] as? String) ?? "Install cancelled") }
    }
}

/// A long-running `smcfan serve` process. Commands go in on stdin, replies come
/// back on stdout as lines: "ok <cmd> <fan> …", "err <fan> <message>", "info …".
final class HelperConnection: @unchecked Sendable {
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private let lock = NSLock()

    /// Called on the main queue with each reply line.
    var onLine: (@MainActor (String) -> Void)?
    /// Called on the main queue when the helper exits unexpectedly (true = killed by a signal).
    var onExit: (@MainActor (_ killed: Bool) -> Void)?

    var isRunning: Bool { lock.withLock { process?.isRunning ?? false } }

    func start() throws {
        lock.lock(); defer { lock.unlock() }
        if process?.isRunning == true { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Helper.installedPath)
        p.arguments = ["serve"]
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard let self, !data.isEmpty else { return }
            self.consume(data)
        }
        p.terminationHandler = { [weak self] proc in
            outPipe.fileHandleForReading.readabilityHandler = nil
            let killed = proc.terminationReason == .uncaughtSignal
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.onExit?(killed) } }
        }
        try p.run()
        process = p
        input = inPipe.fileHandleForWriting
    }

    private func consume(_ data: Data) {
        var lines: [String] = []
        lock.withLock {
            buffer.append(data)
            while let nl = buffer.firstIndex(of: 0x0A) {
                lines.append(String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self))
                buffer.removeSubrange(buffer.startIndex...nl)
            }
        }
        DispatchQueue.main.async { MainActor.assumeIsolated { for l in lines { self.onLine?(l) } } }
    }

    @discardableResult
    func send(_ command: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let input, process?.isRunning == true else { return false }
        do { try input.write(contentsOf: Data((command + "\n").utf8)); return true } catch { return false }
    }

    /// Hand fans back and wait briefly for the helper to finish (used on quit).
    func stop() {
        send("auto all")
        lock.withLock { try? input?.close(); input = nil }   // EOF → helper restores and exits
        let deadline = Date().addingTimeInterval(3)
        while isRunning && Date() < deadline { usleep(50_000) }
    }
}

extension Helper {
    /// One-shot command (used only as a fallback on quit).
    static func runOnce(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: installedPath)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
