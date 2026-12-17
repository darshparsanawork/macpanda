import AppKit
import ServiceManagement

/// "Open at login", done robustly with a per-user launch agent
/// (~/Library/LaunchAgents/com.macpanda.agent.plist) that runs MacPanda with `--background`:
/// - Starts at login quietly: no windows, no prompts, every tool simply running.
/// - If MacPanda ever crashes, launchd starts it again (KeepAlive on unsuccessful exit).
/// - Quitting normally keeps it quit until the next login (or until you open it again).
///
/// Why not SMAppService.agent? macOS pins such agents to the signing team, and MacPanda is
/// signed with a free local certificate that has none, so launchd refuses to start it (EX_CONFIG).
/// A user launch agent has no such constraint. Older login-item registrations are cleaned up.
@MainActor
enum LoginItem {
    static let label = "com.macpanda.agent"
    private static var domain: String { "gui/\(getuid())" }
    private static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var wanted: Bool {
        get { UserDefaults.standard.object(forKey: "openAtLogin") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "openAtLogin"); sync() }
    }

    /// The agent file exists and launchd has it loaded.
    static var isEnabled: Bool { FileManager.default.fileExists(atPath: plistURL.path) && launchctl(["print", "\(domain)/\(label)"]) == 0 }
    /// The file is there but launchd won't load it: background items for MacPanda are switched off in
    /// System Settings → General → Login Items & Extensions.
    static var needsApproval: Bool { wanted && FileManager.default.fileExists(atPath: plistURL.path) && !isEnabled }

    /// Launched by the login agent (or asked to start quietly).
    static var launchedInBackground: Bool { CommandLine.arguments.contains("--background") }

    // MARK: Agent file

    private static var desiredPlist: [String: Any] {
        [
            "Label": label,
            "ProgramArguments": [Bundle.main.executablePath ?? "/Applications/MacPanda.app/Contents/MacOS/MacPanda", "--background"],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],   // restart after a crash, not after Quit
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
            "ThrottleInterval": 10,
            "AssociatedBundleIdentifiers": [Bundle.main.bundleIdentifier ?? "com.macpanda.app"],
        ]
    }

    /// Writes the agent file if it's missing or points somewhere else. Returns true if it changed.
    @discardableResult
    private static func writePlist() -> Bool {
        let want = desiredPlist
        if let old = NSDictionary(contentsOf: plistURL), old.isEqual(to: want) { return false }
        try? FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? PropertyListSerialization.data(fromPropertyList: want, format: .xml, options: 0) else { return false }
        do { try data.write(to: plistURL, options: .atomic) } catch {
            Log.event("login agent: couldn't write \(plistURL.path): \(error.localizedDescription)")
            return false
        }
        return true
    }

    @discardableResult
    private static func launchctl(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// Removes registrations from earlier versions (plain login item, SMAppService agent).
    private static func migrate() {
        guard !UserDefaults.standard.bool(forKey: "loginAgentMigrated2") else { return }
        if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.unregister() }
        let old = SMAppService.agent(plistName: "com.macpanda.agent.plist")
        if old.status != .notRegistered && old.status != .notFound { try? old.unregister() }
        UserDefaults.standard.set(true, forKey: "loginAgentMigrated2")
    }

    /// Bring the agent file in line with the "Open at login" setting. Never stops the running copy.
    static func sync() {
        migrate()
        if wanted {
            writePlist()
        } else if FileManager.default.fileExists(atPath: plistURL.path) {
            // Removing the file is enough: it won't start at the next login. If this copy *is* the agent,
            // leave launchd's job alone this session (booting it out would quit MacPanda right now).
            try? FileManager.default.removeItem(at: plistURL)
            if !launchedInBackground { launchctl(["bootout", "\(domain)/\(label)"]) }
        }
        Log.event("login agent \(isEnabled ? "loaded" : "not loaded") (wanted \(wanted))")
    }

    /// Only one MacPanda at a time. Returns true if another copy is already running (this one should quit).
    static func anotherInstanceRunning() -> Bool {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "com.macpanda.app")
            .contains { $0.processIdentifier != me && !$0.isTerminated }
    }

    static func openSettings() { SMAppService.openSystemSettingsLoginItems() }

    /// When you open MacPanda yourself (Finder, Spotlight, the installer), it hands over to the
    /// login agent, so the copy that runs is always the one macOS restarts after a crash.
    /// Returns true only once the agent copy is actually running (this copy should then quit);
    /// if the agent can't start for any reason, this copy simply keeps running.
    static func handOffToAgent() -> Bool {
        guard !launchedInBackground, wanted else { return false }
        migrate()
        let changed = writePlist()
        guard !anotherInstanceRunning() else { return false }
        if changed { launchctl(["bootout", "\(domain)/\(label)"]) }
        // bootstrap loads the job and RunAtLoad starts it; if it's already loaded, kickstart starts it.
        if launchctl(["bootstrap", domain, plistURL.path]) != 0 {
            guard launchctl(["kickstart", "\(domain)/\(label)"]) == 0 else {
                Log.event("login agent couldn't be loaded; running this copy instead")
                return false
            }
        }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if anotherInstanceRunning() { Log.event("handed over to the login agent"); return true }
            usleep(100_000)
        }
        Log.event("login agent didn't start; running this copy instead")
        return false
    }

    /// The agent copy gives a handing-over copy a moment to quit before checking for duplicates.
    static func waitForHandOff() {
        guard launchedInBackground else { return }
        let deadline = Date().addingTimeInterval(7)
        while anotherInstanceRunning() && Date() < deadline { usleep(100_000) }
    }
}
