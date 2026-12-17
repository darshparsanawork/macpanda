import AppKit

/// Dashboard → AI Usage: every account at a glance, then usage history by day and model.
@MainActor
enum AIUsagePage {
    static var selectedAccount: String?
    static var rangeDays = 14

    static func build() -> NSView {
        let usage = AIUsage.shared
        usage.discover()
        usage.refreshHistory()
        var views: [NSView] = [DashboardPages.moduleHeader(.aiUsage)]
        guard Modules.isEnabled(.aiUsage) else {
            views.append(Kit.wrapping("AI Usage is off. Switch it on to see your Claude plan limits (5-hour and weekly), daily tokens by model, and API organization usage, for as many accounts as you like.", size: 13, width: 640))
            return DashboardPages.page(views)
        }

        // Accounts
        let accounts = usage.visibleAccounts
        if accounts.isEmpty {
            let c = Card()
            c.add(Kit.hstack([IconBadge(symbol: "sparkles", tint: ModuleID.aiUsage.tint, size: 40),
                              Kit.vstack([Kit.label("Connect your Claude account", size: 15, weight: .semibold),
                                          Kit.wrapping("Sign in once in your browser; MacPanda then shows your 5-hour and weekly limits and daily usage.", size: 12, width: 440)], spacing: 3),
                              Kit.spacer(),
                              Kit.button("Sign in with Claude", symbol: "person.crop.circle.badge.checkmark", prominent: true) { ClaudeConnect.shared.start() }], spacing: 14))
            views.append(c)
        }
        for a in accounts { views.append(accountCard(a)) }
        views.append(Kit.hstack([Kit.button(accounts.isEmpty ? "Add API organization…" : "Connect another Claude account", symbol: "plus", prominent: !accounts.isEmpty) {
                                    if accounts.isEmpty { addAPIOrg() } else { ClaudeConnect.shared.start() }
                                 },
                                 Kit.button("", symbol: "ellipsis") { addMenu() },
                                 Kit.button("Refresh", symbol: "arrow.clockwise") { usage.discover(); usage.refreshHistory(force: true) },
                                 Kit.spacer(),
                                 Kit.label(usage.lastHistoryRefresh.map { "History updated \(ClipRowView.ago($0))" } ?? "Loading history…", size: 11, color: .tertiaryLabelColor)]))

        // History
        if !accounts.isEmpty { views.append(historyCard(accounts)) }

        // Restore hidden
        let hidden = usage.accounts.filter(\.hidden)
        if !hidden.isEmpty {
            let c = Card(title: "Removed Claude Code sign-ins")
            for h in hidden { c.add(SettingRow(h.name, detail: h.configDir, control: Kit.button("Show again") { usage.unhide(h.id) })) }
            views.append(c)
        }
        views.append(Kit.wrapping("Plan limits are shared by claude.ai, the Claude apps and Claude Code; MacPanda sees the latest numbers each time Claude Code updates its status line. Token history comes from Claude Code's local session files (kept 30 days by default). Nothing leaves your Mac except API-organization requests to Anthropic's Usage API.",
                                  size: 11, color: .tertiaryLabelColor, width: 640))
        return DashboardPages.page(views)
    }

    // MARK: Account card

