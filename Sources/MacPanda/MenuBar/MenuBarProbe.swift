import AppKit
import ApplicationServices

/// Diagnostics for the menu bar manager: what macOS reports about every menu bar item.
/// `macpanda://debug/menubar` writes a report to /tmp/macpanda-menubar.txt (no screen capture involved).
@MainActor
enum MenuBarProbe {
    static func report() -> String {
        var out: [String] = []
        out.append("macOS \(ProcessInfo.processInfo.operatingSystemVersionString) · AX trusted: \(AXIsProcessTrusted())")
        for s in NSScreen.screens {
            let notch = s.auxiliaryTopLeftArea.map { "notch L=\(Int($0.maxX)) R=\(Int(s.auxiliaryTopRightArea?.minX ?? 0))" } ?? "no notch"
            out.append("screen \(s.localizedName) frame=\(s.frame) visible=\(s.visibleFrame) safeTop=\(s.safeAreaInsets.top) \(notch)")
        }
        out.append("\n== Items via Accessibility (per app AXExtrasMenuBar)")
        for item in MenuBarItems.all() {
            out.append(String(format: "%-28@ x=%6.0f w=%4.0f y=%4.0f  title=%@ desc=%@ id=%@ actions=%@",
                              item.appName as NSString, item.frame.minX, item.frame.width, item.frame.minY,
                              (item.title ?? "-") as NSString, (item.detail ?? "-") as NSString, (item.identifier ?? "-") as NSString,
                              item.actions.joined(separator: ",") as NSString))
        }
        out.append("\n== Layout (sections)")
        let dv = MenuBarManager.shared.dividerFrames()
        out.append("dividers: main=\(dv.main.map { "\(Int($0.minX))+\(Int($0.width))" } ?? "none") always=\(dv.always.map { "\(Int($0.minX))+\(Int($0.width))" } ?? "none") collapsed=\(MenuBarManager.shared.collapsed)")
        for e in MenuBarManager.shared.layout() {
            out.append("  [\(e.section)] \(e.item.displayName) x=\(Int(e.item.frame.minX)) w=\(Int(e.item.frame.width)) key=\(e.item.key)")
        }
        if ProcessInfo.processInfo.environment["MP_ATTRS"] != nil || true { out.append("\n== Attributes of each item") }
        for item in MenuBarItems.all() {
            var names: CFArray?
            AXUIElementCopyAttributeNames(item.element, &names)
            var parts: [String] = []
            for n in (names as? [String]) ?? [] where !["AXPosition", "AXSize", "AXParent", "AXTopLevelUIElement", "AXWindow", "AXFrame"].contains(n) {
                var v: CFTypeRef?
                AXUIElementCopyAttributeValue(item.element, n as CFString, &v)
                var desc = v.map { "\($0)" } ?? "nil"
                if let arr = v as? [AnyObject] { desc = "[\(arr.count)]" }
                parts.append("\(n)=\(desc.prefix(60))")
            }
            out.append("\(item.appName) @\(Int(item.frame.minX)): " + parts.joined(separator: " | "))
            for (i, child) in MenuBarItems.children(item.element).prefix(3).enumerated() {
                out.append("    child\(i): role=\(MenuBarItems.string(child, kAXRoleAttribute) ?? "-") title=\(MenuBarItems.string(child, kAXTitleAttribute) ?? "-") desc=\(MenuBarItems.string(child, kAXDescriptionAttribute) ?? "-") help=\(MenuBarItems.string(child, kAXHelpAttribute) ?? "-")")
            }
        }
        if let d = MenuBarManager.shared.divider?.button?.window { out.append("divider window frame=\(d.frame) number=\(d.windowNumber)") }
        out.append("\n== Windows at status level (CGWindowList)")
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let all = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        for (label, l) in [("on screen", list), ("all", all)] {
            let status = l.filter { ($0[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.statusWindow)) }
            out.append("\(label): \(status.count)")
            for w in status.prefix(80) {
                let b = (w[kCGWindowBounds as String] as? [String: CGFloat]) ?? [:]
                out.append("  #\(w[kCGWindowNumber as String] ?? "?") \(w[kCGWindowOwnerName as String] ?? "?") '\(w[kCGWindowName as String] ?? "")' x=\(b["X"] ?? -1) w=\(b["Width"] ?? -1) onscreen=\(w[kCGWindowIsOnscreen as String] ?? "?")")
            }
        }
        out.append("\n== All windows in the menu bar band (top 40 px of each screen)")
        for w in all {
            let b = (w[kCGWindowBounds as String] as? [String: CGFloat]) ?? [:]
            guard let y = b["Y"], let h = b["Height"], h <= 60, y < 1200, (b["Width"] ?? 0) > 0 else { continue }
            let top = NSScreen.screens.contains { s in abs(y - (NSScreen.screens[0].frame.maxY - s.frame.maxY)) < 2 }
            guard top else { continue }
            out.append("  #\(w[kCGWindowNumber as String] ?? "?") L\(w[kCGWindowLayer as String] ?? "?") \(w[kCGWindowOwnerName as String] ?? "?") '\(w[kCGWindowName as String] ?? "")' x=\(b["X"] ?? -1) y=\(y) w=\(b["Width"] ?? -1) h=\(h) on=\(w[kCGWindowIsOnscreen as String] ?? "?")")
        }
        if let w = (NSApp.delegate as? AppDelegate)?.statusItemWindowFrame { out.append("\nMacPanda status item window: \(w)") }
        out.append("Divider: \(MenuBarManager.shared.debugState)")
        return out.joined(separator: "\n")
    }

    static func write() {
        let r = report()
        try? r.write(toFile: "/tmp/macpanda-menubar.txt", atomically: true, encoding: .utf8)
    }
}
