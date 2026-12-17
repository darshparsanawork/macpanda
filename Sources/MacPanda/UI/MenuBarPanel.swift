import AppKit

/// What opens when you click 🐼 in the menu bar: one widget per tool, in the order you choose
/// (Dashboard → Menu Bar). The optional separate icons (Clipboard, AI Usage) open the same widgets
/// on their own. Right-click 🐼 for the classic menu.
@MainActor
final class MenuBarPanel: NSObject, NSPopoverDelegate {
    static let shared = MenuBarPanel()
    private var popover: NSPopover?
    /// Widget shown alone (from a separate menu-bar icon), or nil for the full 🐼 panel.
    private var only: MenuWidget?

    var isShown: Bool { popover?.isShown ?? false }

    func toggle(from button: NSStatusBarButton, only widget: MenuWidget? = nil) {
        if let p = popover, p.isShown {
            let same = widget == only
            p.performClose(nil)
            if same { return }
        }
        only = widget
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
        if widget == .aiUsage || (widget == nil && Prefs.menuBarWidgets.contains(.aiUsage)) { AIUsage.shared.refreshHistory() }
        Log.event("menu bar panel opened\(widget.map { " (\($0.rawValue))" } ?? "")")
    }

    func close() { popover?.performClose(nil) }

    func viewForTesting(only widget: MenuWidget? = nil) -> NSView { only = widget; defer { only = nil }; return build() }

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
        root.spacing = 10
        root.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 12, right: 14)
        root.translatesAutoresizingMaskIntoConstraints = false
        root.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        let inner = Self.width - 28

        func full(_ v: NSView) {
            root.addArrangedSubview(v)
            v.widthAnchor.constraint(equalToConstant: inner).isActive = true
        }

        // Header
        let logo = NSImageView(image: only.map { NSImage(systemSymbolName: $0.module.symbol, accessibilityDescription: nil)! } ?? NSApp.applicationIconImage)
        logo.contentTintColor = only?.module.tint
        logo.translatesAutoresizingMaskIntoConstraints = false
        logo.widthAnchor.constraint(equalToConstant: 24).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let gear = iconButton("gearshape", tip: "Dashboard") { [weak self] in
            self?.close(); Dashboard.show(self?.only?.module.page ?? .home)
        }
        var header: [NSView] = [logo, Kit.label(only?.module.name ?? "MacPanda", size: 14, weight: .bold), Kit.spacer(), gear]
        if only == nil { header.append(iconButton("power", tip: "Quit MacPanda") { NSApp.terminate(nil) }) }
        full(Kit.hstack(header, spacing: 8))

        if only == nil, Modules.isEnabled(.screenshot), !CGPreflightScreenCaptureAccess() {
            full(Kit.button("Finish setup: allow Screen Recording…", symbol: "lock.shield") { [weak self] in
                self?.close(); Setup.show(at: .permissions)
            })
        }

        let widgets = only.map { [$0] } ?? Prefs.menuBarWidgets
        var shown = 0
        for w in widgets where Modules.isEnabled(w.module) {
            let views = widgetViews(w, inner: inner)
            guard !views.isEmpty else { continue }
            if only == nil { root.addArrangedSubview(section(w.module.name.uppercased())) }
            for v in views {
                if v is NSStackView, (v as? NSStackView)?.orientation == .horizontal, (v as? NSStackView)?.arrangedSubviews.first is Tile {
                    root.addArrangedSubview(v)        // tile rows keep their natural width
                } else {
                    full(v)
                }
            }
            shown += 1
        }
        if shown == 0 {
            full(Kit.wrapping("Nothing to show. Choose widgets in Customize.", size: 12, width: inner))
        }

        let footer = Kit.hstack([
            linkButton("Customize…") { [weak self] in self?.close(); Dashboard.show(.menuBar) },
            Kit.spacer(),
            Kit.label(Demo.isRunning ? "18 MB" : String(format: "%.0f MB", Memory.footprintMB()), size: 11, color: .secondaryLabelColor),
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

    // MARK: Widgets

    private func widgetViews(_ w: MenuWidget, inner: CGFloat) -> [NSView] {
        switch w {
        case .screenshot, .fileTools:
            let pins = Prefs.menuBarPins
            let actions = w.module.actions.filter { pins.contains($0.rawValue) && $0.module != .clipboard }
            var out: [NSView] = []
            // 4 tiles sit 2 × 2 (wider); otherwise rows of 3.
            let perRow = actions.count == 4 || actions.count == 2 ? 2 : 3
            let size = perRow == 2 ? NSSize(width: (Self.tile.width * 3 + 10 * 2 - 10) / 2, height: Self.tile.height) : Self.tile
            let tiles: [NSView] = actions.map { a in
                let t = Tile(symbol: a.symbol, title: a.shortTitle, detail: ShortcutStore.shortcut(for: a)?.display ?? "",
                             tint: w.module.tint, size: size) { [weak self] in self?.run(a) }
                t.detailColor = NSColor.labelColor.withAlphaComponent(0.72)
                return t
            }
            for row in stride(from: 0, to: tiles.count, by: perRow) { out.append(Kit.hstack(Array(tiles[row..<min(row + perRow, tiles.count)]), spacing: 10)) }
            if w == .screenshot, LastCapture.exists {
                out.append(linkRow("arrow.uturn.backward", "Reopen last screenshot") { [weak self] in self?.close(); ScreenshotTool.shared.reopenLast() })
            }
            return out

        case .clipboard:
            var out: [NSView] = []
            let sc = ShortcutStore.shortcut(for: .clipboardHistory)?.display ?? ""
            out.append(SearchPill(text: "Search clipboard…", shortcut: sc) { [weak self] in
                self?.close(); DispatchQueue.main.async { ClipboardPanel.shared.show() }
            })
            let store = ClipStore.shared
            let pins = store.pinned().prefix(3)
            let recent = store.recent(limit: only == nil ? 4 : 8)
            for c in Array(pins) + recent {
                out.append(MiniClipRow(clip: c) { [weak self] in
                    self?.close()
                    ClipHistory.shared.copy(c)
                    Toast.show("Copied", symbol: "doc.on.clipboard", detail: c.safeTitle, duration: 1.4)
                })
            }
            if pins.isEmpty && recent.isEmpty { out.append(Kit.label("Copy something and it shows up here.", size: 12, color: .secondaryLabelColor)) }
            return out

        case .linkCleaner:
            let on = Modules.isEnabled(.linkCleaner)
            let sw = Kit.toggle(on) { Modules.setEnabled(.linkCleaner, $0) }
            sw.controlSize = .small
            let text = on ? "On · \(Prefs.linkCleanerCount) links cleaned" : "Off · copy links without trackers"
            return [Kit.hstack([Kit.symbol("link", size: 15, color: ModuleID.linkCleaner.tint), Kit.label(text, size: 12.5, weight: .medium), Kit.spacer(), sw], spacing: 10)]

        case .aiUsage:
            let usage = AIUsage.shared
            var out: [NSView] = []
            for a in usage.visibleAccounts.prefix(only == nil ? 2 : 5) {
                out.append(Kit.label(a.name, size: 12, weight: .semibold))
                if let l = usage.live(a), l.fiveHour != nil || l.sevenDay != nil {
                    if let w = l.fiveHour { out.append(UsageBar(title: "5-hour", window: w)) }
                    if let w = l.sevenDay { out.append(UsageBar(title: "Weekly", window: w)) }
                } else {
                    let today = usage.history[a.id]?.last { $0.date == AIUsagePage.dayString(Date()) }
                    let detail = a.kind == .claudeCode && !(a.configDir.map { StatusBridge.isInstalled(configDir: $0) } ?? false)
                        ? "Turn on live limits in the Dashboard" : "Today: \(AIUsage.fmt(today?.total.total ?? 0)) tokens"
                    out.append(Kit.label(detail, size: 11.5, color: .secondaryLabelColor))
                }
            }
            if usage.visibleAccounts.isEmpty {
                out.append(Kit.button("Add an account…", symbol: "plus") { [weak self] in self?.close(); Dashboard.show(.aiUsage) })
            }
            return out

        case .videos:
            let jobs = VideoDownloads.shared.jobs
            var out: [NSView] = []
            for j in jobs.filter({ $0.state.isActive }).prefix(3) {
                let t = Kit.label(j.title, size: 12, weight: .medium)
                t.lineBreakMode = .byTruncatingTail
                t.widthAnchor.constraint(lessThanOrEqualToConstant: inner - 60).isActive = true
                out.append(Kit.hstack([Kit.symbol("arrow.down.circle", size: 13, color: ModuleID.videos.tint), t, Kit.spacer(),
                                       Kit.label(j.progress.map { "\(Int($0 * 100))%" } ?? "…", size: 11.5, color: .secondaryLabelColor)], spacing: 8))
            }
            let done = jobs.filter { $0.fileURL != nil }.count
            let text = out.isEmpty ? (done > 0 ? "\(done) downloaded recently" : "Copy a video link to download it") : ""
            let open = Kit.button("Downloads", symbol: "arrow.down.circle") { [weak self] in self?.close(); DownloadsWindow.shared.show() }
            open.controlSize = .small
            out.append(Kit.hstack([Kit.label(text, size: 12, color: .secondaryLabelColor), Kit.spacer(), open], spacing: 8))
            return out

        case .battery:
            guard let b = Battery.read() else { return [] }
            return [BatteryStrip(status: b) { [weak self] in self?.close(); Dashboard.show(.battery) }]
        }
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
