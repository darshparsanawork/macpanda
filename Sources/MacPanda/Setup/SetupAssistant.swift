import AppKit

/// First-run setup assistant (also reachable any time from the Dashboard or `macpanda://setup`).
///
/// Steps: Welcome & tools → Permissions (live status) → Shortcuts → Battery (MacBooks) → Done.
/// Permission rows re-check themselves every second, so a switch flipped in System Settings
/// turns green here without clicking anything. If Screen Recording needs a restart to take
/// effect, MacPanda relaunches itself straight back into this step.
@MainActor
final class Setup: NSWindowController, NSWindowDelegate {
    enum Step: Int, CaseIterable {
        case welcome, permissions, shortcuts, battery, done
        var title: String {
            switch self {
            case .welcome: "Choose your tools"
            case .permissions: "Permissions"
            case .shortcuts: "Shortcuts"
            case .battery: "Battery"
            case .done: "All set"
            }
        }
        var symbol: String {
            switch self {
            case .welcome: "square.grid.2x2"
            case .permissions: "lock.shield"
            case .shortcuts: "keyboard"
            case .battery: "battery.75percent"
            case .done: "checkmark.seal"
            }
        }
    }

    private static var shared: Setup?
    private static let stepKey = "setupStep"
    private static let doneKey = "setupDone"

    static var isFinished: Bool { UserDefaults.standard.bool(forKey: doneKey) }

    static func show(at step: Step? = nil) {
        if shared == nil { shared = Setup() }
        let s = step ?? Step(rawValue: UserDefaults.standard.integer(forKey: stepKey)) ?? .welcome
        shared?.go(s)
        if SelfTest.isRunning {
            shared?.window?.setFrameOrigin(NSPoint(x: -30000, y: -30000))
            shared?.window?.orderBack(nil)
            return
        }
        shared?.window?.presentOnActiveScreen()
    }

    static var windowForTesting: NSWindow? { shared?.window }

    /// Relaunch (Screen Recording only applies to a fresh process) and come back to Permissions.
    static func relaunchIntoSetup() {
        UserDefaults.standard.set(Step.permissions.rawValue, forKey: stepKey)
        UserDefaults.standard.set(true, forKey: "setupResume")
        AppDelegate.relaunch()
    }

    /// Called at launch: reopen the assistant if a relaunch interrupted it.
    static func resumeIfNeeded() -> Bool {
        guard UserDefaults.standard.bool(forKey: "setupResume") else { return false }
        UserDefaults.standard.removeObject(forKey: "setupResume")
        show(at: .permissions)
        return true
    }

    private var step: Step = .welcome
    private let rail = NSStackView()
    private let body = NSStackView()
    private let footer = NSStackView()
    private var backButton: NSButton!
    private var nextButton: NSButton!
    private var poll: Timer?
    private var lastSignature = ""

    private var steps: [Step] { Step.allCases.filter { $0 != .battery || ModuleID.battery.isAvailable } }