    private static func accountCard(_ a: AIUsage.Account) -> Card {
        let usage = AIUsage.shared
        let card = Card()
        let info = a.configDir.map { AIUsage.accountInfo(configDir: $0) }
        let sub: String
        switch a.kind {
        case .claudeCode:
            let folder = a.configDir.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? ""
            sub = "Claude · \(info?.org.map { $0 + " · " } ?? "")\(folder)"
        case .apiOrg: sub = "Anthropic API organization · Usage API"
        }
        let menu = Kit.button("", symbol: "ellipsis.circle") { accountMenu(a) }
        card.add(Kit.hstack([IconBadge(symbol: a.kind == .apiOrg ? "server.rack" : "sparkles", tint: ModuleID.aiUsage.tint, size: 34),
                             Kit.vstack([Kit.label(a.name, size: 14, weight: .semibold), Kit.label(sub, size: 11, color: .secondaryLabelColor)], spacing: 2),
                             Kit.spacer(), menu], spacing: 12))

        if a.kind == .claudeCode, let dir = a.configDir, info?.email == nil && info?.org == nil {
            card.add(SettingRow("Not signed in", detail: "Sign in to this Claude account to see its limits.", symbol: "person.crop.circle.badge.questionmark",
                                control: Kit.button("Sign in", prominent: true) { ClaudeConnect.shared.start(configDir: dir) }))
        } else if a.kind == .claudeCode, let dir = a.configDir {
            if StatusBridge.isInstalled(configDir: dir) || usage.demo {
                let l = usage.live(a)
                if let l, l.fiveHour != nil || l.sevenDay != nil {
                    if let w = l.fiveHour { card.add(UsageBar(title: "5-hour limit", window: w)) }
                    if let w = l.sevenDay { card.add(UsageBar(title: "Weekly limit", window: w)) }
                    card.add(Kit.label("Updated \(l.updated.map { ClipRowView.ago($0) } ?? "–") (last time Claude Code ran)\(l.model.map { " · \($0)" } ?? "")",
                                       size: 10.5, color: .tertiaryLabelColor))
                } else {
                    card.add(Kit.wrapping("Live limits are on. They appear after your next Claude Code message (Pro, Max and Ultra plans).", size: 12, width: 600))
                }
            } else {
                card.add(SettingRow("Live plan limits", detail: "5-hour and weekly usage with reset times. Adds a tiny MacPanda bridge to Claude Code's status line; your current status line keeps working.",
                                    symbol: "gauge.with.dots.needle.33percent",
                                    control: Kit.button("Turn on", prominent: true) {
                                        if let e = StatusBridge.install(configDir: dir) { Toast.show("Couldn't turn on live limits", symbol: "xmark.octagon", detail: e) }
                                        else { Toast.show("Live limits on", symbol: "checkmark.circle.fill", detail: "They appear after your next Claude Code message") }
                                        NotificationCenter.default.post(name: AIUsage.didChange, object: nil)
                                    }))
            }
        }

        // Today + last 7 days + sparkline
        let days = usage.history[a.id] ?? []
        let today = days.last { $0.date == Self.dayString(Date()) }
        let week = days.suffix(7).reduce(AIUsage.Tokens()) { $0 + $1.total }
        var stats: [NSView] = [stat("Today", AIUsage.fmt(today?.total.total ?? 0) + " tokens"), stat("Last 7 days", AIUsage.fmt(week.total) + " tokens")]
        let cost = days.suffix(7).compactMap(\.cost).reduce(0, +)
        if cost > 0 { stats.append(stat("Est. cost, 7 days", String(format: "$%.2f", cost))) }
        if let err = usage.historyError[a.id] { stats = [Kit.label("⚠︎ \(err)", size: 11.5, color: .systemOrange)] }
        let spark = UsageChart(days: Self.fill(days, last: 14), compact: true)
        spark.translatesAutoresizingMaskIntoConstraints = false
        spark.widthAnchor.constraint(equalToConstant: 200).isActive = true
        spark.heightAnchor.constraint(equalToConstant: 40).isActive = true
        card.add(Kit.hstack(stats + [Kit.spacer(), spark], spacing: 26))
        return card
    }

    private static func stat(_ title: String, _ value: String) -> NSView {
        Kit.vstack([Kit.label(title, size: 10.5, color: .secondaryLabelColor), Kit.label(value, size: 14, weight: .semibold)], spacing: 1)
    }

