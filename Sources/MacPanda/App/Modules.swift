import AppKit

/// MacPanda is a host for tools ("modules"). Adding a new tool = one entry here + a Dashboard page.
enum ModuleID: String, CaseIterable, Identifiable {
    case screenshot, fileTools

    var id: String { rawValue }

    var name: String {
        switch self {
        case .screenshot: "Screenshot Tool"
        case .fileTools: "File Tools"
        }
    }

    var tagline: String {
        switch self {
        case .screenshot: "Capture, annotate, OCR and pick colors, Shottr-style"
        case .fileTools: "Convert, split, merge and zip files right from Finder"
        }
    }

    var symbol: String {
        switch self {
        case .screenshot: "camera.viewfinder"
        case .fileTools: "doc.on.doc"
        }
    }

    var tint: NSColor {
        switch self {
        case .screenshot: NSColor(srgbRed: 0.39, green: 0.40, blue: 0.95, alpha: 1)
        case .fileTools: NSColor(srgbRed: 0.13, green: 0.70, blue: 0.53, alpha: 1)
        }
    }

    var actions: [Action] { Action.allCases.filter { $0.module == self } }
}

enum Modules {
    static let didChange = Notification.Name("MacPandaModulesDidChange")

    static func isEnabled(_ m: ModuleID) -> Bool {
        UserDefaults.standard.object(forKey: "module.\(m.rawValue).enabled") as? Bool ?? true
    }

    static func setEnabled(_ m: ModuleID, _ on: Bool) {
        UserDefaults.standard.set(on, forKey: "module.\(m.rawValue).enabled")
        NotificationCenter.default.post(name: didChange, object: nil)
        NotificationCenter.default.post(name: ShortcutStore.didChange, object: nil)   // re-register hotkeys
    }
}