    private init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 580),
                         styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        super.init(window: w)
        w.delegate = self
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        poll?.invalidate(); poll = nil
        Setup.shared = nil
        DispatchQueue.main.async { Memory.relieve() }
    }

    // MARK: Layout

    private func build() {
        guard let w = window else { return }
        let root = NSView()

        // Left rail: brand + step list.
        let side = NSVisualEffectView()
        side.material = .sidebar
        side.blendingMode = .behindWindow
        side.translatesAutoresizingMaskIntoConstraints = false
        rail.orientation = .vertical
        rail.alignment = .leading
        rail.spacing = 6
        rail.translatesAutoresizingMaskIntoConstraints = false
        side.addSubview(rail)

        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 16
        body.translatesAutoresizingMaskIntoConstraints = false

        backButton = Kit.button("Back") { [weak self] in self?.move(-1) }
        nextButton = Kit.button("Continue", prominent: true) { [weak self] in self?.move(1) }
        nextButton.keyEquivalent = "\r"
        footer.orientation = .horizontal
        footer.spacing = 10
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.addArrangedSubview(Kit.spacer())
        footer.addArrangedSubview(backButton)
        footer.addArrangedSubview(nextButton)

        root.addSubview(side)
        root.addSubview(body)
        root.addSubview(footer)
        NSLayoutConstraint.activate([
            side.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            side.topAnchor.constraint(equalTo: root.topAnchor),
            side.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            side.widthAnchor.constraint(equalToConstant: 220),
            rail.topAnchor.constraint(equalTo: side.topAnchor, constant: 52),
            rail.leadingAnchor.constraint(equalTo: side.leadingAnchor, constant: 18),
            rail.trailingAnchor.constraint(equalTo: side.trailingAnchor, constant: -14),
            body.topAnchor.constraint(equalTo: root.topAnchor, constant: 44),
            body.leadingAnchor.constraint(equalTo: side.trailingAnchor, constant: 36),
            body.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -36),
            footer.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -22),
            root.widthAnchor.constraint(equalToConstant: 820),
            root.heightAnchor.constraint(equalToConstant: 580),
        ])
        w.contentView = root
    }

    private func go(_ s: Step) {
        step = steps.contains(s) ? s : .welcome
        UserDefaults.standard.set(step.rawValue, forKey: Setup.stepKey)
        render()
        poll?.invalidate()
        if step == .permissions || step == .shortcuts {
            lastSignature = Permissions.signature()
            let t = Timer(timeInterval: 1, repeats: true) { _ in
                MainActor.assumeIsolated {
                    guard let me = Setup.shared else { return }
                    let sig = Permissions.signature()
                    if sig != me.lastSignature { me.lastSignature = sig; me.render() }
                }
            }
            t.tolerance = 0.3
            RunLoop.main.add(t, forMode: .common)
            poll = t
        }
    }

    private func move(_ delta: Int) {
        let list = steps
        guard let i = list.firstIndex(of: step) else { return }
        if delta > 0 && step == .done { finish(); return }
        let j = min(max(0, i + delta), list.count - 1)
        go(list[j])
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: Setup.doneKey)
        window?.close()
        Dashboard.show(.home)
    }

    private func render() {
        renderRail()
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let views: [NSView]
        switch step {
        case .welcome: views = welcomeView()
        case .permissions: views = permissionsView()
        case .shortcuts: views = shortcutsView()
        case .battery: views = batteryView()
        case .done: views = doneView()
        }
        for v in views {
            body.addArrangedSubview(v)
            if v is Card || v is NSStackView { v.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true }
        }
        backButton.isHidden = step == .welcome
        nextButton.title = step == .done ? "Start using MacPanda" : "Continue"
    }

    private func renderRail() {
        rail.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 34).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 34).isActive = true
        let brand = Kit.hstack([icon, Kit.vstack([Kit.label("MacPanda", size: 15, weight: .bold),
                                                  Kit.label("Setup", size: 11.5, color: .secondaryLabelColor)], spacing: 0)], spacing: 10)
        rail.addArrangedSubview(brand)
        rail.setCustomSpacing(26, after: brand)
        let list = steps
        let current = list.firstIndex(of: step) ?? 0
        for (i, s) in list.enumerated() {
            let done = i < current
            let sym = done ? "checkmark.circle.fill" : i == current ? "\(i + 1).circle.fill" : "\(i + 1).circle"
            let color: NSColor = done ? .systemGreen : i == current ? .controlAccentColor : .tertiaryLabelColor
            let row = Kit.hstack([Kit.symbol(sym, size: 17, color: color),
                                  Kit.label(s.title, size: 13, weight: i == current ? .semibold : .regular,
                                            color: i <= current ? .labelColor : .secondaryLabelColor)], spacing: 10)
            rail.addArrangedSubview(row)
        }
    }

    // MARK: Steps

    private func heading(_ title: String, _ subtitle: String) -> NSView {
        Kit.vstack([Kit.label(title, size: 24, weight: .bold), Kit.wrapping(subtitle, size: 13, width: 500)], spacing: 6)
    }

    private func welcomeView() -> [NSView] {
        var v: [NSView] = [heading("Welcome to MacPanda 🐼", "A small toolbox that lives in your menu bar. Pick the tools you want; you can change this any time in the Dashboard.")]
        let card = Card()
        for m in ModuleID.allCases where m.isAvailable {
            card.add(SettingRow(m.name, detail: m.tagline, symbol: m.symbol,
                                control: Kit.toggle(Modules.isEnabled(m)) { Modules.setEnabled(m, $0) }))
        }
        v.append(card)
        v.append(Kit.wrapping("Everything runs on your Mac. MacPanda has no account, no analytics and never uploads anything.",
                              size: 11.5, color: .tertiaryLabelColor, width: 500))
        return v
    }

    private func permissionsView() -> [NSView] {
        var v: [NSView] = [heading("Permissions", "Only what your chosen tools need. Each row turns green by itself as soon as macOS confirms it.")]
        let card = Card()
        for item in Permissions.items() {
            let (badge, color): (String, NSColor) = switch item.status {
            case .granted: ("checkmark.circle.fill", .systemGreen)
            case .notNeeded: ("minus.circle", .tertiaryLabelColor)
            case .needsRelaunch: ("arrow.clockwise.circle.fill", .systemOrange)
            case .missing: (item.required ? "exclamationmark.circle.fill" : "circle", item.required ? .systemOrange : .secondaryLabelColor)
            }
            var right: [NSView] = []
            if item.status == .needsRelaunch {
                right.append(Kit.label("Allowed? Relaunch to finish", size: 11, color: .systemOrange))
            }
            if let title = item.actionTitle, let action = item.action {
                right.append(Kit.button(title, prominent: item.required) { action() })
            } else if item.status == .granted {
                right.append(Kit.label("Done", size: 12, weight: .medium, color: .systemGreen))
            } else if item.status == .notNeeded {
                right.append(Kit.label("Not needed", size: 12, color: .tertiaryLabelColor))
            }
            let row = SettingRow(item.title, detail: item.why, symbol: item.symbol, control: Kit.hstack(right, spacing: 8))
            let line = Kit.hstack([Kit.symbol(badge, size: 16, color: color), row], spacing: 10)
            card.add(line)
            row.widthAnchor.constraint(equalTo: card.stack.widthAnchor, constant: -36 - 26).isActive = true
        }
        v.append(card)
        v.append(Kit.wrapping("Accessibility is optional (only for pasting for you). MacPanda never asks for Full Disk Access, Input Monitoring, camera or microphone.",
                              size: 11.5, color: .tertiaryLabelColor, width: 500))
        return v
    }

    private func shortcutsView() -> [NSView] {
        var v: [NSView] = [heading("Shortcuts", "Click a shortcut to record a new one. These work from any app, on any display.")]
        let card = Card()
        for a in Action.allCases where Modules.isEnabled(a.module) && ShortcutStore.shortcut(for: a) != nil {
            var right: [NSView] = []
            if let p = AppDelegate.shared?.shortcutProblem(a) { right.append(Kit.label("⚠︎ \(p)", size: 11, color: .systemOrange)) }
            right.append(RecorderButton(action: a))
            card.add(SettingRow(a.title, detail: a.subtitle, symbol: a.symbol, control: Kit.hstack(right, spacing: 8)))
        }
        v.append(card)
        if let keys = Permissions.items().first(where: { $0.id == "keys" }), keys.status == .missing, let action = keys.action {
            let banner = Card()
            banner.add(Kit.hstack([Kit.symbol("exclamationmark.triangle.fill", size: 16, color: .systemOrange),
                                   Kit.wrapping("macOS still owns ⌘⇧3/4/5, so those MacPanda shortcuts won't fire yet.", size: 12.5, color: .labelColor, width: 330),
                                   Kit.spacer(), Kit.button("Hand them to MacPanda", prominent: true) { action() }], spacing: 10))
            v.append(banner)
        }
        return v
    }

    private func batteryView() -> [NSView] {
        var v: [NSView] = [heading("Battery", "If your MacBook is mostly plugged in, a charge limit keeps the battery healthy for longer. Optional.")]
        let card = Card()
        let presets = ChargeLimit.presets
        let seg = ClosureSegmented(labels: presets.map { $0 == 100 ? "Off" : "\($0)%" },
                                   selected: presets.firstIndex(of: ChargeLimit.chosen) ?? presets.count - 1) { [weak self] i in
            DashboardPages.setChargeLimit(presets[i])
            self?.render()
        }
        card.add(seg)
        seg.widthAnchor.constraint(equalTo: card.stack.widthAnchor, constant: -36).isActive = true
        card.add(Kit.wrapping("80% and above uses the limit built into macOS: no password, nothing installed. Below 80% MacPanda installs a small helper (asks for your password once).",
                              size: 12, width: 480))
        v.append(card)
        return v
    }

    private func doneView() -> [NSView] {
        var v: [NSView] = [heading("You're all set", "Here's how to reach everything.")]
        let card = Card()
        let tips: [(String, String, String)] = [
            ("pawprint", "Click 🐼 in the menu bar", "Your pinned tools, battery and Link Cleaner. Right-click it for the full menu."),
            ("camera.viewfinder", "Capture anything", (ShortcutStore.shortcut(for: .area).map { "\($0.display) area · " } ?? "") + "works on every connected display"),
            ("contextualmenu.and.cursorarrow", "Right-click files in Finder → MacPanda", "Convert to MP3 or PNG, compress, split, merge: whatever fits the files"),
            ("gearshape", "Change anything later", "The Dashboard: click ⚙ in the panel, or open MacPanda from Spotlight"),
        ]
        for (s, t, d) in tips { card.add(SettingRow(t, detail: d, symbol: s, control: NSView())) }
        v.append(card)
        let missing = Permissions.items().filter { $0.required && $0.status != .granted && $0.status != .notNeeded }
        if !missing.isEmpty {
            v.append(Kit.wrapping("Still to do: " + missing.map(\.title).joined(separator: ", ") + ". The Dashboard will remind you.",
                                  size: 12, color: .systemOrange, width: 500))
        }
        return v
    }
}