    private static func accountMenu(_ a: AIUsage.Account) {
        let m = NSMenu()
        m.addItem(ClosureMenuItem("Rename…") {
            let alert = NSAlert()
            alert.messageText = "Rename account"
            let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24)); f.stringValue = a.name
            alert.accessoryView = f
            alert.addButton(withTitle: "Save"); alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn { AIUsage.shared.rename(a.id, f.stringValue) }
        })
        if a.kind == .claudeCode, let d = a.configDir {
            if StatusBridge.isInstalled(configDir: d) {
                m.addItem(ClosureMenuItem("Turn off live limits") { _ = StatusBridge.uninstall(configDir: d); NotificationCenter.default.post(name: AIUsage.didChange, object: nil) })
            }
            m.addItem(ClosureMenuItem("Sign in again…") { ClaudeConnect.shared.start(configDir: d) })
            m.addItem(ClosureMenuItem("Show folder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: d)]) })
            if ClaudeCLI.find() != nil {
                m.addItem(ClosureMenuItem("Sign out of Claude Code") {
                    let alert = NSAlert()
                    alert.messageText = "Sign \(a.name) out?"
                    alert.informativeText = "Claude Code in this folder (\((d as NSString).abbreviatingWithTildeInPath)) will be signed out too. Its usage history stays."
                    alert.addButton(withTitle: "Sign Out"); alert.addButton(withTitle: "Cancel")
                    if alert.runModal() == .alertFirstButtonReturn { ClaudeConnect.signOut(configDir: d) }
                })
            }
        }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(a.kind == .apiOrg ? "Remove (deletes the key from Keychain)" : "Remove from MacPanda") { AIUsage.shared.remove(a.id) })
        m.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    // MARK: History card

    private static func historyCard(_ accounts: [AIUsage.Account]) -> Card {
        let usage = AIUsage.shared
        if selectedAccount == nil || !accounts.contains(where: { $0.id == selectedAccount }) { selectedAccount = accounts.first?.id }
        let card = Card(title: "Usage history")
        let names = accounts.map(\.name)
        let pick = Kit.popup(names, selected: accounts.firstIndex { $0.id == selectedAccount } ?? 0) { i in
            selectedAccount = accounts[i].id
            NotificationCenter.default.post(name: AIUsage.didChange, object: nil)
        }
        let ranges = [7, 14, 30]
        let range = ClosureSegmented(labels: ranges.map { "\($0) days" }, selected: ranges.firstIndex(of: rangeDays) ?? 1) { i in
            rangeDays = ranges[i]
            NotificationCenter.default.post(name: AIUsage.didChange, object: nil)
        }
        range.segmentDistribution = .fit
        card.add(Kit.hstack([pick, Kit.spacer(), range]))

        let days = fill(usage.history[selectedAccount ?? ""] ?? [], last: rangeDays)
        let chart = UsageChart(days: days, compact: false)
        chart.translatesAutoresizingMaskIntoConstraints = false
        chart.heightAnchor.constraint(equalToConstant: 190).isActive = true
        card.add(chart)
        chart.widthAnchor.constraint(equalTo: card.stack.widthAnchor, constant: -36).isActive = true

        // By model
        var byModel: [String: AIUsage.Tokens] = [:]
        for d in days { for (m, t) in d.byModel { byModel[m] = (byModel[m] ?? AIUsage.Tokens()) + t } }
        let total = byModel.values.reduce(AIUsage.Tokens(), +)
        if byModel.isEmpty {
            card.add(Kit.label("No usage in this period.", size: 12, color: .secondaryLabelColor))
        } else {
            for (m, t) in byModel.sorted(by: { $0.value.total > $1.value.total }) {
                let share = total.total > 0 ? Int((Double(t.total) / Double(total.total) * 100).rounded()) : 0
                let dot = NSView(); dot.wantsLayer = true; dot.layer?.cornerRadius = 5; dot.layer?.backgroundColor = UsageChart.color(m).cgColor
                dot.translatesAutoresizingMaskIntoConstraints = false
                dot.widthAnchor.constraint(equalToConstant: 10).isActive = true; dot.heightAnchor.constraint(equalToConstant: 10).isActive = true
                card.add(Kit.hstack([dot, SettingRow(m, detail: "in \(AIUsage.fmt(t.input)) · out \(AIUsage.fmt(t.output)) · cache write \(AIUsage.fmt(t.cacheWrite)) · cache read \(AIUsage.fmt(t.cacheRead))",
                                                     control: Kit.label("\(AIUsage.fmt(t.total)) · \(share)%", size: 12.5, weight: .semibold))], spacing: 10))
            }
            let cost = days.compactMap(\.cost).reduce(0, +)
            if cost > 0 {
                card.add(Kit.label(String(format: "Claude Code's own cost estimate for this period: $%.2f (at API list prices; your plan isn't billed per token)", cost),
                                   size: 11, color: .tertiaryLabelColor))
            }
        }
        return card
    }

    static func dayString(_ d: Date) -> String { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: d) }

    /// Pads to exactly `last` days ending today, so empty days show as gaps.
    static func fill(_ days: [AIUsage.Day], last: Int) -> [AIUsage.Day] {
        let map = Dictionary(days.map { ($0.date, $0) }, uniquingKeysWith: { a, _ in a })
        let cal = Calendar.current
        return (0..<last).reversed().map { i in
            let s = dayString(cal.date(byAdding: .day, value: -i, to: Date())!)
            return map[s] ?? AIUsage.Day(date: s)
        }
    }

    // MARK: Add account

    /// The ••• next to "Connect": other ways to add usage.
    private static func addMenu() {
        let m = NSMenu()
        m.addItem(ClosureMenuItem("Connect a Claude account…") { ClaudeConnect.shared.start() })
        m.addItem(ClosureMenuItem("Add an Anthropic API organization…") { addAPIOrg() })
        m.addItem(.separator())
        m.addItem(ClosureMenuItem("Find Claude Code sign-ins on this Mac") { AIUsage.shared.discover(); AIUsage.shared.refreshHistory(force: true) })
        m.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    static func addAccount() { ClaudeConnect.shared.start() }

    static func addAccountManually() {
        let a = NSAlert()
        a.messageText = "Add an AI account"
        a.informativeText = """
        Claude (Pro / Max): sign in with Claude Code on this Mac; MacPanda finds it automatically. For a second Claude account, run in Terminal:

            CLAUDE_CONFIG_DIR=~/.claude-work claude

        then /login with that account. It appears here on its own.

        Anthropic API organization: paste an Admin API key (sk-ant-admin…) from Console → Settings → Admin keys. It's stored in your Keychain.
        """
        a.addButton(withTitle: "Add API organization…")
        a.addButton(withTitle: "Copy Terminal command")
        a.addButton(withTitle: "Done")
        switch a.runModal() {
        case .alertFirstButtonReturn: addAPIOrg()
        case .alertSecondButtonReturn:
            PasteboardMonitor.shared.write(string: "CLAUDE_CONFIG_DIR=~/.claude-work claude")
            Toast.show("Command copied", symbol: "terminal", detail: "Paste it in Terminal, then type /login")
        default: AIUsage.shared.discover()
        }
    }

    private static func addAPIOrg() {
        let a = NSAlert()
        a.messageText = "Anthropic API organization"
        a.informativeText = "Needs an Admin API key (sk-ant-admin…), created by an organization admin in the Claude Console. MacPanda only reads usage reports."
        let name = NSTextField(frame: NSRect(x: 0, y: 30, width: 300, height: 24)); name.placeholderString = "Name (e.g. Work API)"
        let key = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24)); key.placeholderString = "sk-ant-admin01-…"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 56)); box.addSubview(name); box.addSubview(key)
        a.accessoryView = box
        a.window.initialFirstResponder = name
        a.addButton(withTitle: "Add"); a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let k = key.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        Toast.show("Checking the key…", symbol: "hourglass", duration: 10)
        Task {
            if let err = await AIUsage.shared.addAPIOrg(name: name.stringValue, adminKey: k) {
                Toast.show("Not added", symbol: "xmark.octagon", detail: err, duration: 5)
            } else {
                Toast.show("Organization added", symbol: "checkmark.circle.fill")
            }
        }
    }
}

