import AppKit
import FinderSync

/// State of the Finder extension behind "MacPanda ▸" in Finder's right-click menu.
@MainActor
enum FinderMenu {
    static var isEnabled: Bool { FIFinderSyncController.isExtensionEnabled }

    /// Switches the extension on (no prompt needed for the user's own extension), or opens
    /// System Settings → Login Items & Extensions → Finder if macOS wants the user to do it.
    static func enable() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        p.arguments = ["-e", "use", "-i", "com.macpanda.app.finder"]
        try? p.run()
        p.waitUntilExit()
        if !isEnabled { FIFinderSyncController.showExtensionManagementInterface() }
        NotificationCenter.default.post(name: Modules.didChange, object: nil)
    }
}
