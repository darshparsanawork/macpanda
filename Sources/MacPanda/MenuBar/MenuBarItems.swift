import AppKit
import ApplicationServices

/// One icon in the menu bar's right side (a "status item" / "menu extra"), as Accessibility reports it.
struct MenuBarItem: Equatable {
    let pid: pid_t
    let bundleID: String?
    let appName: String
    /// The app's own name for the item ("Wi-Fi", "Battery"…), when it gives one.
    let title: String?
    let detail: String?
    let identifier: String?
    /// Tooltip ("Open Gemini in Chrome"); also how MacPanda recognises its own dividers.
    let help: String?
    /// Global screen coordinates, top-left origin (Accessibility's convention).
    let frame: CGRect
    let actions: [String]
    let element: AXUIElement

    /// Stable key used to remember which section an item belongs to.
    var key: String {
        let owner = bundleID ?? appName
        // System items share one owner: tell them apart by name ("Battery", "Wi‑Fi"…), not by their changing state.
        let name = identifier ?? title ?? detail?.components(separatedBy: ",").first ?? ""
        return name.isEmpty ? owner : owner + "|" + name
    }

    /// Readable name: "Wi-Fi", "Dropbox", "iStat Menus · CPU".
    /// macOS's own icons (Wi-Fi, Battery, Clock…), drawn by MenuBarAgent / Control Center.
    var isSystem: Bool {
        guard let b = bundleID else { return false }
        return b.hasPrefix("com.apple.") && (b.contains("controlcenter") || b.contains("MenuBarAgent") || b.contains("systemuiserver")
                                            || b.contains("Spotlight") || b.contains("TextInputMenuAgent") || b.contains("Siri"))
            || appName == "MenuBarAgent" || appName == "Control Center" || appName == "SystemUIServer"
    }

    /// "Wi-Fi", "Battery", "Dropbox", "Chrome · Open Gemini in Chrome".
    var displayName: String {
        // "Wi‑Fi, connected, 3 bars" → "Wi‑Fi"
        let own = [title, detail].compactMap { $0?.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && $0 != appName }
        if isSystem { return own ?? appName }
        if let own, own.count <= 40 { return appName + " · " + own }
        if let h = help, h.count <= 40, !h.localizedCaseInsensitiveContains(appName) { return appName + " · " + h }
        return appName
    }

    var icon: NSImage? { NSRunningApplication(processIdentifier: pid)?.icon }

    static func == (a: MenuBarItem, b: MenuBarItem) -> Bool { a.key == b.key && a.frame == b.frame }

    /// Opens the item's menu, as a click would.
    @discardableResult
    func press() -> Bool {
        let r = AXUIElementPerformAction(element, kAXPressAction as CFString)
        return r == .success
    }
}

enum MenuBarItems {
    /// Every app's menu bar items, left to right. Takes a few milliseconds; call off the hot path.
    static func all() -> [MenuBarItem] {
        guard AXIsProcessTrusted() else { return [] }
        var items: [MenuBarItem] = []
        let me = ProcessInfo.processInfo.processIdentifier
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            // Regular apps rarely own extras, but some do (e.g. Docker, Zoom); cheap to ask everyone.
            let el = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(el, 0.08)
            var bar: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXExtrasMenuBarAttribute as CFString, &bar) == .success,
                  let b = bar, CFGetTypeID(b) == AXUIElementGetTypeID() else { continue }
            for child in children(b as! AXUIElement) {
                guard let frame = frame(child), frame.width > 0 else { continue }
                // macOS 27 wraps its own items in a group; the real item (name, press) is inside.
                var el = child
                if string(child, kAXRoleAttribute) == kAXGroupRole as String, let inner = children(child).first { el = inner }
                let item = MenuBarItem(pid: app.processIdentifier, bundleID: app.bundleIdentifier,
                                       appName: app.localizedName ?? app.bundleIdentifier ?? "App",
                                       title: string(el, kAXTitleAttribute), detail: string(el, kAXDescriptionAttribute),
                                       identifier: string(el, kAXIdentifierAttribute) ?? string(child, kAXIdentifierAttribute),
                                       help: string(el, kAXHelpAttribute) ?? string(child, kAXHelpAttribute),
                                       frame: frame, actions: actions(el), element: el)
                _ = me
                items.append(item)
            }
        }
        return items.sorted { $0.frame.minX < $1.frame.minX }
    }

    static func children(_ el: AXUIElement) -> [AXUIElement] {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &v) == .success, let arr = v as? [AXUIElement] else { return [] }
        return arr
    }

    static func string(_ el: AXUIElement, _ attr: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let s = v as? String, !s.isEmpty else { return nil }
        return s
    }

    static func frame(_ el: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &s) == .success else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &pt)
        AXValueGetValue(s as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }

    static func actions(_ el: AXUIElement) -> [String] {
        var v: CFArray?
        guard AXUIElementCopyActionNames(el, &v) == .success, let a = v as? [String] else { return [] }
        return a
    }
}
