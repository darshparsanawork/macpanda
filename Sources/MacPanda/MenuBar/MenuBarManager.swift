import AppKit
import CMenuBar

/// Menu Bar Icons: keeps the menu bar tidy by hiding icons you rarely use behind a small ‹ next to 🐼.
///
/// Sections, left to right:  [ always hidden ] ⋮ [ hidden ] ‹ [ shown ] 🐼
/// - Icons between ⋮ and ‹ appear when you click ‹ (or hover the menu bar, or press the shortcut)
///   and hide again a few seconds later.
/// - Icons left of ⋮ stay hidden; they're one click away in the Panda Bar or Search.
/// - You arrange them by ⌘-dragging, or from Dashboard → Menu Bar Icons, which moves them for you.
///
/// How hiding works:
/// - macOS 27+: macOS can restrict the menu bar to an allow-list of apps (the mechanism behind exam
///   mode). Hiding = allowing every app except the ones left of ‹; macOS removes the rest and
///   reflows the bar itself, so nothing ends up behind the notch. Hiding is per app, and macOS's
///   own icons (Wi-Fi, battery, clock…) always stay. (Found by Hidden Bar; see CMenuBar.)
/// - macOS 14–26: the ‹ divider grows very wide, which pushes the icons to its left out of the
///   menu bar, and shrinks back to show them (the classic trick every manager uses).
/// macOS remembers where every icon sits, so the layout survives restarts.
@MainActor
final class MenuBarManager: NSObject {
    static let shared = MenuBarManager()
    static let didChange = Notification.Name("MacPandaMenuBarIconsChanged")

    private(set) var divider: NSStatusItem?
    private(set) var alwaysDivider: NSStatusItem?
    private(set) var collapsed = false
    private var rehideTimer: Timer?
    private var hoverMonitor: Any?
    private var hoverWork: DispatchWorkItem?
    private var screenObserver: NSObjectProtocol?
    private var launchObserver: NSObjectProtocol?
    private var clockMonitor: Any?
    /// macOS 27: the restriction currently held (nil = every icon visible).
    private var assertion: AnyObject?
    private(set) var lastError: String?

    /// macOS 27's allow-list hiding is available (else the classic wide divider).
    static let usesNative: Bool = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 && MPMenuBarVisibilityAvailable()
    var isRestricted: Bool { assertion != nil }

    static let collapsedLength: CGFloat = 10_000
    static let dividerLength: CGFloat = 16
    static let dividerID = "MacPanda.divider"
    static let dividerTip = "Hidden icons: click to show · right-click for options"
    static let alwaysTip = "Always hidden: icons left of this stay out of the menu bar"
    static let alwaysID = "MacPanda.alwaysHidden"

    var isEnabled: Bool { Modules.isEnabled(.menuBarIcons) }

    var debugState: String {
        guard let d = divider else { return "none" }
        return "native=\(Self.usesNative) restricted=\(isRestricted) error=\(lastError ?? "-") length=\(d.length) collapsed=\(collapsed) hiddenApps=\(Prefs.menuBarHiddenApps.sorted()) alwaysApps=\(Prefs.menuBarAlwaysApps.sorted())"
    }

    // MARK: Start / stop

    /// Matches the module switch. Call at launch (after the 🐼 item exists, so the dividers land left of it).
    func sync() {
        if isEnabled { start() } else { stop() }
    }

