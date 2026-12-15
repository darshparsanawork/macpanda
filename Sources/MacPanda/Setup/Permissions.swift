import AppKit
import ServiceManagement

/// Every permission / system integration MacPanda can use, with a live status and a single
/// "fix it" action. The setup assistant and the Dashboard both read from here, so they always agree.
///
/// MacPanda never needs Accessibility, Full Disk Access, Input Monitoring or the camera/microphone.
@MainActor
enum Permissions {
    enum Status: Equatable {
        case granted, missing, notNeeded
        /// macOS has the permission on record but this running copy can't use it until it restarts.
        case needsRelaunch
    }

    struct Item {
        let id: String
        let title: String
        let why: String
        let symbol: String
        let status: Status
        let required: Bool
        let actionTitle: String?
        let action: (@MainActor () -> Void)?
    }

    /// Set when the user clicked "Allow" for Screen Recording, so we can tell them to relaunch.
    private static var screenRequested = false

    static func items() -> [Item] {
        var out: [Item] = []

        // Screen Recording: the only permission the Screenshot Tool needs.
        let screenOn = Modules.isEnabled(.screenshot)
        let screenStatus: Status = !screenOn ? .notNeeded
            : CGPreflightScreenCaptureAccess() ? .granted
            : screenRequested ? .needsRelaunch : .missing
        out.append(Item(id: "screen", title: "Screen Recording",
                        why: "Lets the Screenshot Tool see your screen when you press a capture shortcut. Nothing is recorded or uploaded.",
                        symbol: "rectangle.dashed.badge.record", status: screenStatus, required: screenOn,
                        actionTitle: screenStatus == .missing ? "Allow…" : screenStatus == .needsRelaunch ? "Relaunch MacPanda" : nil,
                        action: screenStatus == .needsRelaunch ? { Setup.relaunchIntoSetup() } : { requestScreenRecording() }))

        // Finder right-click actions (Services): enabled by the installer; refreshable here.
        out.append(Item(id: "finder-menu", title: "Finder right-click actions",
                        why: "\"Convert to PNG\", \"Compress\" and \"Convert & Split\" in Finder's right-click menu (under Quick Actions / Services).",
                        symbol: "contextualmenu.and.cursorarrow", status: Modules.isEnabled(.fileTools) ? .granted : .notNeeded,
                        required: false, actionTitle: Modules.isEnabled(.fileTools) ? "Refresh" : nil, action: {
                            NSUpdateDynamicServices()
                            Toast.show("Finder menu refreshed", symbol: "checkmark.circle.fill")
                        }))

        // Automation → Finder: only for the optional "use Finder selection" shortcut.
        let finderStatus = finderAutomationStatus()
        out.append(Item(id: "finder-automation", title: "Read Finder's selection (optional)",
                        why: "Only for the File Tools shortcut that works on whatever is selected in Finder. Right-click actions don't need it.",
                        symbol: "folder.badge.gearshape", status: finderStatus, required: false,
                        actionTitle: finderStatus == .missing ? "Allow…" : nil, action: { requestFinderAutomation() }))

        // Launch at login.
        let login = SMAppService.mainApp.status == .enabled
        out.append(Item(id: "login", title: "Open at login",
                        why: "Keeps shortcuts, the Link Cleaner and the battery limit working after a restart.",
                        symbol: "power", status: login ? .granted : .missing, required: false,
                        actionTitle: login ? nil : "Turn on", action: {
                            try? SMAppService.mainApp.register()
                        }))

        // System screenshot keys (only matters if MacPanda uses ⌘⇧3/4/5).
        let collides = Action.allCases.contains { Modules.isEnabled($0.module) && $0.collidesWithMacOS }
        let sysOn = SystemScreenshotShortcuts.anyEnabled
        out.append(Item(id: "keys", title: "⌘⇧3 / ⌘⇧4 / ⌘⇧5 belong to MacPanda",
                        why: collides ? "macOS uses these keys for its own screenshots. Hand them to MacPanda so its shortcuts fire. You can give them back any time."
                                      : "Your MacPanda shortcuts don't use macOS's screenshot keys, so nothing to change.",
                        symbol: "keyboard", status: !collides ? .notNeeded : sysOn ? .missing : .granted, required: collides,
                        actionTitle: collides && sysOn ? "Hand to MacPanda" : nil, action: {
                            SystemScreenshotShortcuts.setEnabled(false)
                            AppDelegate.shared?.registerHotKeys()
                        }))
        return out
    }

    /// A compact fingerprint of all statuses; the setup UI redraws only when it changes.
    static func signature() -> String { items().map { "\($0.id)=\($0.status)" }.joined(separator: ",") }

    // MARK: Requests

    static func requestScreenRecording() {
        screenRequested = true
        // Registers MacPanda in the list (first time shows macOS's own prompt) …
        _ = CGRequestScreenCaptureAccess()
        // … and opens the exact Settings pane so the switch is one click away.
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    static func finderAutomationStatus() -> Status {
        let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
        let r = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false)
        switch r {
        case noErr: return .granted
        case OSStatus(procNotFound): return .missing   // Finder not running: unknown, offer to ask
        default: return .missing
        }
    }

    static func requestFinderAutomation() {
        // Asking blocks until the user answers macOS's prompt, so do it off the main thread.
        DispatchQueue.global(qos: .userInitiated).async {
            let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
            _ = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true)
        }
    }
}