// MARK: - Views

/// A labelled usage bar: "5-hour limit  ███████░░░  64% · resets in 1 h 20 min".
final class UsageBar: NSView {
    private let title: String
    private let usageWindow: AIUsage.Window
    init(title: String, window: AIUsage.Window) {
        self.title = title; self.usageWindow = window
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 34).isActive = true
        widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    /// 0…1 while the bar fills in after appearing.
    var fill: Double = 1 { didSet { needsDisplay = true } }
    private var animated = false
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !animated else { return }
        animated = true
        Motion.progress(duration: 0.8) { [weak self] in self?.fill = $0 }
    }

    @MainActor static func color(for pct: Double) -> NSColor {
        pct >= 90 ? .systemRed : pct >= 70 ? .systemOrange : ModuleID.aiUsage.tint
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = max(0, min(100, usageWindow.percent))
        NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor])
            .draw(at: NSPoint(x: 0, y: 0))
        let right = NSAttributedString(string: "\(Int(p.rounded()))%  ·  \(AIUsage.until(usageWindow.resetsAt))",
                                       attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor])
        right.draw(at: NSPoint(x: bounds.width - right.size().width, y: 0))
        let bar = NSRect(x: 0, y: 21, width: bounds.width, height: 8)
        NSColor.tertiaryLabelColor.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: bar, xRadius: 4, yRadius: 4).fill()
        var f = bar; f.size.width = max(p > 0 ? 8 : 0, bar.width * p / 100 * fill)
        Self.color(for: p).setFill()
        NSBezierPath(roundedRect: f, xRadius: 4, yRadius: 4).fill()
    }
}

