import AppKit

/// The Panda Bar: hidden menu bar icons in a small bar under the menu bar (with names and search),
/// for when there's no room to show them in the menu bar itself (the notch, small screens).
/// Click one and its own menu opens, as if you had clicked it in the menu bar.
@MainActor
final class PandaBar: NSObject, NSSearchFieldDelegate {
    private static var current: PandaBar?

    static func toggle() { if current != nil { close() } else { show() } }

    static func show(search: Bool = false) {
        close()
        let b = PandaBar(search: search)
        current = b
        b.present()
    }

    static func close() {
        current?.panel.orderOut(nil)
        if let m = current?.monitor { NSEvent.removeMonitor(m) }
        current = nil
    }

    static var isOpen: Bool { current != nil }
    static var itemTitlesForTesting: [String] { current?.shownItems.map(\.displayName) ?? [] }

    private let panel: NSPanel
    private let searchField = NSSearchField()
    private let grid = NSStackView()
    private var items: [(item: MenuBarItem, section: MenuBarManager.Section)] = []
    private var shownItems: [MenuBarItem] = []
    private let withSearch: Bool
    private var monitor: Any?

    private init(search: Bool) {
        withSearch = search
        panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 80),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let fx = NSVisualEffectView()
        fx.material = .menu
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 12
        fx.layer?.masksToBounds = true
        panel.contentView = fx

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: fx.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: fx.bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: fx.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: fx.trailingAnchor, constant: -10),
        ])
        if search {
            searchField.placeholderString = "Search menu bar icons"
            searchField.delegate = self
            searchField.widthAnchor.constraint(equalToConstant: 380).isActive = true
            stack.addArrangedSubview(searchField)
        }
        grid.orientation = .vertical
        grid.alignment = .leading
        grid.spacing = 4
        stack.addArrangedSubview(grid)
    }

    private func present() {
        let m = MenuBarManager.shared
        items = m.layout()
        if !withSearch { items = items.filter { $0.section != .shown } }
        rebuild(filter: "")
        let size = panel.contentView!.fittingSize
        // Under the ‹ divider on the screen you're using.
        let screen = NSScreen.underMouse
        let barBottom = screen.visibleFrame.maxY
        var x = screen.frame.maxX - size.width - 10
        if let d = m.divider?.button?.window?.frame, NSMouseInRect(NSPoint(x: d.midX, y: d.midY), screen.frame, false) {
            x = min(max(screen.frame.minX + 10, d.midX - size.width + 40), screen.frame.maxX - size.width - 10)
        }
        panel.setFrame(NSRect(x: x, y: barBottom - size.height - 6, width: max(size.width, 220), height: size.height), display: true)
        if SelfTest.isRunning { panel.setFrameOrigin(NSPoint(x: -30000, y: -30000)) }
        if withSearch {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(searchField)
        } else {
            panel.orderFrontRegardless()
        }
        Motion.popIn(panel, rise: -6, duration: 0.16)
        // Click anywhere else: close.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            MainActor.assumeIsolated { PandaBar.close() }
        }
    }

    private func rebuild(filter: String) {
        grid.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let q = filter.lowercased().trimmingCharacters(in: .whitespaces)
        let list = items.filter { q.isEmpty || $0.item.displayName.lowercased().contains(q) || $0.item.appName.lowercased().contains(q) }
        shownItems = list.map(\.item)
        if list.isEmpty {
            let msg = items.isEmpty ? (AXIsProcessTrusted() ? "No hidden icons. ⌘-drag icons to the left of ‹ to hide them."
                                                            : "Allow MacPanda in Accessibility to list menu bar icons.")
                                    : "No icon matches “\(filter)”"
            grid.addArrangedSubview(Kit.label(msg, size: 12, color: .secondaryLabelColor))
            return
        }
        for section in MenuBarManager.Section.allCases {
            let s = list.filter { $0.section == section }
            guard !s.isEmpty else { continue }
            if withSearch || section == .alwaysHidden {
                grid.addArrangedSubview(Kit.label(section.title.uppercased(), size: 9.5, weight: .semibold, color: .tertiaryLabelColor))
            }
            var row: [NSView] = []
            for (i, e) in s.enumerated() {
                row.append(chip(e.item))
                if row.count == 4 || i == s.count - 1 { grid.addArrangedSubview(Kit.hstack(row, spacing: 4)); row = [] }
            }
        }
    }

    private func chip(_ item: MenuBarItem) -> NSView {
        let b = ClosureButton(title: " " + MenuBarSymbols.shortName(item)) { PandaBar.close(); MenuBarManager.shared.open(item) }
        b.image = MenuBarSymbols.image(item)
        b.imagePosition = .imageLeading
        b.bezelStyle = .recessed
        b.controlSize = .regular
        b.font = .systemFont(ofSize: 12)
        b.toolTip = item.displayName
        b.widthAnchor.constraint(lessThanOrEqualToConstant: 160).isActive = true
        return b
    }

    func controlTextDidChange(_ obj: Notification) {
        rebuild(filter: searchField.stringValue)
        let size = panel.contentView!.fittingSize
        var f = panel.frame
        f.origin.y = f.maxY - size.height
        f.size.height = size.height
        panel.setFrame(f, display: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)), let first = shownItems.first {
            PandaBar.close(); MenuBarManager.shared.open(first); return true
        }
        if sel == #selector(NSResponder.cancelOperation(_:)) { PandaBar.close(); return true }
        return false
    }
}

