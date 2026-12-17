import AppKit
import Carbon

/// Everything MacPanda can do from a global shortcut, grouped by the tool (module) that owns it.
enum Action: String, CaseIterable, Identifiable {
    // Screenshot Tool
    case area, fullscreen, text, colorPicker, repeatArea, delayedArea
    // File Tools
    case fileToolsForSelection, fileToolsWindow
    // Clipboard
    case clipboardHistory, typeClipboard
    // Menu Bar Icons
    case toggleHiddenIcons, searchMenuBar

    var id: String { rawValue }

    var module: ModuleID {
        switch self {
        case .fileToolsForSelection, .fileToolsWindow: .fileTools
        case .clipboardHistory, .typeClipboard: .clipboard
        case .toggleHiddenIcons, .searchMenuBar: .menuBarIcons
        default: .screenshot
        }
    }

    var title: String {
        switch self {
        case .area: "Capture Area"
        case .fullscreen: "Capture Full Screen"
        case .text: "Capture Text (OCR)"
        case .colorPicker: "Pick Color"
        case .repeatArea: "Repeat Last Area"
        case .delayedArea: "Delayed Capture (3s)"
        case .fileToolsForSelection: "Convert / Split Finder Selection"
        case .fileToolsWindow: "Open File Tools"
        case .clipboardHistory: "Clipboard History"
        case .typeClipboard: "Type Clipboard"
        case .toggleHiddenIcons: "Show / Hide Hidden Icons"
        case .searchMenuBar: "Search Menu Bar Icons"
        }
    }

    /// Short label for tiles.
    var shortTitle: String {
        switch self {
        case .area: "Area"
        case .fullscreen: "Full Screen"
        case .text: "Copy Text"
        case .colorPicker: "Pick Color"
        case .repeatArea: "Repeat Area"
        case .delayedArea: "Timer (3s)"
        case .fileToolsForSelection: "From Finder"
        case .fileToolsWindow: "File Tools"
        case .clipboardHistory: "Clipboard"
        case .typeClipboard: "Type It"
        case .toggleHiddenIcons: "Hidden Icons"
        case .searchMenuBar: "Find Icon"
        }
    }

    var subtitle: String {
        switch self {
        case .area: "Select an area (or click a window) → editor"
        case .fullscreen: "Whole screen under the mouse → editor"
        case .text: "Select text anywhere → copied to clipboard"
        case .colorPicker: "Click any pixel → hex copied to clipboard"
        case .repeatArea: "Same rectangle as last time, no selection"
        case .delayedArea: "3-second countdown, then select an area"
        case .fileToolsForSelection: "Uses the files selected in Finder"
        case .fileToolsWindow: "Drop files to convert, split or zip"
        case .clipboardHistory: "Search everything you copied, pick, paste"
        case .typeClipboard: "Types the clipboard as key presses, for fields that block pasting"
        case .toggleHiddenIcons: "Same as clicking ‹ in the menu bar"
        case .searchMenuBar: "Type an icon's name, press ⏎ to open its menu"
        }
    }

    var symbol: String {
        switch self {
        case .area: "rectangle.dashed"
        case .fullscreen: "macwindow"
        case .text: "text.viewfinder"
        case .colorPicker: "eyedropper"
        case .repeatArea: "arrow.clockwise.square"
        case .delayedArea: "timer"
        case .fileToolsForSelection: "folder.badge.gearshape"
        case .fileToolsWindow: "arrow.triangle.2.circlepath.doc.on.clipboard"
        case .clipboardHistory: "doc.on.clipboard"
        case .typeClipboard: "keyboard"
        case .toggleHiddenIcons: "chevron.left.2"
        case .searchMenuBar: "magnifyingglass"
        }
    }