/// Stacked bar chart of tokens per day, coloured by model. `compact` draws a sparkline-style mini chart.
final class UsageChart: NSView {
    private let days: [AIUsage.Day]
    private let compact: Bool
    private var hover: Int? { didSet { needsDisplay = true } }

    init(days: [AIUsage.Day], compact: Bool) {
        self.days = days; self.compact = compact
        super.init(frame: .zero)
        if !compact { addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private static let palette: [NSColor] = [ModuleID.aiUsage.tint, .systemIndigo, .systemTeal, .systemPink, .systemYellow, .systemGreen, .systemPurple]
    static func color(_ model: String) -> NSColor {
        let m = model.lowercased()
        if m.contains("opus") { return ModuleID.aiUsage.tint }
        if m.contains("sonnet") { return .systemIndigo }
        if m.contains("haiku") { return .systemTeal }
        if m.contains("fable") || m.contains("mythos") { return .systemPink }
        return palette[abs(model.hashValue) % palette.count]
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !days.isEmpty else { return }
        let top: CGFloat = compact ? 2 : 8
        let bottom: CGFloat = compact ? 2 : 22
        let h = bounds.height - top - bottom
        let maxT = max(1, days.map { $0.total.total }.max() ?? 1)
        let slot = bounds.width / CGFloat(days.count)
        let barW = max(2, slot * (compact ? 0.62 : 0.66))
        for (i, d) in days.enumerated() {
            let x = CGFloat(i) * slot + (slot - barW) / 2
            var y = top + h
            if d.total.total == 0 {
                NSColor.tertiaryLabelColor.withAlphaComponent(0.25).setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: top + h - 2, width: barW, height: 2), xRadius: 1, yRadius: 1).fill()
            }
            for (m, t) in d.byModel.sorted(by: { $0.key < $1.key }) {
                let bh = h * CGFloat(t.total) / CGFloat(maxT)
                y -= bh
                (hover == nil || hover == i ? Self.color(m) : Self.color(m).withAlphaComponent(0.45)).setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: y, width: barW, height: max(1, bh)), xRadius: compact ? 1.5 : 3, yRadius: compact ? 1.5 : 3).fill()
            }
            if !compact && (days.count <= 14 || i % 3 == 0 || i == days.count - 1) {
                let label = String(d.date.suffix(5)).replacingOccurrences(of: "-", with: "/")
                let s = NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 9.5), .foregroundColor: NSColor.tertiaryLabelColor])
                s.draw(at: NSPoint(x: x + barW / 2 - s.size().width / 2, y: bounds.height - 15))
            }
        }
        if !compact, let i = hover, i < days.count {
            let d = days[i]
            var lines = ["\(d.date) · \(AIUsage.fmt(d.total.total)) tokens"]
            for (m, t) in d.byModel.sorted(by: { $0.value.total > $1.value.total }) { lines.append("\(m): \(AIUsage.fmt(t.total))") }
            if let c = d.cost { lines.append(String(format: "est. $%.2f · %d session%@", c, d.sessions, d.sessions == 1 ? "" : "s")) }
            let s = NSAttributedString(string: lines.joined(separator: "\n"), attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor])
            let sz = s.boundingRect(with: NSSize(width: 260, height: 200), options: [.usesLineFragmentOrigin]).size
            var r = NSRect(x: min(bounds.width - sz.width - 16, CGFloat(i) * slot + slot), y: top, width: sz.width + 16, height: sz.height + 10)
            if r.minX < 0 { r.origin.x = 0 }
            NSColor.windowBackgroundColor.withAlphaComponent(0.95).setFill()
            NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).fill()
            NSColor.separatorColor.setStroke()
            NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).stroke()
            s.draw(with: r.insetBy(dx: 8, dy: 5), options: [.usesLineFragmentOrigin])
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let i = Int(p.x / (bounds.width / CGFloat(max(1, days.count))))
        hover = (0..<days.count).contains(i) ? i : nil
    }
    override func mouseExited(with event: NSEvent) { hover = nil }
}

/// NSMenuItem with a closure.
final class ClosureMenuItem: NSMenuItem {
    private var handler: (@MainActor () -> Void)?
    convenience init(_ title: String, _ handler: @escaping @MainActor () -> Void) {
        self.init(title: title, action: #selector(fire), keyEquivalent: "")
        self.handler = handler
        target = self
    }
    @objc private func fire() { let h = handler; MainActor.assumeIsolated { h?() } }
}