final class KeyablePanel: NSPanel { override var canBecomeKey: Bool { true } }

/// Readable names and symbols for Apple's own items (whose app icon would just be Control Center's).
enum MenuBarSymbols {
    private static let known: [(String, String)] = [
        ("wi-fi", "wifi"), ("wifi", "wifi"), ("battery", "battery.75percent"), ("bluetooth", "dot.radiowaves.left.and.right"),
        ("sound", "speaker.wave.2.fill"), ("volume", "speaker.wave.2.fill"), ("focus", "moon.fill"), ("do not disturb", "moon.fill"),
        ("display", "sun.max"), ("brightness", "sun.max"), ("now playing", "play.circle"), ("clock", "clock"), ("spotlight", "magnifyingglass"),
        ("siri", "mic.circle"), ("user", "person.crop.circle"), ("fast user switching", "person.crop.circle"), ("keyboard", "keyboard"),
        ("input", "keyboard"), ("airdrop", "airplayaudio"), ("screen mirroring", "rectangle.on.rectangle"), ("time machine", "clock.arrow.circlepath"),
        ("vpn", "network.badge.shield.half.filled"), ("control center", "switch.2"), ("weather", "cloud.sun"), ("accessibility", "accessibility"),
        ("stage manager", "rectangle.stack"), ("hearing", "ear"), ("screen recording", "record.circle"), ("text size", "textformat.size"),
    ]

    /// By identifier ("com.apple.menuextra.wifi"), which doesn't change with language or state.
    private static let byID: [String: String] = [
        "wifi": "wifi", "battery": "battery.75percent", "bluetooth": "dot.radiowaves.left.and.right", "sound": "speaker.wave.2.fill",
        "focusmode": "moon.fill", "display": "sun.max", "now-playing": "play.circle", "clock": "clock", "controlcenter": "switch.2",
        "spotlight": "magnifyingglass", "siri": "mic.circle", "user": "person.crop.circle", "textinput": "keyboard", "airdrop": "airplayaudio",
        "screenmirroring": "rectangle.on.rectangle", "timemachine": "clock.arrow.circlepath", "vpn": "network.badge.shield.half.filled",
        "weather": "cloud.sun", "stagemanager": "rectangle.stack", "accessibility": "accessibility", "hearing": "ear",
    ]

    static func image(_ item: MenuBarItem) -> NSImage? {
        if item.isSystem, let id = item.identifier?.components(separatedBy: "menuextra.").last, let s = byID[id] {
            return NSImage(systemSymbolName: s, accessibilityDescription: id)?.withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        }
        let name = (item.title ?? item.detail ?? "").lowercased().replacingOccurrences(of: "\u{2011}", with: "-")
        if item.bundleID?.hasPrefix("com.apple.") == true, let s = known.first(where: { name.contains($0.0) })?.1 {
            return NSImage(systemSymbolName: s, accessibilityDescription: name)?.withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        }
        guard let icon = item.icon?.copy() as? NSImage else { return NSImage(systemSymbolName: "app", accessibilityDescription: nil) }
        icon.size = NSSize(width: 18, height: 18)
        return icon
    }

    static func shortName(_ item: MenuBarItem) -> String {
        let n = item.displayName
        return n.count > 18 ? String(n.prefix(17)) + "…" : n
    }
}

extension MenuBarManager {
    func rehideWhenMenuCloses(started: Date) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            let busy = Self.someMenuIsOpen() || self.mouseInMenuBar() || NSApp.windows.contains { $0.isVisible && $0.level.rawValue >= NSWindow.Level.popUpMenu.rawValue }
            if (busy || Date().timeIntervalSince(started) < 1.2) && Date().timeIntervalSince(started) < 300 {
                self.rehideWhenMenuCloses(started: started)
            } else if !self.collapsed {
                self.setCollapsed(true)
            }
        }
    }

    /// Opens an icon's menu: shows its section for a moment, then clicks it for you.
    func open(_ item: MenuBarItem) {
        let wasCollapsed = collapsed
        let sec = layout().first { $0.item.key == item.key }?.section ?? .shown
        if sec == .alwaysHidden { expandAll() } else if wasCollapsed && sec != .shown { setCollapsed(false) }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: sec == .shown ? 0 : 300_000_000)
            guard let now = MenuBarItems.all().first(where: { $0.key == item.key }) else { NSSound.beep(); return }
            if !now.press() {
                // Some apps only react to a real click.
                let src = CGEventSource(stateID: .combinedSessionState)
                let p = CGPoint(x: now.frame.midX, y: now.frame.midY)
                for t in [CGEventType.leftMouseDown, .leftMouseUp] {
                    CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
                }
            }
            // Shown only to open it: hide again once its menu closes.
            if wasCollapsed && sec != .shown { self.rehideWhenMenuCloses(started: Date()) }
        }
    }
}
