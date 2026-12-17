import AppKit
import ApplicationServices

/// The clipboard window (⌥⌘V by default): a floating panel over whatever you're doing, on the
/// display you're working on. Type to search in plain words, ↑↓ to move, ⏎ to paste into the app
/// you came from (or copy), ⌘P to pin, ⌘⌫ to delete, ⌘1…9 for the first nine, Tab to switch tabs.
///
/// It's a non-activating panel: the app you were in stays in front, so pasting goes right back to it.
@MainActor
final class ClipboardPanel: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    static let shared = ClipboardPanel()

    enum Tab: Int, CaseIterable {
        case all, pinned, text, links, code, images, files
        var title: String { ["All", "Pinned", "Text", "Links", "Code", "Images", "Files"][rawValue] }
        var kinds: [ClipKind] {
            switch self {
            case .all, .pinned: []
            case .text: [.text, .markdown, .email, .phone, .number, .color, .path]
            case .links: [.link]
            case .code: [.code, .json]
            case .images: [.image]
            case .files: [.file]
            }
        }
    }

    private enum Row {
        case header(String)
        case clip(Clip)
        /// The model's (or the rules') single best item, with the exact value to paste if one was asked for.
        case answer(Clip, String?)
        /// A hint shown when nothing matches.
        case message(String)
    }

    private var panel: ClipPanelWindow?
    private let search = NSTextField()
    private let searchIcon = NSImageView()
    private let table = ClipTableView()
    private let preview = ClipPreview()
    private let chips = NSStackView()
    private let footer = NSTextField(labelWithString: "")
    private var tabButtons: [NSButton] = []
    private var rows: [Row] = []
    private var tab: Tab = .all
    private var previousApp: NSRunningApplication?
    private var aiTask: Task<Void, Never>?
    private var keyMonitor: Any?
    private var modalOpen = false
    private var changeObserver: NSObjectProtocol?
    private var openGeneration = 0
    private let pauseButton = NSButton()
    /// Deleted a moment ago, for ⌘Z (image files are kept until the panel closes).
    private var undoStack: [(clips: [Clip], rich: [Int64: Data])] = []
    private var pendingImagePurge: [String] = []
    private var pauseObserver: NSObjectProtocol?
    /// Words of the current search, for highlighting matches.
    private var highlightWords: [String] = []

    var isVisible: Bool { panel?.isVisible ?? false }

    // MARK: Show / hide

    func toggle() { isVisible ? close() : show() }

    func show(query: String = "") {
        guard Modules.isEnabled(.clipboard) else { Dashboard.show(.clipboard); return }
        if panel == nil { build() }
        guard let panel else { return }
        previousApp = NSWorkspace.shared.frontmostApplication
        if previousApp?.bundleIdentifier == Bundle.main.bundleIdentifier { previousApp = nil }
        tab = .all
        updateTabs()
        updatePauseButton()
        Task.detached(priority: .utility) { ClipAI.shared.prewarm() }
        search.stringValue = query
        reload()
        // Centre horizontally on the display under the pointer, a little above the middle.
        let v = NSScreen.underMouse.visibleFrame
        let size = NSSize(width: min(860, v.width - 40), height: min(540, v.height - 60))
        panel.setFrame(NSRect(x: v.midX - size.width / 2, y: v.maxY - size.height - v.height * 0.14,
                              width: size.width, height: size.height), display: false)
        if SelfTest.isRunning { panel.setFrameOrigin(NSPoint(x: -30000, y: -30000)); panel.orderBack(nil); return }
        openGeneration += 1
        panel.makeKeyAndOrderFront(nil)
        Motion.popIn(panel, rise: 8, duration: 0.16)
        panel.makeFirstResponder(search)
        installKeyMonitor()
        changeObserver = NotificationCenter.default.addObserver(forName: ClipStore.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if ClipboardPanel.shared.isVisible && !ClipboardPanel.shared.modalOpen { ClipboardPanel.shared.reload(keepSelection: true) } }
        }
        Log.event("clipboard panel opened (\(ClipStore.shared.count) items)")
    }

    func close() {
        aiTask?.cancel()
        let gen = openGeneration
        Motion.fadeOut(panel, duration: 0.1) { [weak self] in
            if self?.openGeneration == gen { self?.panel?.orderOut(nil) }
        }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let changeObserver { NotificationCenter.default.removeObserver(changeObserver) }
        changeObserver = nil
        preview.clear()
        // Deleted images can't be undone any more once the panel is gone.
        ClipStore.shared.purgeImages(pendingImagePurge)
        pendingImagePurge = []
        undoStack = []
        DispatchQueue.main.async { Memory.relieve() }
    }

    func windowDidResignKey(_ notification: Notification) {
        if !modalOpen && !SelfTest.isRunning { close() }
    }

    /// Test hook: the panel's content view.
    var viewForTesting: NSView? { panel?.contentView }

    // MARK: Demo hooks (README recordings)
    func demoType(_ q: String) {
        search.stringValue = q
        if let ed = search.currentEditor() { ed.selectedRange = NSRange(location: (q as NSString).length, length: 0) }
        reload()
    }
    func demoMove(_ delta: Int, extend: Bool = false) { move(delta, extend: extend) }
    func demoAction(_ a: ItemAction) { perform(a) }
    func demoTab(_ t: Tab) { setTab(t) }
    func demoSelect(where match: (Clip) -> Bool) {
        if let i = rows.firstIndex(where: { if case let .clip(c) = $0 { return match(c) }; return false }) { select(i) }
    }
    /// Test hooks: visible rows as text, and running the instant + AI search synchronously.
    var rowSummaryForTesting: [String] {
        rows.map {
            switch $0 {
            case let .header(t): "# " + t
            case let .clip(c): c.displayTitle
            case let .answer(c, v): "★ " + (v ?? c.displayTitle)
            case let .message(m): "! " + m
            }
        }
    }

    // MARK: Layout

    private func build() {
        let p = ClipPanelWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 540),
                                styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        p.level = .floating
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.delegate = self
        p.isMovableByWindowBackground = true

        let root = NSVisualEffectView()
        root.material = .popover
        root.state = .active
        root.blendingMode = .behindWindow
        root.wantsLayer = true
        root.layer?.cornerRadius = 16
        root.layer?.masksToBounds = true
        p.contentView = root

        // Search row
        searchIcon.image = NSImage(systemSymbolName: ClipAI.shared.modelAvailable ? "sparkle.magnifyingglass" : "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .medium))
        searchIcon.contentTintColor = ClipAI.shared.modelAvailable ? ModuleID.clipboard.tint : .secondaryLabelColor
        search.isBordered = false
        search.drawsBackground = false
        search.focusRingType = .none
        search.font = .systemFont(ofSize: 19, weight: .regular)
        search.placeholderString = ClipAI.shared.modelAvailable
            ? "Search in plain words: \"python code from yesterday\", \"zoom link\", \"address\"…"
            : "Search your clipboard: \"code yesterday\", \"from slack\", \"invoice\"…"
        search.delegate = self
        search.cell?.lineBreakMode = .byTruncatingTail
        search.cell?.usesSingleLineMode = true

        pauseButton.bezelStyle = .inline
        pauseButton.isBordered = false
        pauseButton.target = self
        pauseButton.action = #selector(pauseMenu(_:))
        pauseButton.toolTip = "Pause recording (e.g. while screen sharing)"
        pauseObserver = NotificationCenter.default.addObserver(forName: ClipHistory.pauseDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ClipboardPanel.shared.updatePauseButton(); ClipboardPanel.shared.updateFooter() }
        }

        // Tabs
        for t in Tab.allCases {
            let b = ClosureButton(title: t.title) { [weak self] in self?.setTab(t) }
            b.isBordered = false
            b.font = .systemFont(ofSize: 12, weight: .medium)
            b.wantsLayer = true
            b.layer?.cornerRadius = 11
            b.translatesAutoresizingMaskIntoConstraints = false
            b.heightAnchor.constraint(equalToConstant: 22).isActive = true
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: CGFloat(t.title.count * 7 + 22)).isActive = true
            tabButtons.append(b)
        }
        let tabRow = NSStackView(views: tabButtons)
        tabRow.spacing = 4
        chips.orientation = .horizontal
        chips.spacing = 6

        // List
        let col = NSTableColumn(identifier: .init("clip"))
        table.addTableColumn(col)
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 48
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.onKey = { [weak self] e in self?.handleKey(e) ?? false }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true

        preview.onAction = { [weak self] action in self?.perform(action) }

        footer.font = .systemFont(ofSize: 11)
        footer.textColor = .tertiaryLabelColor
        footer.lineBreakMode = .byTruncatingTail

        let sep1 = NSBox(); sep1.boxType = .separator
        let sep2 = NSBox(); sep2.boxType = .separator
        let vsep = NSBox(); vsep.boxType = .separator

        table.allowsMultipleSelection = true
        for v in [searchIcon, search, pauseButton, tabRow, chips, sep1, scroll, vsep, preview, sep2, footer] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            searchIcon.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            searchIcon.centerYAnchor.constraint(equalTo: search.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 24),
            search.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 10),
            search.trailingAnchor.constraint(equalTo: pauseButton.leadingAnchor, constant: -10),
            search.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            pauseButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            pauseButton.centerYAnchor.constraint(equalTo: search.centerYAnchor),

            tabRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            tabRow.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 12),
            chips.leadingAnchor.constraint(greaterThanOrEqualTo: tabRow.trailingAnchor, constant: 12),
            chips.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            chips.centerYAnchor.constraint(equalTo: tabRow.centerYAnchor),

            sep1.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sep1.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            sep1.topAnchor.constraint(equalTo: tabRow.bottomAnchor, constant: 10),

            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 4),
            scroll.topAnchor.constraint(equalTo: sep1.bottomAnchor, constant: 4),
            scroll.bottomAnchor.constraint(equalTo: sep2.topAnchor, constant: -4),
            scroll.widthAnchor.constraint(equalTo: root.widthAnchor, multiplier: 0.42),

            vsep.leadingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: 4),
            vsep.topAnchor.constraint(equalTo: sep1.bottomAnchor),
            vsep.bottomAnchor.constraint(equalTo: sep2.topAnchor),
            vsep.widthAnchor.constraint(equalToConstant: 1),

            preview.leadingAnchor.constraint(equalTo: vsep.trailingAnchor),
            preview.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            preview.topAnchor.constraint(equalTo: sep1.bottomAnchor),
            preview.bottomAnchor.constraint(equalTo: sep2.topAnchor),

            sep2.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sep2.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            sep2.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -9),
        ])
        panel = p
    }

    private func updateTabs() {
        for (i, b) in tabButtons.enumerated() {
            let on = i == tab.rawValue
            b.layer?.backgroundColor = on ? ModuleID.clipboard.tint.withAlphaComponent(0.22).cgColor : NSColor.clear.cgColor
            b.contentTintColor = on ? .labelColor : .secondaryLabelColor
            b.attributedTitle = NSAttributedString(string: Tab(rawValue: i)!.title, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: on ? .semibold : .medium),
                .foregroundColor: on ? NSColor.labelColor : NSColor.secondaryLabelColor,
            ])
        }
    }

    private func setTab(_ t: Tab) {
        tab = t
        updateTabs()
        reload()
    }

    private func setChips(_ items: [String], ai: Bool = false, thinking: Bool = false) {
        chips.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if thinking {
            let spin = NSProgressIndicator()
            spin.style = .spinning; spin.controlSize = .small; spin.startAnimation(nil)
            chips.addArrangedSubview(spin)
            chips.addArrangedSubview(Kit.label("Understanding…", size: 11, color: .secondaryLabelColor))
            return
        }
        if ai, !items.isEmpty { chips.addArrangedSubview(Kit.symbol("sparkles", size: 11, color: ModuleID.clipboard.tint)) }
        for s in items.prefix(5) {
            let l = Kit.label(s, size: 11, weight: .medium, color: .labelColor)
            let box = NSView()
            box.wantsLayer = true
            box.layer?.cornerRadius = 9
            box.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            l.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(l)
            NSLayoutConstraint.activate([
                l.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
                l.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
                l.topAnchor.constraint(equalTo: box.topAnchor, constant: 2),
                l.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -2),
            ])
            chips.addArrangedSubview(box)
        }
    }

    // MARK: Data

    private func reload(keepSelection: Bool = false) {
        let selectedID = keepSelection ? selectedClip?.id : nil
        let q = search.stringValue.trimmingCharacters(in: .whitespaces)
        let store = ClipStore.shared
        var newRows: [Row] = []
        if q.isEmpty {
            setChips([])
            switch tab {
            case .all:
                let pins = store.pinned()
                if !pins.isEmpty { newRows.append(.header("PINNED")); newRows += pins.map { .clip($0) } }
                let recent = store.recent(limit: 300)
                if !recent.isEmpty { newRows.append(.header(pins.isEmpty ? "RECENT" : "RECENT")); newRows += recent.map { .clip($0) } }
            case .pinned:
                newRows = store.pinned().map { .clip($0) }
            default:
                newRows = store.recent(limit: 300, kinds: tab.kinds, includePinned: true).map { .clip($0) }
            }
        } else {
            let out = ClipSearch.run(q)
            newRows = rowsFor(out)
            setChips(out.understood)
            scheduleAI(q)
        }
        highlightWords = q.isEmpty ? [] : ClipSearch.parse(q, knownApps: []).words
        rows = newRows
        table.reloadData()
        if let id = selectedID, let i = rows.firstIndex(where: { if case let .clip(c) = $0 { return c.id == id }; return false }) {
            select(i)
        } else {
            select(firstClipRow() ?? -1)
        }
        updateFooter()
    }

    /// Rows for a search result: best match, then matches, then items related by meaning.
    private func rowsFor(_ out: ClipSearch.Outcome) -> [Row] {
        var r: [Row] = []
        var clips = filterTab(out.clips)
        if let a = out.answer, let c = clips.first(where: { $0.id == a.clipID }) ?? ClipStore.shared.clip(a.clipID) {
            r.append(.answer(c, a.value))
            clips.removeAll { $0.id == c.id }
        }
        r += clips.map { .clip($0) }
        let related = filterTab(out.related)
        if !related.isEmpty {
            r.append(.header(clips.isEmpty && r.isEmpty ? "NO EXACT MATCH · CLOSE MATCHES" : "CLOSE MATCHES"))
            r += related.map { .clip($0) }
        }
        if r.isEmpty {
            r.append(.message(ClipHistory.shared.isPaused ? "Nothing found. Recording is paused, so new copies aren't being kept."
                                                          : "Nothing found. Try fewer words, a type (“link”, “code”), an app (“from slack”) or a time (“yesterday”)."))
        }
        return r
    }

    private func filterTab(_ clips: [Clip]) -> [Clip] {
        switch tab {
        case .all: clips
        case .pinned: clips.filter(\.pinned)
        default: clips.filter { tab.kinds.contains($0.kind) }
        }
    }

    /// After a short pause, lets the on-device model refine the search (adds synonyms, dates, apps)
    /// and pick the single best item. Instant results stay if the model finds nothing better.
    private func scheduleAI(_ q: String) {
        aiTask?.cancel()
        guard ClipAI.shared.modelAvailable, Prefs.clipboardAI, q.split(separator: " ").count >= 2 else { return }
        aiTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self, !Task.isCancelled, self.search.stringValue.trimmingCharacters(in: .whitespaces) == q else { return }
            let before = self.rows
            let selectedID = self.selectedClip?.id
            self.setChips([], thinking: true)
            let out = await ClipSearch.runWithAI(q)
            guard !Task.isCancelled, self.search.stringValue.trimmingCharacters(in: .whitespaces) == q else { return }
            guard let out, !(out.clips.isEmpty && out.related.isEmpty && out.answer == nil) else {
                self.setChips(ClipSearch.parse(q, knownApps: ClipStore.shared.knownApps()).understood); return
            }
            let newRows = self.rowsFor(out)
            // Keep the instant list if the model only produced an empty-result hint.
            if case .message = newRows.first, before.contains(where: { if case .clip = $0 { return true }; return false }) {
                self.setChips(out.understood, ai: true); return
            }
            self.rows = newRows
            self.table.reloadData()
            // A best match takes the selection; otherwise keep what the user had selected.
            if out.answer != nil { self.select(0) }
            else if let id = selectedID, let i = self.rows.firstIndex(where: { self.clip(at: $0)?.id == id }) { self.select(i) }
            else { self.select(self.firstClipRow() ?? -1) }
            self.setChips(out.understood, ai: true)
            self.updateFooter()
        }
    }

    private func clip(at row: Row) -> Clip? {
        switch row {
        case let .clip(c), let .answer(c, _): c
        default: nil
        }
    }

    private func firstClipRow() -> Int? {
        rows.firstIndex { clip(at: $0) != nil }
    }

    private var selectedClip: Clip? {
        let r = table.selectedRow
        guard r >= 0, r < rows.count else { return nil }
        return clip(at: rows[r])
    }

    /// All selected items, top to bottom (⇧/⌘-click or ⇧↑↓ to select several).
    private var selectedClips: [Clip] {
        table.selectedRowIndexes.sorted().compactMap { $0 < rows.count ? clip(at: rows[$0]) : nil }
    }

    /// The value the Best-match row offers (a code, number…), when that row is the one selected.
    private var selectedAnswerValue: String? {
        let r = table.selectedRow
        guard r >= 0, r < rows.count, case let .answer(_, v) = rows[r], table.selectedRowIndexes.count == 1 else { return nil }
        return v
    }

    private func clipRows() -> [Clip] { rows.compactMap { clip(at: $0) } }

    private func select(_ i: Int, extend: Bool = false) {
        guard i >= 0, i < rows.count, clip(at: rows[i]) != nil else { table.deselectAll(nil); showPreview(); return }
        table.selectRowIndexes([i], byExtendingSelection: extend)
        table.scrollRowToVisible(i)
        showPreview()
    }

    private func showPreview() {
        let many = selectedClips
        if many.count > 1 { preview.showMany(many); return }
        preview.show(selectedClip, highlight: highlightWords, value: selectedAnswerValue)
    }

    private func move(_ delta: Int, extend: Bool = false) {
        var i = extend ? (delta > 0 ? (table.selectedRowIndexes.last ?? -1) : (table.selectedRowIndexes.first ?? rows.count)) : table.selectedRow
        repeat { i += delta } while i >= 0 && i < rows.count && clip(at: rows[i]) == nil
        if i >= 0 && i < rows.count { select(i, extend: extend) }
    }

    private func updateFooter() {
        if let until = ClipHistory.shared.pausedUntil {
            let when = until == .distantFuture ? "until you resume" : "until " + DateFormatter.localizedString(from: until, dateStyle: .none, timeStyle: .short)
            footer.stringValue = "⏸ Recording paused \(when)  ·  click ⏸ to resume  ·  history is still here to search and paste"
            return
        }
        let n = clipRows().count
        let paste = Prefs.clipboardPasteDirectly && AXIsProcessTrusted() ? "⏎ paste" : "⏎ copy"
        let sel = table.selectedRowIndexes.count
        if sel > 1 {
            footer.stringValue = "\(sel) selected  ·  ⏎ paste them together  ·  ⌘C copy together  ·  ⌘⌫ delete  ·  ⌘Z undo"
            return
        }
        footer.stringValue = "\(n) item\(n == 1 ? "" : "s")  ·  \(paste)  ·  ⇧⏎ plain  ·  ⌥⏎ type it  ·  ⌘T formats  ·  ⌘E edit  ·  ⌘P pin  ·  ⇧↓ select more  ·  ⌘⌫ delete  ·  ⌘Z undo"
    }

    func updatePauseButton() {
        let paused = ClipHistory.shared.isPaused
        pauseButton.image = NSImage(systemSymbolName: paused ? "play.circle.fill" : "pause.circle", accessibilityDescription: paused ? "Resume recording" : "Pause recording")?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .regular))
        pauseButton.contentTintColor = paused ? .systemOrange : .tertiaryLabelColor
        pauseButton.toolTip = paused ? "Recording is paused. Click to resume." : "Pause recording (e.g. while screen sharing)"
    }

    @objc private func pauseMenu(_ sender: NSButton) {
        if ClipHistory.shared.isPaused { ClipHistory.shared.resume(); return }
        let m = NSMenu()
        for (title, mins) in [("Pause for 15 minutes", 15), ("Pause for 1 hour", 60), ("Pause for 8 hours", 480)] {
            m.addItem(ClosureMenuItem(title) { ClipHistory.shared.pause(minutes: mins) })
        }
        m.addItem(ClosureMenuItem("Pause until I resume") { ClipHistory.shared.pause(minutes: nil) })
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    // Section headers are plain (non-group) rows so they don't get the opaque floating group style.
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] {
        case .header: 26
        case .answer: 62
        case .message: 70
        case .clip: 48
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { HoverRowView() }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { clip(at: rows[row]) != nil }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case let .header(title):
            let l = Kit.label(title, size: 10.5, weight: .semibold, color: .tertiaryLabelColor)
            let v = NSView()
            l.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(l)
            NSLayoutConstraint.activate([l.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 8),
                                         l.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -3)])
            return v
        case let .clip(c):
            let index = clipRows().firstIndex(where: { $0.id == c.id }) ?? 99
            let cell = (tableView.makeView(withIdentifier: ClipRowView.id, owner: nil) as? ClipRowView) ?? ClipRowView()
            cell.configure(c, quickIndex: index < 9 ? index + 1 : nil, highlight: highlightWords)
            return cell
        case let .answer(c, value):
            return AnswerRowView(clip: c, value: value)
        case let .message(text):
            let l = Kit.wrapping(text, size: 12.5, color: .secondaryLabelColor, width: 300)
            let v = NSView()
            l.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(l)
            NSLayoutConstraint.activate([l.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 12),
                                         l.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -12),
                                         l.centerYAnchor.constraint(equalTo: v.centerYAnchor)])
            return v
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) { showPreview(); updateFooter() }

    /// Drag a row out into any app (text, image file, or the original files).
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let c = clip(at: rows[row]) else { return nil }
        switch c.kind {
        case .image: return c.imageFile.map { ClipStore.imageURL($0) as NSURL }
        case .file: return c.fileURLs.first.map { $0 as NSURL }
        default: return c.text as NSString
        }
    }

    @objc private func doubleClicked() {
        if table.clickedRow >= 0 { select(table.clickedRow); perform(.paste) }
    }

    // MARK: Keys

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.moveDown(_:)): move(1); return true
        case #selector(NSResponder.moveUp(_:)): move(-1); return true
        case #selector(NSResponder.moveDownAndModifySelection(_:)): move(1, extend: true); return true
        case #selector(NSResponder.moveUpAndModifySelection(_:)): move(-1, extend: true); return true
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            let mods = NSEvent.modifierFlags
            perform(mods.contains(.option) ? .type : mods.contains(.shift) ? .pastePlain : .paste); return true
        case #selector(NSResponder.cancelOperation(_:)):
            if !search.stringValue.isEmpty { search.stringValue = ""; reload() } else { close() }
            return true
        case #selector(NSResponder.insertTab(_:)): setTab(Tab(rawValue: (tab.rawValue + 1) % Tab.allCases.count)!); return true
        case #selector(NSResponder.insertBacktab(_:)): setTab(Tab(rawValue: (tab.rawValue + Tab.allCases.count - 1) % Tab.allCases.count)!); return true
        default: return false
        }
    }

    func controlTextDidChange(_ obj: Notification) { reload() }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.window === self.panel else { return e }
            return self.handleKey(e) ? nil : e
        }
    }

    /// ⌘-shortcuts inside the panel. Returns true if handled.
    private func handleKey(_ e: NSEvent) -> Bool {
        let f = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard f.contains(.command) else { return false }
        let key = e.charactersIgnoringModifiers?.lowercased() ?? ""
        if let n = Int(key), (1...9).contains(n) {
            let clips = clipRows()
            if n <= clips.count, let i = rows.firstIndex(where: { self.clip(at: $0)?.id == clips[n - 1].id }) {
                select(i); perform(.paste)
            }
            return true
        }
        switch (key, e.keyCode) {
        case ("p", _): perform(.pin); return true
        case ("t", _): transformMenu(); return true
        case ("e", _): perform(.edit); return true
        case ("z", _): undoDelete(); return true
        case ("f", _): panel?.makeFirstResponder(search); return true
        case (_, 51): perform(.delete); return true                      // ⌘⌫
        case ("r", _): perform(.rename); return true
        case ("o", _): perform(.open); return true
        case ("c", _):
            if let ed = search.currentEditor(), ed.selectedRange.length > 0 { return false }
            perform(.copy); return true
        case (_, 126) where f.contains(.option): perform(.pinUp); return true   // ⌥⌘↑
        case (_, 125) where f.contains(.option): perform(.pinDown); return true // ⌥⌘↓
        case (",", _): close(); Dashboard.show(.clipboard); return true
        default: return false
        }
    }

    // MARK: Actions

    enum ItemAction { case paste, pastePlain, type, copy, pin, delete, rename, open, reveal, pinUp, pinDown, copyText, edit }

    private func perform(_ a: ItemAction) {
        let many = selectedClips
        guard let c = selectedClip ?? many.first else { return }
        switch a {
        case .paste, .pastePlain:
            let target = previousApp
            if many.count > 1 {
                // Several items: pasted together, one per line, in list order.
                let joined = many.map { $0.kind == .file ? $0.text : $0.text }.filter { !$0.isEmpty }.joined(separator: "\n")
                close()
                many.forEach { ClipStore.shared.touch($0.id) }
                ClipHistory.shared.paste(text: joined, into: target)
                return
            }
            if let value = selectedAnswerValue {
                close()
                ClipStore.shared.touch(c.id)
                ClipHistory.shared.paste(text: value, into: target)
                return
            }
            close()
            ClipHistory.shared.paste(c, into: target, plainText: a == .pastePlain)
        case .type:
            // ⌥⏎: type it as key presses, for fields that refuse pasting.
            let target = previousApp
            let text: String
            if many.count > 1 { text = many.map(\.text).joined(separator: "\n") }
            else if let value = selectedAnswerValue { text = value }
            else if c.kind == .file, let body = c.markdown { text = body }
            else if c.kind == .image || c.kind == .file { NSSound.beep(); return }
            else { text = c.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            close()
            many.forEach { ClipStore.shared.touch($0.id) }
            ClipHistory.shared.type(text, into: target)
        case .copy:
            close()
            if many.count > 1 {
                PasteboardMonitor.shared.write(string: many.map(\.text).joined(separator: "\n"))
                Toast.show("Copied \(many.count) items", symbol: "doc.on.clipboard", duration: 1.2)
            } else if let value = selectedAnswerValue {
                PasteboardMonitor.shared.write(string: value)
                Toast.show("Copied", symbol: "doc.on.clipboard", detail: value.count > 40 ? nil : value, duration: 1.2)
            } else {
                ClipHistory.shared.copy(c)
                Toast.show("Copied", symbol: "doc.on.clipboard", duration: 1.2)
            }
        case .pin:
            let pinAll = !many.allSatisfy(\.pinned)
            for m in many { ClipStore.shared.setPinned(m.id, pinAll) }
            reload(keepSelection: true)
            if table.selectedRow >= 0, let rv = table.rowView(atRow: table.selectedRow, makeIfNecessary: false) {
                Motion.pulse(rv, color: ModuleID.clipboard.tint)
            }
        case .pinUp: ClipStore.shared.movePin(c.id, by: -1)
        case .pinDown: ClipStore.shared.movePin(c.id, by: 1)
        case .delete:
            let r = table.selectedRowIndexes.first ?? 0
            let rich = Dictionary(uniqueKeysWithValues: many.compactMap { m in ClipStore.shared.richData(m.id).map { (m.id, $0) } })
            undoStack.append((many, rich))
            if undoStack.count > 20 { undoStack.removeFirst() }
            pendingImagePurge += many.compactMap(\.imageFile)
            ClipStore.shared.deleteKeepingFiles(many.map(\.id))
            reload()
            let next = min(r, rows.count - 1)
            select(next >= 0 && clip(at: rows[next]) != nil ? next : (firstClipRow() ?? -1))
            Toast.show(many.count == 1 ? "Deleted" : "Deleted \(many.count) items", symbol: "trash", detail: "⌘Z to undo", duration: 1.4)
        case .rename:
            modalOpen = true
            let alert = NSAlert()
            alert.messageText = "Name this item"
            alert.informativeText = "Shown instead of its first line, and searchable."
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            field.stringValue = c.customTitle ?? ""
            field.placeholderString = c.title
            alert.accessoryView = field
            alert.addButton(withTitle: "Save"); alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = field
            if alert.runModal() == .alertFirstButtonReturn {
                ClipStore.shared.rename(c.id, field.stringValue.trimmingCharacters(in: .whitespaces))
                if !c.pinned { ClipStore.shared.setPinned(c.id, true) }   // naming something = keeping it
            }
            modalOpen = false
            panel?.makeKeyAndOrderFront(nil)
            reload(keepSelection: true)
        case .edit:
            guard c.kind != .image, c.kind != .file else { return }
            editAndPaste(c)
        case .open:
            if c.kind == .link, let u = URL(string: c.text.trimmingCharacters(in: .whitespacesAndNewlines)) { close(); NSWorkspace.shared.open(u) }
            else if let s = c.sourceURL, let u = URL(string: s) { close(); NSWorkspace.shared.open(u) }
            else if c.kind == .file { close(); NSWorkspace.shared.activateFileViewerSelecting(c.fileURLs) }
        case .reveal:
            if let f = c.imageFile { close(); NSWorkspace.shared.activateFileViewerSelecting([ClipStore.imageURL(f)]) }
        case .copyText:
            close()
            PasteboardMonitor.shared.write(string: c.text)
            Toast.show("Text from image copied", symbol: "text.viewfinder", duration: 1.4)
        }
    }

    /// ⌘Z: puts back what was just deleted (same pins, names and dates).
    private func undoDelete() {
        guard let last = undoStack.popLast() else { NSSound.beep(); return }
        ClipStore.shared.restore(last.clips, rich: last.rich)
        let files = Set(last.clips.compactMap(\.imageFile))
        pendingImagePurge.removeAll { files.contains($0) }
        reload()
        if let i = rows.firstIndex(where: { clip(at: $0)?.id == last.clips.first?.id }) { select(i) }
        Toast.show("Restored", symbol: "arrow.uturn.backward", duration: 1.0)
    }

    // MARK: Transform (⌘T) and edit (⌘E)

    /// Ways to paste a text item differently, each one click (or ↑↓⏎) away.
    static func transforms(for c: Clip) -> [(String, (String) -> String?)] {
        guard c.kind != .image, c.kind != .file else {
            return c.kind == .image && !c.text.isEmpty ? [("Paste the text in the image", { $0 })] : []
        }
        var t: [(String, (String) -> String?)] = [
            ("Plain text (no formatting)", { $0 }),
            ("Trim spaces and blank lines", { s in
                s.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                    .joined(separator: "\n").replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines) }),
            ("One line (join lines)", { s in
                s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ") }),
            ("UPPERCASE", { $0.uppercased() }),
            ("lowercase", { $0.lowercased() }),
            ("Title Case", { $0.capitalized }),
            ("Sentence case", { s in s.prefix(1).uppercased() + s.dropFirst().lowercased() }),
        ]
        if c.kind == .json || ClipClassifier.classify(c.text).kind == .json {
            t.append(("Pretty JSON", { ClipPreview.prettyJSON($0) }))
            t.append(("Minified JSON", { s in
                (try? JSONSerialization.jsonObject(with: Data(s.utf8), options: [.fragmentsAllowed]))
                    .flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.withoutEscapingSlashes, .fragmentsAllowed]) }
                    .map { String(decoding: $0, as: UTF8.self) } }))
        }
        if c.kind == .link {
            t.append(("Clean link (no tracking)", { s in LinkRules.clean(s.trimmingCharacters(in: .whitespacesAndNewlines))?.cleaned ?? s }))
            t.append(("Markdown link", { s in
                let u = s.trimmingCharacters(in: .whitespacesAndNewlines)
                return "[\(URL(string: u)?.host ?? u)](\(u))" }))
        }
        if let code = c.code { t.insert(("Just the code \(code)", { _ in code }), at: 0) }
        t.append(("Quoted (“…”)", { "“\($0)”" }))
        return t
    }

    /// The versions of an item that keep (or drop) its structure: Markdown, numbered plain text,
    /// formatted rich text, a copied file's contents. Each gives plain text and, optionally, HTML.
    struct Format { let title: String; let plain: String; let html: String? }

    static func formats(for c: Clip) -> [Format] {
        guard let md = c.markdown, !md.isEmpty else { return [] }
        if c.kind == .file {
            let name = c.fileURLs.first?.lastPathComponent ?? "file"
            var f = [Format(title: "The text inside \(name), exactly", plain: md, html: nil)]
            if c.language == "Markdown" { f.append(Format(title: "The text inside, formatted (headings, lists, bold)", plain: MarkdownKit.stripMarkdown(md), html: MarkdownKit.toHTML(md))) }
            return f
        }
        var f: [Format] = []
        if c.kind == .markdown {
            f.append(Format(title: "Formatted (Markdown turned into rich text)", plain: MarkdownKit.stripMarkdown(md), html: MarkdownKit.toHTML(md)))
            f.append(Format(title: "Plain text, lists and numbering kept", plain: MarkdownKit.stripMarkdown(md), html: nil))
        } else {
            f.append(Format(title: "Markdown (lists, headings, bold, links)", plain: md, html: nil))
            f.append(Format(title: "Plain text, lists and numbering kept", plain: c.text, html: nil))
        }
        return f
    }

    private func transformMenu() {
        guard let c = selectedClip, table.selectedRowIndexes.count == 1 else { return }
        let items = Self.transforms(for: c)
        let formats = Self.formats(for: c)
        guard !items.isEmpty || !formats.isEmpty else { NSSound.beep(); return }
        let m = NSMenu(title: "Paste as")
        if !formats.isEmpty {
            m.addItem(NSMenuItem.sectionHeader(title: "Keep the structure"))
            for f in formats {
                m.addItem(ClosureMenuItem(f.title) { [weak self] in
                    guard let self else { return }
                    let target = self.previousApp
                    self.close()
                    ClipStore.shared.touch(c.id)
                    ClipHistory.shared.paste(plain: f.plain, html: f.html, into: target)
                })
            }
        }
        if c.kind != .image, c.kind != .file || c.markdown != nil {
            let text = c.kind == .file ? (c.markdown ?? "") : (c.kind == .markdown ? c.text : c.text)
            m.addItem(ClosureMenuItem("Type it (for fields that block pasting)  ⌥⏎") { [weak self] in
                guard let self else { return }
                let target = self.previousApp
                self.close()
                ClipStore.shared.touch(c.id)
                ClipHistory.shared.type(text.trimmingCharacters(in: .whitespacesAndNewlines), into: target)
            })
        }
        if !items.isEmpty { m.addItem(NSMenuItem.sectionHeader(title: "Paste as")) }
        for (title, f) in items {
            m.addItem(ClosureMenuItem(title) { [weak self] in
                guard let self, let out = f(c.text), !out.isEmpty else { NSSound.beep(); return }
                let target = self.previousApp
                self.close()
                ClipStore.shared.touch(c.id)
                ClipHistory.shared.paste(text: out, into: target)
            })
        }
        let row = table.selectedRow
        let rect = row >= 0 ? table.rect(ofRow: row) : .zero
        modalOpen = true
        m.popUp(positioning: m.items.dropFirst().first, at: NSPoint(x: rect.minX + 40, y: rect.maxY), in: table)
        modalOpen = false
    }

    /// ⌘E: change the text, then paste (or keep the edited copy in history).
    private func editAndPaste(_ c: Clip) {
        modalOpen = true
        let alert = NSAlert()
        alert.messageText = "Edit, then paste"
        alert.informativeText = "The original stays in your history."
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 200))
        tv.string = c.text
        tv.font = [.code, .json, .path].contains(c.kind) ? .monospacedSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 13)
        tv.isRichText = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        let sv = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: 200))
        sv.documentView = tv
        sv.hasVerticalScroller = true
        sv.borderType = .bezelBorder
        alert.accessoryView = sv
        alert.addButton(withTitle: "Paste")
        alert.addButton(withTitle: "Save as New Item")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = tv
        let r = alert.runModal()
        modalOpen = false
        let text = tv.string
        switch r {
        case .alertFirstButtonReturn:
            let target = previousApp
            close()
            ClipHistory.shared.paste(text: text, into: target)
        case .alertSecondButtonReturn:
            PasteboardMonitor.shared.write(string: text)
            ClipHistory.shared.capture(NSPasteboard.general, app: NSRunningApplication.current)
            panel?.makeKeyAndOrderFront(nil)
            reload()
        default:
            panel?.makeKeyAndOrderFront(nil)
        }
    }
}

