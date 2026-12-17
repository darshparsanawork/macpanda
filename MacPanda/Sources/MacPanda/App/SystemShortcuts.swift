import Carbon
import Foundation

/// macOS reserves ⌘⇧3 / ⌘⇧4 / ⌘⇧5 (and the ⌃ variants) for its own screenshot tool and grabs them
/// before any app. These are the "symbolic hotkeys" in com.apple.symbolichotkeys. Turning them off
/// (exactly what System Settings → Keyboard → Shortcuts → Screenshots does) lets MacPanda own them.
enum SystemScreenshotShortcuts {
    /// Symbolic hotkey ID → (ascii, keyCode, modifier mask) as System Settings stores them.
    private static let entries: [(id: Int, ascii: Int, keyCode: Int, mods: Int, title: String)] = [
        (28, 51, 20, 1_179_648, "⌘⇧3 Save picture of screen"),
        (29, 51, 20, 1_441_792, "⌃⌘⇧3 Copy picture of screen"),
        (30, 52, 21, 1_179_648, "⌘⇧4 Save picture of selected area"),
        (31, 52, 21, 1_441_792, "⌃⌘⇧4 Copy picture of selected area"),
        (184, 53, 23, 1_179_648, "⌘⇧5 Screenshot and recording options"),
    ]

    /// True if `shortcut` is one of the combos macOS uses for screenshots.
    static func isSystemCombo(_ sc: Shortcut) -> Bool {
        let cmdShift = UInt32(cmdKey | shiftKey)
        let ctrlCmdShift = UInt32(cmdKey | shiftKey | controlKey)
        let codes: Set<UInt32> = [UInt32(kVK_ANSI_3), UInt32(kVK_ANSI_4), UInt32(kVK_ANSI_5)]
        return codes.contains(sc.keyCode) && (sc.modifiers == cmdShift || sc.modifiers == ctrlCmdShift)
    }

    /// Read through `defaults export` (what System Settings uses). A direct CFPreferences read of
    /// another app's domain can return a stale or empty copy inside an app process.
    private static var hotkeys: [String: Any] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        p.arguments = ["export", "com.apple.symbolichotkeys", "-"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [:] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        return plist?["AppleSymbolicHotKeys"] as? [String: Any] ?? [:]
    }

    /// An entry that's missing from the plist is enabled (that's the factory default).
    static func isEnabled(_ id: Int) -> Bool {
        guard let entry = hotkeys["\(id)"] as? [String: Any] else { return true }
        return flag(entry["enabled"])
    }

    /// True when any of macOS's ⌘⇧3/4/5 screenshot shortcuts is still active.
    /// `enabled` may be a Bool, a number, or the string "0"/"1" (what `defaults write` stores).
    private static func flag(_ v: Any?) -> Bool {
        switch v {
        case let b as Bool: return b
        case let n as NSNumber: return n.intValue != 0
        case let s as String: return (Int(s) ?? 1) != 0
        default: return true
        }
    }

    static var debugDescription: String {
        let all = hotkeys
        return "\(all.count) keys; " + entries.map { e in
            let entry = all["\(e.id)"] as? [String: Any]
            return "\(e.id)=\(entry?["enabled"].map { "\($0) (\(type(of: $0)))" } ?? "missing")"
        }.joined(separator: " ")
    }

    static var anyEnabled: Bool {
        let all = hotkeys
        return entries.contains { e in
            guard let entry = all["\(e.id)"] as? [String: Any] else { return true }
            return flag(entry["enabled"])
        }
    }

    static func setEnabled(_ enabled: Bool) {
        for e in entries {
            let value = "{enabled = \(enabled ? 1 : 0); value = { parameters = (\(e.ascii), \(e.keyCode), \(e.mods)); type = standard; }; }"
            run("/usr/bin/defaults", ["write", "com.apple.symbolichotkeys", "AppleSymbolicHotKeys", "-dict-add", "\(e.id)", value])
        }
        // Apply immediately, no logout needed.
        run("/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings", ["-u"])
        CFPreferencesAppSynchronize("com.apple.symbolichotkeys" as CFString)
    }

    @discardableResult
    private static func run(_ path: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