    var defaultShortcut: Shortcut? {
        let cmdShift = UInt32(cmdKey | shiftKey)
        switch self {
        case .area: return Shortcut(keyCode: UInt32(kVK_ANSI_3), modifiers: cmdShift, key: "3")
        case .fullscreen: return Shortcut(keyCode: UInt32(kVK_ANSI_4), modifiers: cmdShift, key: "4")
        case .text: return Shortcut(keyCode: UInt32(kVK_ANSI_2), modifiers: cmdShift, key: "2")
        case .colorPicker: return Shortcut(keyCode: UInt32(kVK_ANSI_1), modifiers: cmdShift, key: "1")
        case .repeatArea: return Shortcut(keyCode: UInt32(kVK_ANSI_5), modifiers: cmdShift, key: "5")
        case .clipboardHistory: return Shortcut(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | optionKey), key: "V")
        case .typeClipboard: return Shortcut(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | optionKey | controlKey), key: "V")
        case .delayedArea, .fileToolsForSelection, .fileToolsWindow, .toggleHiddenIcons, .searchMenuBar: return nil
        }
    }

    /// Shortcuts that macOS itself uses for screenshots unless turned off.
    var collidesWithMacOS: Bool {
        guard let sc = ShortcutStore.shortcut(for: self) else { return false }
        return SystemScreenshotShortcuts.isSystemCombo(sc)
    }
}

/// A key combination in Carbon terms (what RegisterEventHotKey wants).
struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    /// Printable key name ("3", "A", "F5", "Space"…).
    var key: String

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + key
    }

    var cocoaModifiers: NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { f.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { f.insert(.option) }
        if modifiers & UInt32(shiftKey) != 0 { f.insert(.shift) }
        if modifiers & UInt32(cmdKey) != 0 { f.insert(.command) }
        return f
    }

    /// Builds a shortcut from a key press in the recorder. Returns nil for unusable combos.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: UInt32 = 0
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        let code = UInt32(event.keyCode)
        let isFunctionKey = Shortcut.functionKeys[code] != nil
        // Require ⌘, ⌃ or ⌥ unless it's an F-key, so plain typing is never hijacked.
        guard isFunctionKey || mods & UInt32(cmdKey | controlKey | optionKey) != 0 else { return nil }
        self.init(keyCode: code, modifiers: mods, key: Shortcut.keyName(code, event: event))
    }

    init(keyCode: UInt32, modifiers: UInt32, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    private static let functionKeys: [UInt32: String] = [
        UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3", UInt32(kVK_F4): "F4",
        UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6", UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8",
        UInt32(kVK_F9): "F9", UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12",
        UInt32(kVK_F13): "F13", UInt32(kVK_F14): "F14", UInt32(kVK_F15): "F15", UInt32(kVK_F16): "F16",
    ]

    private static let specialKeys: [UInt32: String] = [
        UInt32(kVK_Space): "Space", UInt32(kVK_Return): "↩", UInt32(kVK_Tab): "⇥",
        UInt32(kVK_Delete): "⌫", UInt32(kVK_ForwardDelete): "⌦", UInt32(kVK_Escape): "⎋",
        UInt32(kVK_LeftArrow): "←", UInt32(kVK_RightArrow): "→", UInt32(kVK_UpArrow): "↑",
        UInt32(kVK_DownArrow): "↓", UInt32(kVK_Home): "↖", UInt32(kVK_End): "↘",
        UInt32(kVK_PageUp): "⇞", UInt32(kVK_PageDown): "⇟",
    ]

    private static func keyName(_ code: UInt32, event: NSEvent) -> String {
        if let f = functionKeys[code] { return f }
        if let s = specialKeys[code] { return s }
        let chars = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers ?? "?"
        return chars.uppercased()
    }
}

/// Persists user-chosen shortcuts in UserDefaults.
enum ShortcutStore {
    static let didChange = Notification.Name("MacPandaShortcutsDidChange")
    private static let d = UserDefaults.standard
    private static func key(_ a: Action) -> String { "shortcut.\(a.rawValue)" }

    static func shortcut(for action: Action) -> Shortcut? {
        guard let data = d.data(forKey: key(action)) else { return action.defaultShortcut }
        if data.isEmpty { return nil }   // explicitly cleared
        return try? JSONDecoder().decode(Shortcut.self, from: data)
    }

    static func set(_ shortcut: Shortcut?, for action: Action) {
        if let shortcut, let data = try? JSONEncoder().encode(shortcut) {
            d.set(data, forKey: key(action))
        } else {
            d.set(Data(), forKey: key(action))
        }
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    static func resetAll() {
        for a in Action.allCases { d.removeObject(forKey: key(a)) }
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// The action that already uses `shortcut`, if any (to prevent duplicates).
    static func owner(of shortcut: Shortcut, except: Action) -> Action? {
        Action.allCases.first { $0 != except && self.shortcut(for: $0) == shortcut }
    }
}
