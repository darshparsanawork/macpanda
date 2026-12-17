import AppKit

/// Battery charge limit, end to end.
///
/// - **80–100%** uses the charge limit built into macOS (26.4+), driven through Apple's own
///   `PowerUISmartChargeClient`. No helper, no password: macOS stops charging at the limit and
///   runs the Mac straight from the adapter.
/// - **Below 80%** (e.g. 50%) needs the optional *MacPanda Battery Helper*, a tiny root daemon
///   installed once with your admin password (see `Sources/MacPandaBatteryHelper`). macOS's own
///   limit is set to 80% at the same time as a backstop, so even while asleep the battery never
///   goes past 80%.
/// - **Off (100%)** turns both off and restores factory charging.
@MainActor
enum ChargeLimit {
    static let didChange = Notification.Name("MacPandaChargeLimitDidChange")

    /// Choices shown in the UI.
    static let presets = [50, 60, 70, 80, 85, 90, 95, 100]

    // MARK: State

    /// The limit the user chose in MacPanda (100 = off).
    static var chosen: Int {
        get { UserDefaults.standard.object(forKey: "batteryLimit") as? Int ?? 100 }
        set { UserDefaults.standard.set(newValue, forKey: "batteryLimit") }
    }

    /// What is actually in force right now (helper limit if it's active, else macOS's limit).
    static var effective: Int? {
        if let s = HelperStatus.read(), s.enabled, s.limit < 100, Helper.isInstalled { return s.limit }
        if let n = Native.current(), n.enabled { return n.limit }
        return nil
    }

    // MARK: Apply

    enum Outcome { case done(String), needsHelper, failed(String) }

    /// Applies a limit. Limits below 80 need the helper; returns `.needsHelper` if it isn't installed.
    static func apply(_ limit: Int) -> Outcome {
        let limit = min(100, max(20, limit))
        if limit < 80 && !Helper.isInstalled { return .needsHelper }
        chosen = limit
        defer { NotificationCenter.default.post(name: didChange, object: nil) }

        if limit >= 100 {
            Helper.writeConfig(enabled: false, limit: 100)
            let ok = Native.disable()
            Log.event("charge limit off (native disable \(ok))")
            return .done("Charge limit off. Your Mac charges to 100% again.")
        }
        if limit >= 80 {
            Helper.writeConfig(enabled: false, limit: limit)
            let target = Native.nearestSupported(limit)
            guard Native.set(target) else { return .failed("macOS didn't accept the limit. Set it in System Settings → Battery instead.") }
            Log.event("charge limit \(target)% via macOS")
            return .done("macOS now stops charging at \(target)% and runs your Mac from the adapter.")
        }
        // Below 80: helper does the work; macOS's own 80% stays on as a backstop.
        _ = Native.set(80)
        Helper.writeConfig(enabled: true, limit: limit)
        Log.event("charge limit \(limit)% via helper")
        return .done(Helper.describe(limit: limit))
    }

    // MARK: - macOS's own limit (PowerUI)

    /// Thin wrapper over Apple's private `PowerUISmartChargeClient` (what System Settings uses).
    /// Looked up at runtime; every call degrades to "unsupported" if Apple changes it.
    enum Native {
        private static let client: NSObject? = {
            guard dlopen("/System/Library/PrivateFrameworks/PowerUI.framework/Versions/A/PowerUI", RTLD_NOW) != nil,
                  let cls = NSClassFromString("PowerUISmartChargeClient") as AnyObject?,
                  let alloc = cls.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject,
                  let c = alloc.perform(NSSelectorFromString("initWithClientName:"), with: "MacPanda")?.takeUnretainedValue() as? NSObject
            else { return nil }
            let needed = ["isMCLSupported", "getMCLLimitWithError:", "setMCLLimit:error:", "isMCLCurrentlyEnabled:",
                          "availableChargeLimitsWithError:", "disableMCL:"]
            return needed.allSatisfy { c.responds(to: NSSelectorFromString($0)) } ? c : nil
        }()

