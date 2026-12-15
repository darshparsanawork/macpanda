import AppKit

/// What opens when you click 🐼 in the menu bar: tiles for the tools you pinned (Dashboard → General →
/// Menu bar panel), a battery strip, and quick links. Right-click the icon for the classic menu.
@MainActor
final class MenuBarPanel: NSObject, NSPopoverDelegate {
    static let shared = MenuBarPanel()
    private var popover: NSPopover?

    var isShown: Bool { popover?.isShown ?? false }

    func toggle(from button: NSStatusBarButton) {
        if let p = popover, p.isShown { p.performClose(nil); return }
        let p = NSPopover()
        p.behavior = .transient
        p.animates = true
        p.delegate = self
        let vc = NSViewController()
        vc.view = build()
        p.contentViewController = vc
        popover = p
        NSApp.activate(ignoringOtherApps: true)
        p.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        Log.event("menu bar panel opened")
    }

    func close() { popover?.performClose(nil) }

    func viewForTesting() -> NSView { build() }

    func popoverDidClose(_ notification: Notification) {
        popover = nil
        DispatchQueue.main.async { Memory.relieve() }
    }

    private func run(_ a: Action) {
        close()
        // Let the popover fade before the screen is frozen for capture.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { AppDelegate.perform(a) }
    }

    // MARK: Layout

    private static let width: CGFloat = 348
    private static let tile = NSSize(width: 100, height: 90)

    private func build() -> NSView {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 12
        root.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 12, right: 14)
        root.translatesAutoresizingMaskIntoConstraints = false
        root.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        let inner = Self.width - 28

        func full(_ v: NSView) {
            root.addArrangedSubview(v)
            v.widthAnchor.constraint(equalToConstant: inner).isActive = true
        }

        // Header
        let logo = NSImageView(image: NSApp.applicationIconImage)
        logo.translatesAutoresizingMaskIntoConstraints = false
        logo.widthAnchor.constraint(equalToConstant: 26).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 26).isActive = true
        let gear = iconButton("gearshape", tip: "Dashboard (⌘,)") { [weak self] in self?.close(); Dashboard.show(.home) }
        let quit = iconButton("power", tip: "Quit MacPanda") { NSApp.terminate(nil) }
        full(Kit.hstack([logo, Kit.label("MacPanda", size: 14, weight: .bold), Kit.spacer(), gear, quit], spacing: 8))

        if Modules.isEnabled(.screenshot), !CGPreflightScreenCaptureAccess() {
            let warn = Kit.button("Allow Screen Recording…", symbol: "lock.shield") { [weak self] in
                self?.close(); ScreenshotTool.shared.showPermissionHelp()
            }
            full(warn)
        }

        let pins = Prefs.menuBarPins
        var anyTiles = false
        for module in ModuleID.allCases where Modules.isEnabled(module) {
            let actions = module.actions.filter { pins.contains($0.rawValue) }
            guard !actions.isEmpty else { continue }
            anyTiles = true
            root.addArrangedSubview(section(module.name.uppercased()))
            let tiles: [NSView] = actions.map { a in
                let t = Tile(symbol: a.symbol, title: a.shortTitle, detail: ShortcutStore.shortcut(for: a)?.display ?? "",
                             tint: module.tint, size: Self.tile) { [weak self] in self?.run(a) }
                t.detailColor = NSColor.labelColor.withAlphaComponent(0.72)
                return t
            }
            for row in stride(from: 0, to: tiles.count, by: 3) {
                root.addArrangedSubview(Kit.hstack(Array(tiles[row..<min(row + 3, tiles.count)]), spacing: 10))
            }
            if module == .screenshot, LastCapture.exists {
                full(linkRow("arrow.uturn.backward", "Reopen last screenshot") { [weak self] in
                    self?.close(); ScreenshotTool.shared.reopenLast()
                })
            }
        }

        if pins.contains("linkCleaner") {
            root.addArrangedSubview(section("LINK CLEANER"))
            let on = Modules.isEnabled(.linkCleaner)
            let sw = Kit.toggle(on) { Modules.setEnabled(.linkCleaner, $0) }
            sw.controlSize = .small
            let text = on ? "On · \(Prefs.linkCleanerCount) links cleaned" : "Off · copy links without trackers"
            full(Kit.hstack([Kit.symbol("link", size: 15, color: ModuleID.linkCleaner.tint),
                             Kit.label(text, size: 12.5, weight: .medium), Kit.spacer(), sw], spacing: 10))
        }

        if Modules.isEnabled(.battery), pins.contains("battery"), let b = Battery.read() {
            root.addArrangedSubview(section("BATTERY"))
            full(BatteryStrip(status: b) { [weak self] in self?.close(); Dashboard.show(.battery) })
        }

        if !anyTiles && !pins.contains("battery") && !pins.contains("linkCleaner") {
            full(Kit.wrapping("Nothing pinned yet. Choose tools in Customize.", size: 12, width: inner))
        }

        let footer = Kit.hstack([
            linkButton("Customize…") { [weak self] in self?.close(); Dashboard.show(.general) },
            Kit.spacer(),
            Kit.label(String(format: "%.0f MB", Memory.footprintMB()), size: 11, color: .secondaryLabelColor),
        ])
        root.addArrangedSubview(Kit.separator())
        root.arrangedSubviews.last?.widthAnchor.constraint(equalToConstant: inner).isActive = true
        full(footer)

        let container = NSView()
        container.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            root.topAnchor.constraint(equalTo: container.topAnchor),
            root.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        container.layoutSubtreeIfNeeded()
        container.setFrameSize(root.fittingSize)
        return container
    }

    private func section(_ s: String) -> NSView {
        Kit.label(s, size: 10.5, weight: .semibold, color: .tertiaryLabelColor)
    }

    private func iconButton(_ symbol: String, tip: String, _ action: @escaping @MainActor () -> Void) -> NSButton {
        let b = ClosureButton(title: "", action: action)
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        b.isBordered = false
        b.contentTintColor = .secondaryLabelColor
        b.toolTip = tip
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: 24).isActive = true
        b.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return b
    }

    private func linkButton(_ title: String, _ action: @escaping @MainActor () -> Void) -> NSButton {
        let b = ClosureButton(title: title, action: action)
        b.isBordered = false
        b.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.controlAccentColor,
        ])
        return b
    }

    private func linkRow(_ symbol: String, _ title: String, _ action: @escaping @MainActor () -> Void) -> NSView {
        let b = ClosureButton(title: " " + title, action: action)
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        b.imagePosition = .imageLeading
        b.isBordered = false
        b.contentTintColor = .secondaryLabelColor
        b.font = .systemFont(ofSize: 12)
        return Kit.hstack([b, Kit.spacer()])
    }
}

