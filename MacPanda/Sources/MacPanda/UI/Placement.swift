import AppKit

/// Multi-display placement rules, used by every MacPanda window:
/// - A window opens on the display you're working on (the one under the pointer), not the main display.
/// - It's centred slightly above the middle and never larger than that display's visible area
///   (menu bar and Dock excluded).
/// - If it's already showing on that display, it isn't moved (your own placement wins).
extension NSScreen {
    /// The display whose frame contains the point (global Cocoa coordinates).
    static func containing(_ p: NSPoint) -> NSScreen? {
        screens.first { NSMouseInRect(p, $0.frame, false) }
    }

    /// The display showing most of `rect`, falling back to the one under the pointer.
    static func best(for rect: NSRect) -> NSScreen {
        screens.max { a, b in
            a.frame.intersection(rect).width * a.frame.intersection(rect).height
                < b.frame.intersection(rect).width * b.frame.intersection(rect).height
        }.flatMap { $0.frame.intersects(rect) ? $0 : nil } ?? underMouse
    }
}

extension NSWindow {
    /// Shows the window on the display under the pointer (see the rules above) and brings it forward.
    func presentOnActiveScreen() {
        let target = NSScreen.underMouse
        if !(isVisible && screen == target) {
            let visible = target.visibleFrame
            let w = min(frame.width, visible.width * 0.95)
            let h = min(frame.height, visible.height * 0.95)
            let y = min(visible.maxY - h, visible.midY - h / 2 + visible.height * 0.04)
            setFrame(NSRect(x: visible.midX - w / 2, y: max(visible.minY, y), width: w, height: h), display: false)
        }
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
    }

    /// Keeps the window fully inside a visible display after displays are rearranged or unplugged.
    func keepOnScreen() {
        let target = NSScreen.best(for: frame)
        let v = target.visibleFrame
        var f = frame
        f.size.width = min(f.width, v.width); f.size.height = min(f.height, v.height)
        f.origin.x = min(max(f.minX, v.minX), v.maxX - f.width)
        f.origin.y = min(max(f.minY, v.minY), v.maxY - f.height)
        if f != frame { setFrame(f, display: true) }
    }
}
