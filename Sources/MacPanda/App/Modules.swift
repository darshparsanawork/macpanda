import AppKit

/// MacPanda is a host for tools ("modules"). Adding a new tool = one entry here + a Dashboard page.
enum ModuleID: String, CaseIterable, Identifiable {
    case screenshot, fileTools, battery

    var id: String { rawValue }

    var name: String {
        switch self {
        case .screenshot: "Screenshot Tool"
        case .fileTools: "File Tools"
        case .battery: "Battery"
        }
    }

    var tagline: String {
        switch self {
        case .screenshot: "Capture, annotate, OCR and pick colors, Shottr-style"
        case .fileTools: "Convert, compress, split and merge files right from Finder"
        case .battery: "Charge level, health and macOS's charge limit at a glance"
        }
    }

    var symbol: String {
        switch self {
        case .screenshot: "camera.viewfinder"
        case .fileTools: "doc.on.doc"
        case .battery: "battery.75percent"
        }
    }

    var tint: NSColor {
        switch self {
        case .screenshot: NSColor(srgbRed: 0.39, green: 0.40, blue: 0.95, alpha: 1)
        case .fileTools: NSColor(srgbRed: 0.13, green: 0.70, blue: 0.53, alpha: 1)
        case .battery: NSColor(srgbRed: 0.96, green: 0.62, blue: 0.10, alpha: 1)
        }
    }

    var actions: [Action] { Action.allCases.filter { $0.module == self } }

    /// Dashboard page for this tool.
    var page: Dashboard.Page {
        switch self {
        case .screenshot: .screenshot
        case .fileTools: .fileTools
        case .battery: .battery
        }
    }

    /// Battery only makes sense on Macs that have one.
    var isAvailable: Bool { self != .battery || Battery.hasBattery }
}

enum Modules {
    static let didChange = Notification.Name("MacPandaModulesDidChange")

    static func isEnabled(_ m: ModuleID) -> Bool {
        guard m.isAvailable else { return false }
        return UserDefaults.standard.object(forKey: "module.\(m.rawValue).enabled") as? Bool ?? true
    }

    static func setEnabled(_ m: ModuleID, _ on: Bool) {
        UserDefaults.standard.set(on, forKey: "module.\(m.rawValue).enabled")
        NotificationCenter.default.post(name: didChange, object: nil)
        NotificationCenter.default.post(name: ShortcutStore.didChange, object: nil)   // re-register hotkeys
    }
}