/// The Best-match row: the exact value to paste (or the item), with where it came from.
final class AnswerRowView: NSView {
    init(clip c: Clip, value: String?) {
        super.init(frame: .zero)
        let star = NSImageView(image: NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Best match")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold)) ?? NSImage())
        star.contentTintColor = ModuleID.clipboard.tint
        let label = Kit.label(value != nil ? "BEST MATCH · PASTES JUST THIS" : "BEST MATCH", size: 9.5, weight: .bold, color: ModuleID.clipboard.tint)
        let main = Kit.label(value ?? c.safeTitle, size: value != nil ? 16 : 13.5, weight: .semibold)
        main.lineBreakMode = .byTruncatingTail
        if value != nil, [.code, .json, .path].contains(c.kind) || c.code != nil { main.font = .monospacedSystemFont(ofSize: 16, weight: .semibold) }
        let from = [value != nil ? "from “\(c.safeTitle.prefix(40))”" : nil, c.appName, ClipRowView.ago(c.created)].compactMap { $0 }.joined(separator: " · ")
        let sub = Kit.label(from, size: 11, color: .secondaryLabelColor)
        sub.lineBreakMode = .byTruncatingTail
        let text = Kit.vstack([label, main, sub], spacing: 1)
        main.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sub.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = Kit.hstack([star, text], spacing: 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
                                     row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
                                     row.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// List row with a soft rounded hover and a tinted selection.
final class HoverRowView: NSTableRowView {
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func prepareForReuse() { super.prepareForReuse(); hovering = false }
    override func drawBackground(in dirtyRect: NSRect) {
        guard hovering, !isSelected else { return }
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 8, yRadius: 8).fill()
    }
    override func drawSelection(in dirtyRect: NSRect) {
        let tint = ModuleID.clipboard.tint
        (isEmphasized ? tint.withAlphaComponent(0.22) : NSColor.labelColor.withAlphaComponent(0.09)).setFill()
        let r = NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 8, yRadius: 8)
        r.fill()
        if isEmphasized { tint.withAlphaComponent(0.45).setStroke(); r.lineWidth = 1; r.stroke() }
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// Borderless panel that can still take keyboard focus (for the search field).
final class ClipPanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Table that forwards ⌘-keys to the panel when it has focus (after a click).
final class ClipTableView: NSTableView {
    var onKey: ((NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }
}

// MARK: - Row

final class ClipRowView: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("ClipRow")
    private let badge = NSView()
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let trailing = NSTextField(labelWithString: "")
    private let pin = NSImageView()
    private static let thumbs = NSCache<NSString, NSImage>()

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 7
        badge.layer?.masksToBounds = true
        icon.imageScaling = .scaleProportionallyUpOrDown
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        title.cell?.usesSingleLineMode = true
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = .secondaryLabelColor
        subtitle.lineBreakMode = .byTruncatingTail
        trailing.font = .monospacedSystemFont(ofSize: 10.5, weight: .medium)
        trailing.textColor = .tertiaryLabelColor
        pin.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned")?.withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        pin.contentTintColor = ModuleID.clipboard.tint
        for v in [badge, icon, title, subtitle, trailing, pin] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: 32), badge.heightAnchor.constraint(equalToConstant: 32),
            icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor), icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 32), icon.heightAnchor.constraint(equalToConstant: 32),
            title.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 10),
            title.trailingAnchor.constraint(lessThanOrEqualTo: pin.leadingAnchor, constant: -6),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -6),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 1),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            trailing.centerYAnchor.constraint(equalTo: subtitle.centerYAnchor),
            pin.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            pin.centerYAnchor.constraint(equalTo: title.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ c: Clip, quickIndex: Int?, highlight: [String] = []) {
        let t = c.safeTitle.isEmpty ? c.kind.label : c.safeTitle
        title.attributedStringValue = Self.highlighted(t, words: c.sensitive && Prefs.clipboardHidePasswords ? [] : highlight,
                                                       font: .systemFont(ofSize: 13, weight: .medium))
        var meta: [String] = []
        if let a = c.appName { meta.append(a) }
        meta.append(Self.ago(c.created))
        switch c.kind {
        case .code, .json:
            meta.append(c.language ?? "Code")
            let n = c.text.split(separator: "\n").count
            meta.append(n == 1 ? "1 line" : "\(n) lines")
        case .image: meta.append("\(c.imageWidth)×\(c.imageHeight)")
        case .link: if let h = URL(string: c.text.trimmingCharacters(in: .whitespacesAndNewlines))?.host { meta.append(h) }
        case .text: if c.text.count > 140 { meta.append("\(c.text.count) chars") }
        default: break
        }
        if c.sensitive { meta.append("password") }
        if c.kind == .file, c.markdown != nil { meta.append("text kept") }
        else if c.markdown != nil && c.kind != .markdown { meta.append("lists kept") }
        else if c.richType != nil { meta.append("formatted") }
        if let code = c.code, c.customTitle == nil { meta.append("code \(code)") }
        subtitle.stringValue = meta.joined(separator: " · ")
        trailing.stringValue = quickIndex.map { "⌘\($0)" } ?? ""
        pin.isHidden = !c.pinned

        // Badge: thumbnail for images, swatch for colors, tinted symbol otherwise.
        icon.image = nil
        badge.layer?.backgroundColor = c.kind.tint.withAlphaComponent(0.16).cgColor
        if c.kind == .image, let f = c.imageFile {
            if let img = Self.thumbs.object(forKey: f as NSString) ?? NSImage(contentsOf: ClipStore.thumbURL(f)) {
                Self.thumbs.setObject(img, forKey: f as NSString)
                icon.image = img
                icon.imageScaling = .scaleProportionallyUpOrDown
            }
        } else if c.kind == .color, let col = NSColor(cssString: c.text) {
            badge.layer?.backgroundColor = col.cgColor
        } else {
            icon.image = NSImage(systemSymbolName: c.sensitive ? "key.fill" : c.kind.symbol, accessibilityDescription: c.kind.label)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
            icon.imageScaling = .scaleNone
            icon.contentTintColor = c.kind.tint == .secondaryLabelColor ? .labelColor : c.kind.tint
        }
    }

    /// Title with the searched words tinted and bold (prefix matches, like the search itself).
    static func highlighted(_ s: String, words: [String], font: NSFont) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail   // one line, "…" at the end
        let a = NSMutableAttributedString(string: s.replacingOccurrences(of: "\n", with: " "),
                                          attributes: [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: para])
        let ns = s as NSString
        for w in words where w.count >= 2 {
            var r = NSRange(location: 0, length: ns.length)
            while true {
                let f = ns.range(of: w, options: [.caseInsensitive, .diacriticInsensitive], range: r)
                if f.location == NSNotFound { break }
                a.addAttributes([.foregroundColor: ModuleID.clipboard.tint, .font: NSFont.systemFont(ofSize: font.pointSize, weight: .bold)], range: f)
                r = NSRange(location: f.location + f.length, length: ns.length - f.location - f.length)
            }
        }
        return a
    }

    static func ago(_ d: Date) -> String {
        let s = -d.timeIntervalSinceNow
        if s < 60 { return "just now" }
        if s < 3600 { return "\(Int(s / 60)) min ago" }
        if s < 86400 { return "\(Int(s / 3600)) h ago" }
        if s < 7 * 86400 { return "\(Int(s / 86400)) d ago" }
        let f = DateFormatter(); f.dateFormat = "d MMM"
        return f.string(from: d)
    }
}

extension NSColor {
    /// Parses "#ff3b30", "ff3b30", "#f30", "rgb(255, 59, 48)" (alpha optional).
    convenience init?(cssString raw: String) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("rgb") {
            let nums = s.components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted).compactMap(Double.init)
            guard nums.count >= 3 else { return nil }
            self.init(srgbRed: nums[0] / 255, green: nums[1] / 255, blue: nums[2] / 255, alpha: nums.count > 3 ? min(1, nums[3]) : 1)
            return
        }
        var hex = s.hasPrefix("#") ? String(s.dropFirst()) : s
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6 || hex.count == 8, let v = UInt64(hex, radix: 16) else { return nil }
        let a = hex.count == 8 ? Double(v & 0xff) / 255 : 1
        let rgb = hex.count == 8 ? v >> 8 : v
        self.init(srgbRed: Double((rgb >> 16) & 0xff) / 255, green: Double((rgb >> 8) & 0xff) / 255, blue: Double(rgb & 0xff) / 255, alpha: a)
    }
}
