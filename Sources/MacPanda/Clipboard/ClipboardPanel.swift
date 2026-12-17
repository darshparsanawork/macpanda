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
            case .text: [.text, .email, .phone, .number, .color, .path]
            case .links: [.link]
            case .code: [.code, .json]
            case .images: [.image]
            case .files: [.file]
            }
        }
    }

    private enum Row { case header(String), clip(Clip) }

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
    func demoMove(_ delta: Int) { move(delta) }
    func demoAction(_ a: ItemAction) { perform(a) }
    func demoTab(_ t: Tab) { setTab(t) }
    func demoSelect(where match: (Clip) -> Bool) {
        if let i = rows.firstIndex(where: { if case let .clip(c) = $0 { return match(c) }; return false }) { select(i) }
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

        for v in [searchIcon, search, tabRow, chips, sep1, scroll, vsep, preview, sep2, footer] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            searchIcon.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            searchIcon.centerYAnchor.constraint(equalTo: search.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 24),
            search.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 10),
            search.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            search.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),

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
            newRows = filterTab(out.clips).map { .clip($0) }
            setChips(out.understood + (out.usedMeaning ? ["by meaning"] : []))
            scheduleAI(q)
        }
        rows = newRows
        table.reloadData()
        if let id = selectedID, let i = rows.firstIndex(where: { if case let .clip(c) = $0 { return c.id == id }; return false }) {
            select(i)
        } else {
            select(firstClipRow() ?? -1)
        }
        updateFooter()
    }

    private func filterTab(_ clips: [Clip]) -> [Clip] {
        switch tab {
        case .all: clips
        case .pinned: clips.filter(\.pinned)
        default: clips.filter { tab.kinds.contains($0.kind) }
        }
    }

    /// After a short pause, lets the on-device model refine the search (adds synonyms, dates, apps).
    private func scheduleAI(_ q: String) {
        aiTask?.cancel()
        guard ClipAI.shared.modelAvailable, Prefs.clipboardAI, q.split(separator: " ").count >= 2 else { return }
        aiTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard let self, !Task.isCancelled, self.search.stringValue.trimmingCharacters(in: .whitespaces) == q else { return }
            let instantCount = self.rows.count
            self.setChips([], thinking: true)
            let out = await ClipSearch.runWithAI(q)
            guard !Task.isCancelled, self.search.stringValue.trimmingCharacters(in: .whitespaces) == q else { return }
            guard let out else { self.reload(keepSelection: true); return }
            let clips = self.filterTab(out.clips)
            // Keep instant results if the model found nothing better.
            if clips.isEmpty && instantCount > 0 { self.setChips(ClipSearch.parse(q, knownApps: ClipStore.shared.knownApps()).understood); return }
            self.rows = clips.map { .clip($0) }
            self.table.reloadData()
            self.select(self.firstClipRow() ?? -1)
            self.setChips(out.understood, ai: true)
            self.updateFooter()
        }
    }

    private func firstClipRow() -> Int? {
        rows.firstIndex { if case .clip = $0 { return true }; return false }
    }

    private var selectedClip: Clip? {
        let r = table.selectedRow
        guard r >= 0, r < rows.count, case let .clip(c) = rows[r] else { return nil }
        return c
    }

    private func clipRows() -> [Clip] { rows.compactMap { if case let .clip(c) = $0 { return c }; return nil } }

    private func select(_ i: Int) {
        guard i >= 0, i < rows.count else { table.deselectAll(nil); preview.show(nil); return }
        table.selectRowIndexes([i], byExtendingSelection: false)
        table.scrollRowToVisible(i)
        preview.show(selectedClip)
    }

    private func move(_ delta: Int) {
        var i = table.selectedRow
        repeat { i += delta } while i >= 0 && i < rows.count && { if case .header = rows[i] { return true }; return false }()
        if i >= 0 && i < rows.count { select(i) }
    }

    private func updateFooter() {
        let n = clipRows().count
        let sync = UniversalClipboard.status().isOn ? "  ·  📱 picks reach your iPhone via Universal Clipboard" : ""
        let paste = Prefs.clipboardPasteDirectly && AXIsProcessTrusted() ? "⏎ paste" : "⏎ copy"
        footer.stringValue = "\(n) item\(n == 1 ? "" : "s")  ·  ↑↓ move  ·  \(paste)  ·  ⇧⏎ plain text  ·  ⌘P pin  ·  ⌘⌫ delete  ·  ⌘1–9 quick pick\(sync)"
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    // Section headers are plain (non-group) rows so they don't get the opaque floating group style.
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .header = rows[row] { return 24 }
        return 48
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { HoverRowView() }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .header = rows[row] { return false }
        return true
    }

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
            cell.configure(c, quickIndex: index < 9 ? index + 1 : nil)
            return cell
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) { preview.show(selectedClip) }

    /// Drag a row out into any app (text, image file, or the original files).
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard case let .clip(c) = rows[row] else { return nil }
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
        case #selector(NSResponder.insertNewline(_:)):
            perform(NSEvent.modifierFlags.contains(.shift) ? .pastePlain : .paste); return true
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
            if n <= clips.count, let i = rows.firstIndex(where: { if case let .clip(c) = $0 { return c.id == clips[n - 1].id }; return false }) {
                select(i); perform(.paste)
            }
            return true
        }
        switch (key, e.keyCode) {
        case ("p", _): perform(.pin); return true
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

    enum ItemAction { case paste, pastePlain, copy, pin, delete, rename, open, reveal, pinUp, pinDown, copyText }

    private func perform(_ a: ItemAction) {
        guard let c = selectedClip else { return }
        switch a {
        case .paste, .pastePlain:
            let target = previousApp
            close()
            ClipHistory.shared.paste(c, into: target, plainText: a == .pastePlain)
        case .copy:
            close()
            ClipHistory.shared.copy(c)
            Toast.show("Copied", symbol: "doc.on.clipboard", duration: 1.2)
        case .pin:
            ClipStore.shared.setPinned(c.id, !c.pinned)
            reload(keepSelection: true)
            if table.selectedRow >= 0, let rv = table.rowView(atRow: table.selectedRow, makeIfNecessary: false) {
                Motion.pulse(rv, color: ModuleID.clipboard.tint)
            }
        case .pinUp: ClipStore.shared.movePin(c.id, by: -1)
        case .pinDown: ClipStore.shared.movePin(c.id, by: 1)
        case .delete:
            let r = table.selectedRow
            ClipStore.shared.delete(c.id)
            reload()
            select(min(r, rows.count - 1) >= 0 && { if case .clip = rows[min(r, rows.count - 1)] { return true }; return false }() ? min(r, rows.count - 1) : (firstClipRow() ?? -1))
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

    func configure(_ c: Clip, quickIndex: Int?) {
        title.stringValue = c.safeTitle.isEmpty ? c.kind.label : c.safeTitle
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