/// Battery line in the menu-bar panel: icon, percentage, state, a thin level bar with the limit marked.
final class BatteryStrip: NSControl {
    private let status: BatteryStatus
    private let onPress: @MainActor () -> Void
    private var hovering = false { didSet { needsDisplay = true } }

    init(status: BatteryStatus, onPress: @escaping @MainActor () -> Void) {
        self.status = status
        self.onPress = onPress
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 64).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        setAccessibilityRole(.button)
        setAccessibilityLabel("Battery \(status.percent)%, \(status.stateText)")
        toolTip = "Open battery details"
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let tint = ModuleID.battery.tint
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        (hovering ? tint.withAlphaComponent(0.14) : Kit.cardBG).setFill(); card.fill()
        (hovering ? tint.withAlphaComponent(0.5) : Kit.cardBorder).setStroke(); card.lineWidth = 1; card.stroke()

        if let img = NSImage(systemSymbolName: status.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 20, weight: .regular).applying(.init(paletteColors: [status.isCharging ? .systemGreen : tint]))) {
            let s = img.size
            img.draw(in: NSRect(x: 14, y: 12 + (22 - s.height) / 2, width: s.width, height: s.height))
        }
        NSAttributedString(string: "\(status.percent)%", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .bold), .foregroundColor: NSColor.labelColor,
        ]).draw(at: NSPoint(x: 52, y: 11))
        let state = status.isCharging ? status.stateText
            : status.onAdapter ? (status.chargeLimit.map { $0 < 100 && status.percent >= $0 - 5 ? "Held at \($0)% · on adapter power" : nil } ?? nil) ?? "On adapter power"
            : status.stateText
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: state, attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .medium), .foregroundColor: NSColor.labelColor.withAlphaComponent(0.78), .paragraphStyle: para,
        ]).draw(in: NSRect(x: 102, y: 14, width: bounds.width - 114, height: 16))

        // Level bar with the charge-limit marker.
        let bar = NSRect(x: 14, y: 44, width: bounds.width - 28, height: 6)
        NSColor.tertiaryLabelColor.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: bar, xRadius: 3, yRadius: 3).fill()
        var fill = bar; fill.size.width = bar.width * CGFloat(status.percent) / 100
        (status.isCharging ? NSColor.systemGreen : tint).setFill()
        NSBezierPath(roundedRect: fill, xRadius: 3, yRadius: 3).fill()
        if let l = status.chargeLimit, l < 100 {
            let x = bar.minX + bar.width * CGFloat(l) / 100
            NSColor.labelColor.withAlphaComponent(0.7).setFill()
            NSBezierPath(roundedRect: NSRect(x: x - 1, y: bar.minY - 3, width: 2, height: bar.height + 6), xRadius: 1, yRadius: 1).fill()
        }
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress() } }
    override func accessibilityPerformPress() -> Bool { onPress(); return true }
}
