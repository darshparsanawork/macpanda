import AppKit

/// Moves a menu bar icon between sections the way you would: a ⌘-drag in the menu bar.
/// macOS then remembers the new position like any manual arrangement.
///
/// Careful by design: the pointer is put back where it was, the drag is short and steady,
/// nothing happens while you're holding a mouse button, and every move is checked afterwards.
@MainActor
enum MenuBarMover {
    enum Outcome: Equatable { case moved, alreadyThere, failed(String) }

    static func move(_ item: MenuBarItem, to target: MenuBarManager.Section) async -> Outcome {
        guard AXIsProcessTrusted() else { return .failed("MacPanda needs Accessibility to move icons") }
        let m = MenuBarManager.shared
        guard m.divider != nil else { return .failed("Menu Bar Icons is off") }
        if target == .alwaysHidden && m.alwaysDivider == nil { Prefs.menuBarAlwaysHiddenSection = true; m.syncAlwaysDivider() }
        // Everything visible while moving.
        let wasCollapsed = m.collapsed
        m.expandAll()
        try? await Task.sleep(nanoseconds: 350_000_000)
        defer { if wasCollapsed { m.setCollapsed(true) } else { m.scheduleRehide() } }

        guard NSEvent.pressedMouseButtons == 0 else { return .failed("Let go of the mouse button and try again") }
        for attempt in 0..<2 {
            guard let first = MenuBarItems.all().first(where: { $0.key == item.key }) else { return .failed("That icon isn't in the menu bar right now") }
            if m.section(of: first, dividers: m.dividerFrames()) == target { return attempt == 0 ? .alreadyThere : .moved }
            // A full-screen app hides that display's menu bar: bring it down first, then read positions again.
            guard await revealMenuBar(at: CGPoint(x: first.frame.midX, y: first.frame.midY)) else {
                return .failed("The menu bar on that display is hidden (an app is in full screen). Leave full screen and try again")
            }
            guard let current = MenuBarItems.all().first(where: { $0.key == item.key }) else { return .failed("That icon isn't in the menu bar right now") }
            let dividers = m.dividerFrames()
            guard let main = dividers.main else { return .failed("Couldn't find the ‹ divider") }
            // Drop point: just left of a divider (to hide) or just right of ‹ (to show).
            let y = current.frame.midY
            let dropX: CGFloat
            switch target {
            case .shown: dropX = main.maxX + 4
            case .hidden: dropX = main.minX - 4
            case .alwaysHidden: dropX = (dividers.always ?? main).minX - 4
            }
            _ = await drag(from: CGPoint(x: current.frame.midX, y: y), to: CGPoint(x: dropX, y: y))
            try? await Task.sleep(nanoseconds: 450_000_000)
            if let after = MenuBarItems.all().first(where: { $0.key == item.key }), m.section(of: after, dividers: m.dividerFrames()) == target {
                m.rememberSections()
                NotificationCenter.default.post(name: MenuBarManager.didChange, object: nil)
                return .moved
            }
        }
        m.rememberSections()
        NotificationCenter.default.post(name: MenuBarManager.didChange, object: nil)
        return .failed("macOS didn't accept the move. Try ⌘-dragging it yourself")
    }

    /// Moves ‹ to the far left, so every icon is in the Shown section ("Show All").
    static func showAll() async -> Outcome {
        guard AXIsProcessTrusted() else { return .failed("MacPanda needs Accessibility to move icons") }
        let m = MenuBarManager.shared
        m.expandAll()
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard let d = m.dividerFrames().main else { return .failed("Couldn't find the ‹ divider") }
        let leftmost = MenuBarItems.all().filter { $0.frame.maxX < d.minX + 1 && $0.frame.minY < d.maxY }.map(\.frame.minX).min()
        guard let target = leftmost else { return .alreadyThere }
        guard await revealMenuBar(at: CGPoint(x: d.midX, y: d.midY)) else { return .failed("The menu bar on that display is hidden (full screen)") }
        let now = m.dividerFrames().main ?? d
        _ = await drag(from: CGPoint(x: now.midX, y: now.midY), to: CGPoint(x: target - 6, y: now.midY))
        try? await Task.sleep(nanoseconds: 450_000_000)
        m.rememberSections()
        let left = m.layout().filter { $0.section != .shown }.count
        NotificationCenter.default.post(name: MenuBarManager.didChange, object: nil)
        return left == 0 ? .moved : .failed("\(left) icons are still left of ‹")
    }

    /// Is a menu bar actually on screen at this point (top-left coordinates)?
    static func menuBarVisible(at p: CGPoint) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { w in
            guard (w[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.mainMenuWindow)) || (w[kCGWindowName as String] as? String) == "Menubar",
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            return CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0).insetBy(dx: 0, dy: -2).contains(p)
        }
    }

    /// Brings down a hidden menu bar (full screen / auto-hide) by resting the pointer on the top edge.
    static func revealMenuBar(at p: CGPoint) async -> Bool {
        if menuBarVisible(at: p) { return true }
        let src = CGEventSource(stateID: .hidSystemState)
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let screenTop = NSScreen.screens.map { CGRect(x: $0.frame.minX, y: primaryH - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height) }
            .first { $0.insetBy(dx: 0, dy: -4).contains(p) }?.minY ?? (p.y - 12)
        let top = CGPoint(x: p.x, y: screenTop)   // the very top edge: where macOS reveals a hidden menu bar
        for i in 0..<14 {
            let q = CGPoint(x: top.x + CGFloat(i % 2), y: top.y)
            CGWarpMouseCursorPosition(q)
            CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: q, mouseButton: .left)?.post(tap: .cghidEventTap)
            try? await Task.sleep(nanoseconds: 90_000_000)
            if i > 4 && menuBarVisible(at: p) { try? await Task.sleep(nanoseconds: 250_000_000); return true }
        }
        return menuBarVisible(at: p)
    }

    /// A ⌘-drag from one point to another, with the pointer restored afterwards. Posted like a
    /// physical one: ⌘ goes down first (a real key event), the icon is held a moment, then moved
    /// in small steps, dropped, and ⌘ released.
    static func drag(from a: CGPoint, to b: CGPoint) async -> Bool {
        let src = CGEventSource(stateID: .hidSystemState)
        let saved = CGEvent(source: nil)?.location ?? .zero
        func key(_ down: Bool) {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: 55, keyDown: down) else { return }   // left ⌘
            e.flags = down ? .maskCommand : []
            e.post(tap: .cghidEventTap)
        }
        func mouse(_ type: CGEventType, _ p: CGPoint) {
            guard let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: .left) else { return }
            e.flags = .maskCommand
            if type == .leftMouseDown || type == .leftMouseUp { e.setIntegerValueField(.mouseEventClickState, value: 1) }
            e.post(tap: .cghidEventTap)
        }
        func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
        CGWarpMouseCursorPosition(a)
        await pause(40)
        key(true)
        await pause(60)
        mouse(.mouseMoved, a)
        await pause(30)
        mouse(.leftMouseDown, a)
        await pause(250)                 // macOS "picks up" the icon after a short hold
        let steps = 24
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y))
            await pause(18)
        }
        await pause(150)
        mouse(.leftMouseUp, b)
        await pause(60)
        key(false)
        await pause(40)
        CGWarpMouseCursorPosition(saved)
        CGAssociateMouseAndMouseCursorPosition(1)
        return true
    }
}