    private func start() {
        if divider == nil {
            let d = NSStatusBar.system.statusItem(withLength: Self.dividerLength)
            d.autosaveName = Self.dividerID
            d.behavior = []          // can't be ⌘-dragged out of the menu bar by accident
            if let b = d.button {
                b.target = self
                b.action = #selector(dividerClicked(_:))
                b.sendAction(on: [.leftMouseUp, .rightMouseUp])
                b.setAccessibilityIdentifier(Self.dividerID)
                b.setAccessibilityLabel("MacPanda: show hidden icons")
                b.toolTip = Self.dividerTip
            }
            divider = d
        }
        syncAlwaysDivider()
        installHover()
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MenuBarManager.shared.refreshLook() }
            }
        }
        if Self.usesNative && launchObserver == nil {
            // An app that starts while icons are hidden isn't on the allow-list yet: add it (unless you hid it).
            launchObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    let m = MenuBarManager.shared
                    if m.isRestricted { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { m.applyRestriction() } }
                }
            }
            installClockWatcher()
        }
        // Start tidy: hidden icons hidden (after a moment, so every app's icons are in the bar to be read).
        DispatchQueue.main.asyncAfter(deadline: .now() + (Self.usesNative ? 2 : 0)) {
            MenuBarManager.shared.setCollapsed(Prefs.menuBarHideOnStart, animated: false)
        }
    }

    func stop() {
        rehideTimer?.invalidate()
        lift()
        if let o = launchObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        launchObserver = nil
        if let c = clockMonitor { NSEvent.removeMonitor(c) }
        clockMonitor = nil
        if let d = divider { NSStatusBar.system.removeStatusItem(d) }
        if let a = alwaysDivider { NSStatusBar.system.removeStatusItem(a) }
        divider = nil; alwaysDivider = nil
        collapsed = false
        if let m = hoverMonitor { NSEvent.removeMonitor(m) }
        hoverMonitor = nil
        PandaBar.close()
    }

    func syncAlwaysDivider() {
        if Prefs.menuBarAlwaysHiddenSection, divider != nil, alwaysDivider == nil {
            let a = NSStatusBar.system.statusItem(withLength: Self.dividerLength)
            a.autosaveName = Self.alwaysID
            a.behavior = []
            if let b = a.button {
                b.setAccessibilityIdentifier(Self.alwaysID)
                b.setAccessibilityLabel("MacPanda: always-hidden icons start here")
                b.toolTip = Self.alwaysTip
                b.target = self
                b.action = #selector(dividerClicked(_:))
                b.sendAction(on: [.leftMouseUp, .rightMouseUp])
            }
            alwaysDivider = a
        } else if !Prefs.menuBarAlwaysHiddenSection, let a = alwaysDivider {
            NSStatusBar.system.removeStatusItem(a)
            alwaysDivider = nil
        }
        refreshLook()
    }

    // MARK: Showing and hiding

    @objc private func dividerClicked(_ sender: NSStatusBarButton) {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true { showMenu(sender); return }
        if e?.modifierFlags.contains(.option) == true { PandaBar.toggle(); return }
        switch Prefs.menuBarRevealStyle {
        case 1: toggle()
        case 2: PandaBar.toggle()
        default:
            // macOS 27 makes room itself (icons that don't fit go into its « overflow).
            if collapsed && !Self.usesNative && !hiddenIconsFit() { PandaBar.toggle() } else { toggle() }
        }
    }

    func toggle() { setCollapsed(!collapsed) }

    /// Shows or hides the hidden section. The always-hidden section only shows while you arrange.
    func setCollapsed(_ c: Bool, animated: Bool = true, includeAlwaysHidden: Bool = false) {
        guard let d = divider else { return }
        rehideTimer?.invalidate()
        if Self.usesNative {
            // Read where everything sits while the bar is whole; restricted reads are stale.
            if !isRestricted { rememberSections() }
            collapsed = c
            if c { applyRestriction() }
            else if Prefs.menuBarAlwaysHiddenSection && !includeAlwaysHidden && !Prefs.menuBarAlwaysApps.isEmpty { applyRestriction(alwaysOnly: true) }
            else { lift() }
            if !c { scheduleRehide() }
        } else {
            collapsed = c
            if c {
                d.length = Self.collapsedLength
                alwaysDivider?.length = Self.collapsedLength
            } else {
                d.length = Self.dividerLength
                alwaysDivider?.length = includeAlwaysHidden ? Self.dividerLength : Self.collapsedLength
                scheduleRehide()
            }
        }
        refreshLook()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// Shows everything, both sections, for arranging (Dashboard editor). Rehides afterwards.
    func expandAll() {
        guard let d = divider else { return }
        collapsed = false
        lift()
        d.length = Self.dividerLength
        alwaysDivider?.length = Self.dividerLength
        refreshLook()
    }

    func scheduleRehide(after seconds: Double? = nil) {
        rehideTimer?.invalidate()
        let s = seconds ?? Double(Prefs.menuBarRehideSeconds)
        guard s > 0, !collapsed else { return }
        rehideTimer = Timer.scheduledTimer(withTimeInterval: s, repeats: false) { _ in
            MainActor.assumeIsolated {
                let m = MenuBarManager.shared
                // Not while you're in the menu bar or using one of its menus.
                if m.mouseInMenuBar() || Self.someMenuIsOpen() { m.scheduleRehide(after: 2); return }
                if !m.collapsed { m.setCollapsed(true) }
            }
        }
    }

    private func refreshLook() {
        guard let b = divider?.button else { return }
        let name = collapsed ? "chevron.compact.left" : "chevron.compact.right"
        b.image = NSImage(systemSymbolName: name, accessibilityDescription: collapsed ? "Show hidden icons" : "Hide icons")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        b.appearsDisabled = false
        b.alphaValue = Prefs.menuBarDividerVisible || !collapsed ? 1 : 0.0
        if let a = alwaysDivider?.button {
            a.image = NSImage(systemSymbolName: "circle.dotted", accessibilityDescription: "Always hidden")?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .regular))
            a.alphaValue = 0.55
        }
    }

    /// Would the hidden icons fit between the left edge of the status area (the notch, or the app's
    /// menus) and the shown icons? If not, the Panda Bar shows them instead.
    func hiddenIconsFit() -> Bool {
        guard AXIsProcessTrusted() else { return true }
        let l = layout()
        let hidden = l.filter { $0.section == .hidden }
        guard !hidden.isEmpty, let d = dividerFrames().main else { return true }
        let need = hidden.map(\.item.frame.width).reduce(0, +) + 8
        // Screen the divider is on, in AX (top-left) coordinates.
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        guard let screen = NSScreen.screens.first(where: { s in
            let cg = CGRect(x: s.frame.minX, y: primaryH - s.frame.maxY, width: s.frame.width, height: s.frame.height)
            return cg.contains(CGPoint(x: d.midX, y: d.midY))
        }) else { return true }
        let leftLimit: CGFloat
        if let r = screen.auxiliaryTopRightArea { leftLimit = screen.frame.minX + r.minX }   // right edge of the notch
        else { leftLimit = screen.frame.minX + screen.frame.width * 0.45 }                  // leave room for the app's menus
        let shownLeft = l.filter { $0.section == .shown }.map(\.item.frame.minX).min() ?? d.minX
        return min(shownLeft, d.minX) - leftLimit >= need
    }

    // MARK: macOS 27 allow-list

    /// Remembers which apps sit in each section (by bundle id), from an unrestricted read.
    func rememberSections() {
        guard AXIsProcessTrusted(), !isRestricted else { return }
        let l = layout(fresh: true)
        guard l.contains(where: { $0.item.pid != ProcessInfo.processInfo.processIdentifier }) else { return }
        let me = Bundle.main.bundleIdentifier ?? "com.macpanda.app"
        var hidden = Set<String>(), always = Set<String>(), shown = Set<String>()
        for e in l where !e.item.isSystem {
            guard let b = e.item.bundleID, b != me else { continue }
            switch e.section {
            case .shown: shown.insert(b)
            case .hidden: hidden.insert(b)
            case .alwaysHidden: always.insert(b)
            }
        }
        // An app with icons in several sections follows its most visible one.
        hidden.subtract(shown); always.subtract(shown); always.subtract(hidden)
        Prefs.menuBarHiddenApps = hidden
        Prefs.menuBarAlwaysApps = always
        if let clock = l.first(where: { $0.item.key.hasSuffix("menuextra.clock") }) { clockFrame = clock.item.frame }
    }

    /// Asks macOS to show only the allowed apps: everything running except the hidden ones.
    func applyRestriction(alwaysOnly: Bool = false) {
        let me = Bundle.main.bundleIdentifier ?? "com.macpanda.app"
        let blocked = alwaysOnly ? Prefs.menuBarAlwaysApps : Prefs.menuBarHiddenApps.union(Prefs.menuBarAlwaysApps)
        guard !blocked.isEmpty else { lift(); return }
        var allowed = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)).subtracting(blocked)
        allowed.insert(me)
        let system = (0..<64).map { NSNumber(value: $0) }   // macOS's own icons always stay
        let previous = assertion
        MPMenuBarVisibilityActivate(system, Array(allowed).sorted()) { a, err in
            MainActor.assumeIsolated {
                let m = MenuBarManager.shared
                if let a {
                    m.assertion = a as AnyObject
                    m.lastError = nil
                    if let p = previous, p !== a as AnyObject { MPMenuBarVisibilityInvalidate(p) }
                } else {
                    m.lastError = err
                    Log.event("menu bar restriction failed: \(err ?? "?")")
                }
                NotificationCenter.default.post(name: Self.didChange, object: nil)
            }
        }
    }

    /// Shows every icon again.
    func lift() {
        if let a = assertion { MPMenuBarVisibilityInvalidate(a) }
        assertion = nil
    }

    /// Where the clock was, for the click watcher below.
    private var clockFrame: CGRect?

    /// While icons are hidden, macOS ignores the clock (exam mode keeps Notification Center away).
    /// A click on it lifts the restriction, opens Notification Center, and hides again afterwards.
    private func installClockWatcher() {
        guard clockMonitor == nil else { return }
        clockMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { e in
            MainActor.assumeIsolated {
                let m = MenuBarManager.shared
                guard m.isRestricted, m.collapsed, let f = m.clockFrame else { return }
                let primaryH = NSScreen.screens.first?.frame.height ?? 0
                let loc = NSEvent.mouseLocation
                let p = CGPoint(x: loc.x, y: primaryH - loc.y)
                guard f.insetBy(dx: -2, dy: -3).contains(p) else { return }
                m.lift()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    MenuBarItems.all().first { $0.key.hasSuffix("menuextra.clock") }?.press()
                    m.rehideAfterNotificationCenter(started: Date())
                }
            }
        }
    }

    private func rehideAfterNotificationCenter(started: Date) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let open = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                .contains { ($0[kCGWindowOwnerName as String] as? String) == "Notification Center" && (($0[kCGWindowBounds as String] as? [String: CGFloat])?["Width"] ?? 0) > 200 }
            if (open || Date().timeIntervalSince(started) < 1.5) && Date().timeIntervalSince(started) < 600 {
                self.rehideAfterNotificationCenter(started: started)
            } else if self.collapsed {
                self.applyRestriction()
            }
        }
    }

    // MARK: Hover to show

    private func installHover() {
        if let m = hoverMonitor { NSEvent.removeMonitor(m); hoverMonitor = nil }
        guard Prefs.menuBarShowOnHover else { return }
        hoverMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { _ in
            MainActor.assumeIsolated { MenuBarManager.shared.mouseMoved() }
        }
    }

    func setHover(_ on: Bool) { Prefs.menuBarShowOnHover = on; installHover() }

    private func mouseMoved() {
        guard collapsed else {
            if mouseInMenuBar() { scheduleRehide() }
            return
        }
        if mouseInMenuBar(onlyRightSide: true) {
            guard hoverWork == nil else { return }
            let w = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    self?.hoverWork = nil
                    if self?.mouseInMenuBar(onlyRightSide: true) == true, self?.collapsed == true { self?.setCollapsed(false) }
                }
            }
            hoverWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
        } else {
            hoverWork?.cancel(); hoverWork = nil
        }
    }

    func mouseInMenuBar(onlyRightSide: Bool = false) -> Bool {
        let p = NSEvent.mouseLocation
        guard let s = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) else { return false }
        let barHeight = max(24, s.frame.maxY - s.visibleFrame.maxY)
        guard p.y >= s.frame.maxY - barHeight - 1 else { return false }
        if onlyRightSide {
            // Right of the notch, or the right half on screens without one.
            let start = s.auxiliaryTopRightArea.map { $0.minX } ?? s.frame.midX
            return p.x >= start
        }
        return true
    }

    /// True while any app shows a menu (a menu bar item's menu, a context menu…).
    static func someMenuIsOpen() -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let popUp = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return list.contains { ($0[kCGWindowLayer as String] as? Int) == popUp }
    }

    // MARK: Sections

    enum Section: Int, CaseIterable {
        case shown, hidden, alwaysHidden
        var title: String { ["Shown", "Hidden behind ‹", "Always hidden"][rawValue] }
    }

    /// Where an item sits relative to the dividers (positions from Accessibility).
    func section(of item: MenuBarItem, dividers: (main: CGRect?, always: CGRect?)) -> Section {
        // The divider grows to the right when it hides, so only its left edge is a reliable boundary.
        guard let d = dividers.main else { return .shown }
        if item.frame.midX >= d.minX { return .shown }
        if let a = dividers.always, item.frame.midX < a.minX { return .alwaysHidden }
        return .hidden
    }

    /// Current items with their sections (MacPanda's own dividers left out). While macOS 27 hides
    /// icons, positions are stale, so sections come from what was read before hiding.
    func layout(fresh: Bool = false) -> [(item: MenuBarItem, section: Section)] {
        let all = MenuBarItems.all()
        if Self.usesNative && isRestricted && !fresh {
            let mine = ProcessInfo.processInfo.processIdentifier
            return all.filter { !($0.pid == mine && (Self.isDivider($0, Self.dividerID, Self.dividerTip) || Self.isDivider($0, Self.alwaysID, Self.alwaysTip))) }
                .map { i in
                    let b = i.bundleID ?? ""
                    return (i, Prefs.menuBarAlwaysApps.contains(b) ? .alwaysHidden : Prefs.menuBarHiddenApps.contains(b) ? .hidden : .shown)
                }
        }
        let mine = ProcessInfo.processInfo.processIdentifier
        let main = all.first { $0.pid == mine && Self.isDivider($0, Self.dividerID, Self.dividerTip) }?.frame
        let always = all.first { $0.pid == mine && Self.isDivider($0, Self.alwaysID, Self.alwaysTip) }?.frame
        return all.filter { !($0.pid == mine && (Self.isDivider($0, Self.dividerID, Self.dividerTip) || Self.isDivider($0, Self.alwaysID, Self.alwaysTip))) }
            .map { ($0, section(of: $0, dividers: (main, always))) }
    }

    func dividerFrames() -> (main: CGRect?, always: CGRect?) {
        let mine = ProcessInfo.processInfo.processIdentifier
        let items = MenuBarItems.all().filter { $0.pid == mine }
        return (items.first { Self.isDivider($0, Self.dividerID, Self.dividerTip) }?.frame,
                items.first { Self.isDivider($0, Self.alwaysID, Self.alwaysTip) }?.frame)
    }

    static func isDivider(_ i: MenuBarItem, _ id: String, _ tip: String) -> Bool { i.identifier == id || i.help == tip }

    // MARK: Menu

    private func showMenu(_ sender: NSStatusBarButton) {
        let m = NSMenu()
        m.addItem(ClosureMenuItem(collapsed ? "Show Hidden Icons" : "Hide Icons") { MenuBarManager.shared.toggle() })
        m.addItem(ClosureMenuItem("Panda Bar (all hidden icons)") { PandaBar.show() })
        m.addItem(ClosureMenuItem("Search Menu Bar Icons…") { PandaBar.show(search: true) })
        m.addItem(.separator())
        m.addItem(ClosureMenuItem("Arrange Icons…") { Dashboard.show(.menuBarIcons) })
        let hover = ClosureMenuItem("Show When I Hover the Menu Bar") { MenuBarManager.shared.setHover(!Prefs.menuBarShowOnHover) }
        hover.state = Prefs.menuBarShowOnHover ? .on : .off
        m.addItem(hover)
        m.addItem(.separator())
        m.addItem(ClosureMenuItem("Turn Off Menu Bar Icons") { Modules.setEnabled(.menuBarIcons, false); MenuBarManager.shared.sync() })
        divider?.menu = m
        sender.performClick(nil)
        divider?.menu = nil
    }
}