        private typealias BoolFn = @convention(c) (AnyObject, Selector) -> Bool
        private typealias U8ErrFn = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> UInt8
        private typealias U64ErrFn = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> UInt64
        private typealias ObjErrFn = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> AnyObject?
        private typealias SetFn = @convention(c) (AnyObject, Selector, UInt8, UnsafeMutablePointer<NSError?>?) -> Bool
        private typealias BoolErrFn = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> Bool

        private static func fn<T>(_ name: String, _ type: T.Type) -> (NSObject, Selector, T)? {
            guard let c = client else { return nil }
            let sel = NSSelectorFromString(name)
            return (c, sel, unsafeBitCast(c.method(for: sel), to: type))
        }

        static var isSupported: Bool {
            guard let (c, s, f) = fn("isMCLSupported", BoolFn.self) else { return false }
            return f(c, s)
        }

        static func current() -> (limit: Int, enabled: Bool)? {
            guard isSupported, let (c, s, f) = fn("getMCLLimitWithError:", U8ErrFn.self),
                  let (c2, s2, g) = fn("isMCLCurrentlyEnabled:", U64ErrFn.self) else { return nil }
            var e: NSError?
            let limit = Int(f(c, s, &e))
            let on = g(c2, s2, &e) != 0
            return (limit, on && limit < 100)
        }

        static func available() -> [Int] {
            guard isSupported, let (c, s, f) = fn("availableChargeLimitsWithError:", ObjErrFn.self) else { return [] }
            var e: NSError?
            return (f(c, s, &e) as? [NSNumber])?.map(\.intValue) ?? []
        }

        static func nearestSupported(_ n: Int) -> Int {
            let list = available()
            guard !list.isEmpty else { return n }
            return list.min { abs($0 - n) < abs($1 - n) } ?? n
        }

        @discardableResult
        static func set(_ n: Int) -> Bool {
            guard isSupported, let (c, s, f) = fn("setMCLLimit:error:", SetFn.self) else { return false }
            var e: NSError?
            let ok = f(c, s, UInt8(n), &e)
            if let e { Log.event("native charge limit error: \(e.localizedDescription)") }
            return ok
        }

        @discardableResult
        static func disable() -> Bool {
            guard isSupported, let (c, s, f) = fn("disableMCL:", BoolErrFn.self) else { return false }
            var e: NSError?
            return f(c, s, &e)
        }
    }

    // MARK: - Helper (limits below 80%)

    struct HelperStatus {
        var backend: String
        var enabled: Bool
        var limit: Int
        var percent: Int
        var adapterCut: Bool
        var chargingInhibited: Bool
        var updated: Date?

        static func read() -> HelperStatus? {
            guard let d = FileManager.default.contents(atPath: Helper.statusPath),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
            return HelperStatus(backend: o["backend"] as? String ?? "none", enabled: o["enabled"] as? Bool ?? false,
                                limit: o["limit"] as? Int ?? 100, percent: o["percent"] as? Int ?? -1,
                                adapterCut: o["adapterCut"] as? Bool ?? false, chargingInhibited: o["chargingInhibited"] as? Bool ?? false,
                                updated: (o["updated"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) })
        }
    }

    enum Helper {
        static let label = "com.macpanda.battery-helper"
        static let installedPath = "/Library/PrivilegedHelperTools/com.macpanda.battery-helper"
        static let plistPath = "/Library/LaunchDaemons/com.macpanda.battery-helper.plist"
        static let configDir = "/Users/Shared/MacPanda"
        static let configPath = configDir + "/battery-limit.json"
        static let statusPath = "/Library/Application Support/MacPanda/battery-helper.json"
        static let logPath = "/Library/Logs/MacPanda-battery-helper.log"

        /// Inside the app bundle; during development (`swift run`), next to the MacPanda binary.
        static var bundledPath: String {
            let inBundle = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchServices/macpanda-battery-helper").path
            if FileManager.default.isExecutableFile(atPath: inBundle) { return inBundle }
            return Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("macpanda-battery-helper").path ?? inBundle
        }

