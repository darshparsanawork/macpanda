import AppKit
import CoreWLAN

/// Mac ⇄ iPhone/iPad clipboard sync is Apple's Universal Clipboard (part of Handoff): whatever is on
/// the Mac's clipboard, including anything you pick from MacPanda's history, can be pasted on a nearby
/// iPhone or iPad signed in to the same Apple Account, and vice versa.
///
/// MacPanda checks the Mac-side requirements without asking for any permission, and links to the
/// exact settings page for anything that's off. (Bluetooth can't be checked without a permission
/// prompt, so it's listed for the user to confirm.)
@MainActor
enum UniversalClipboard {
    struct Status {
        var handoff: Bool
        var wifi: Bool
        var iCloud: Bool
        var isOn: Bool { handoff && wifi && iCloud }
    }

    static let handoffSettings = URL(string: "x-apple.systempreferences:com.apple.AirDrop-Handoff-Settings.extension")!
    static let appleAccountSettings = URL(string: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings")!
    static let wifiSettings = URL(string: "x-apple.systempreferences:com.apple.wifi-settings-extension")!

    static func status() -> Status {
        Status(handoff: handoffOn(), wifi: CWWiFiClient.shared().interface()?.powerOn() ?? false, iCloud: iCloudSignedIn())
    }

    /// Handoff is on unless the per-Mac preference explicitly says otherwise (it's on by default).
    private static func handoffOn() -> Bool {
        let key = "com.apple.coreservices.useractivityd" as CFString
        func flag(_ name: String) -> Bool {
            let v = CFPreferencesCopyValue(name as CFString, key, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
            if let b = v as? Bool { return b }
            if let n = v as? NSNumber { return n.boolValue }
            return true
        }
        return flag("ActivityAdvertisingAllowed") && flag("ActivityReceivingAllowed")
    }

    private static func iCloudSignedIn() -> Bool {
        let accounts = CFPreferencesCopyAppValue("Accounts" as CFString, "MobileMeAccounts" as CFString) as? [Any]
        return !(accounts?.isEmpty ?? true)
    }
}
