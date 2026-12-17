import AppKit

/// MacPanda is a host for tools ("modules"). Adding a new tool = one entry here + a Dashboard page.
enum ModuleID: String, CaseIterable, Identifiable {
    case screenshot, clipboard, fileTools, videos, menuBarIcons, linkCleaner, aiUsage, battery

    var id: String { rawValue }

    var name: String {
        switch self {
        case .screenshot: "Screenshot Tool"
        case .clipboard: "Clipboard"
        case .aiUsage: "AI Usage"
        case .fileTools: "File Tools"
        case .linkCleaner: "Link Cleaner"
        case .videos: "Video Downloader"
        case .menuBarIcons: "Menu Bar Icons"
        case .battery: "Battery"
        }
    }

    var tagline: String {
        switch self {
        case .screenshot: "Capture, annotate, OCR and pick colors, Shottr-style"
        case .clipboard: "Everything you copy, searchable in plain words, with pins"
        case .aiUsage: "Claude plan limits and daily usage for all your accounts"
        case .fileTools: "Convert, compress, split and merge files right from Finder"
        case .linkCleaner: "Copy a link, get it back without trackers (utm, gclid, fbclid…)"
        case .videos: "Copy a YouTube, Instagram, TikTok or X link: download it in one click"
        case .menuBarIcons: "Hide icons you rarely use behind ‹, like Bartender; nothing lost behind the notch"
        case .battery: "Charge limit (50–100%), health and charging at a glance"
        }
    }

    var symbol: String {
        switch self {
        case .screenshot: "camera.viewfinder"
        case .clipboard: "doc.on.clipboard"
        case .aiUsage: "sparkles"
        case .fileTools: "doc.on.doc"
        case .linkCleaner: "link"
        case .videos: "arrow.down.circle"
        case .menuBarIcons: "menubar.arrow.up.rectangle"
        case .battery: "battery.75percent"
        }
    }

    var tint: NSColor {
        switch self {
        case .screenshot: NSColor(srgbRed: 0.39, green: 0.40, blue: 0.95, alpha: 1)
        case .clipboard: NSColor(srgbRed: 0.93, green: 0.36, blue: 0.55, alpha: 1)
        case .aiUsage: NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
        case .fileTools: NSColor(srgbRed: 0.13, green: 0.70, blue: 0.53, alpha: 1)
        case .linkCleaner: NSColor(srgbRed: 0.20, green: 0.55, blue: 0.98, alpha: 1)
        case .videos: NSColor(srgbRed: 0.93, green: 0.25, blue: 0.30, alpha: 1)
        case .menuBarIcons: NSColor(srgbRed: 0.45, green: 0.45, blue: 0.55, alpha: 1)
        case .battery: NSColor(srgbRed: 0.96, green: 0.62, blue: 0.10, alpha: 1)
        }
    }

    var actions: [Action] { Action.allCases.filter { $0.module == self } }

    /// Dashboard page for this tool.
    var page: Dashboard.Page {
        switch self {
        case .screenshot: .screenshot
        case .clipboard: .clipboard
        case .aiUsage: .aiUsage
        case .fileTools: .fileTools
        case .linkCleaner: .linkCleaner
        case .videos: .videos
        case .menuBarIcons: .menuBarIcons
        case .battery: .battery
        }
    }

    /// Tools that start switched off until you turn them on (they act on things you didn't ask for).
    var enabledByDefault: Bool { self != .linkCleaner && self != .menuBarIcons }

    /// Battery only makes sense on Macs that have one.
    var isAvailable: Bool { self != .battery || Battery.hasBattery }
}

enum Modules {
    static let didChange = Notification.Name("MacPandaModulesDidChange")

    static func isEnabled(_ m: ModuleID) -> Bool {
        guard m.isAvailable else { return false }
        return UserDefaults.standard.object(forKey: "module.\(m.rawValue).enabled") as? Bool ?? m.enabledByDefault
    }

    static func setEnabled(_ m: ModuleID, _ on: Bool) {
        UserDefaults.standard.set(on, forKey: "module.\(m.rawValue).enabled")
        NotificationCenter.default.post(name: didChange, object: nil)
        NotificationCenter.default.post(name: ShortcutStore.didChange, object: nil)   // re-register hotkeys
    }
}