        static var isBundled: Bool { FileManager.default.isExecutableFile(atPath: bundledPath) }
        static var isInstalled: Bool {
            FileManager.default.fileExists(atPath: installedPath) && FileManager.default.fileExists(atPath: plistPath)
        }

        /// What this Mac's battery controller supports, asked read-only of the bundled helper (cached).
        static let capability: String = {
            guard isBundled else { return "none" }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: bundledPath)
            p.arguments = ["--status"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return "none" }
            p.waitUntilExit()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            return o?["backend"] as? String ?? "none"
        }()

        static func describe(limit: Int) -> String {
            switch capability {
            case "adapter":
                return "MacPanda holds your battery between \(limit - 3)% and \(limit)%: at \(limit)% it switches the Mac to battery, at \(limit - 3)% back to the adapter."
            case "inhibit":
                return "MacPanda stops charging at \(limit)% and your Mac runs straight from the adapter."
            case "firmware":
                return "Your Mac's firmware now holds the battery between \(max(10, limit - 5))% and \(limit)%."
            default:
                return "This Mac's battery controller doesn't allow limits below 80%."
            }
        }

        static func writeConfig(enabled: Bool, limit: Int) {
            let fm = FileManager.default
            try? fm.createDirectory(atPath: configDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            let json = "{\"enabled\":\(enabled),\"limit\":\(limit)}\n"
            try? json.write(toFile: configPath, atomically: true, encoding: .utf8)
        }

        /// Installs and starts the helper. macOS shows its standard administrator-password prompt.
        static func install() -> Result<Void, Error> {
            guard isBundled else { return .failure(FileToolsError.message("The helper isn't included in this build of MacPanda.")) }
            writeConfig(enabled: false, limit: 100)   // config folder owned by you, created before the root helper starts
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict>
              <key>Label</key><string>\(label)</string>
              <key>ProgramArguments</key><array><string>\(installedPath)</string><string>--daemon</string></array>
              <key>RunAtLoad</key><true/>
              <key>KeepAlive</key><true/>
              <key>StandardErrorPath</key><string>\(logPath)</string>
            </dict></plist>
            """
            let script = """
            set -e
            mkdir -p /Library/PrivilegedHelperTools '/Library/Application Support/MacPanda'
            launchctl bootout system/\(label) 2>/dev/null || true
            cp -f '\(bundledPath)' '\(installedPath)'
            chown root:wheel '\(installedPath)'; chmod 755 '\(installedPath)'
            cat > '\(plistPath)' <<'PLIST'
            \(plist)
            PLIST
            chown root:wheel '\(plistPath)'; chmod 644 '\(plistPath)'
            launchctl bootstrap system '\(plistPath)'
            """
            return runAsAdmin(script, prompt: "MacPanda wants to install its Battery Helper to hold your battery below 80%.")
        }

        /// Stops the helper (which restores normal charging on exit) and removes it.
        static func uninstall() -> Result<Void, Error> {
            writeConfig(enabled: false, limit: 100)
            let script = """
            launchctl bootout system/\(label) 2>/dev/null || true
            '\(installedPath)' --restore 2>/dev/null || true
            rm -f '\(plistPath)' '\(installedPath)' '\(statusPath)'
            """
            return runAsAdmin(script, prompt: "MacPanda wants to remove its Battery Helper and restore normal charging.")
        }

        private static func runAsAdmin(_ script: String, prompt: String) -> Result<Void, Error> {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mp-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = dir.appendingPathComponent("run.sh")
            defer { try? FileManager.default.removeItem(at: dir) }
            do { try script.write(to: file, atomically: true, encoding: .utf8) } catch { return .failure(error) }
            let source = "do shell script \"/bin/bash '\(file.path)'\" with prompt \"\(prompt)\" with administrator privileges"
            var err: NSDictionary?
            NSApp.activate(ignoringOtherApps: true)
            _ = NSAppleScript(source: source)?.executeAndReturnError(&err)
            if let err {
                let msg = err[NSAppleScript.errorMessage] as? String ?? "Cancelled"
                return .failure(FileToolsError.message(msg))
            }
            return .success(())
        }
    }
}
