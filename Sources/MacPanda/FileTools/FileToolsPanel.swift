import AppKit
import PandaSuggest
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// File Tools module controller: entry points from Finder, hotkeys, menu and URL scheme.
@MainActor
final class FileTools {
    static let shared = FileTools()
    static let ffmpegDidChange = Notification.Name("MacPandaFFmpegDidChange")
    private(set) var installingFFmpeg = false

    func run(_ action: Action) {
        switch action {
        case .fileToolsForSelection: openFinderSelection()
        case .fileToolsWindow: open([])
        default: break
        }
    }

    /// Opens the File Tools window for these files, with `action` preselected if given.
    func open(_ urls: [URL], action: String? = nil) {
        guard Modules.isEnabled(.fileTools) else {
            let a = NSAlert()
            a.messageText = "File Tools is turned off"
            a.informativeText = "Turn it on in the MacPanda Dashboard to convert and split files."
            a.addButton(withTitle: "Open Dashboard")
            a.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            if a.runModal() == .alertFirstButtonReturn { Dashboard.show(.fileTools) }
            return
        }
        FileToolsPanel.show(urls, action: action)
    }

    /// Runs one action straight away (Finder's MacPanda menu): a small progress window shows
    /// how far along it is (and can cancel); when done, Finder selects the results.
    func quickRun(_ actionID: String, _ urls: [URL]) {
        Log.event("quick action \(actionID): \(urls.count) item(s)")
        guard Modules.isEnabled(.fileTools), let action = FileAction.all.first(where: { $0.id == actionID }) else { open(urls); return }
        let usable = urls.filter { action.kinds.contains(FileKind.of($0)) }
        guard !usable.isEmpty else { open(urls); return }
        // Needs a choice we can't make (ffmpeg missing): show the window with this action selected.
        if action.needsFFmpeg && !FFmpeg.isAvailable { open(usable, action: actionID); return }
        let opts = JobOptions(for: actionID)
        let title = Suggest.items(for: usable).first { $0.id == actionID }?.title ?? action.title
        let count = action.together ? 1 : usable.count
        let before = usable.reduce(Int64(0)) { $0 + FileToolsPanel.size(of: $1) }
        let hud = JobHUD.show(title: title, total: count)
        let t0 = Date()
        let progress = ProgressTracker(count: count)
        let task = Task {
            do {
                let out = try await FileJobs.run(action, inputs: usable, options: opts, interactive: false, onGentle: { reason in
                    DispatchQueue.main.async { MainActor.assumeIsolated { hud.gentleReason = reason } }
                }) { i, f in
                    let (done, fraction) = progress.update(i, f)
                    DispatchQueue.main.async { MainActor.assumeIsolated { hud.update(done: done, fraction: fraction) } }
                }
                let secs = Date().timeIntervalSince(t0)
                let after = out.outputs.reduce(Int64(0)) { $0 + FileToolsPanel.size(of: $1) }
                NSWorkspace.shared.activateFileViewerSelecting(Array(out.outputs.prefix(200)))
                hud.finish(ok: !out.outputs.isEmpty || !out.notes.isEmpty,
                           message: out.outputs.isEmpty ? "Nothing to do" : JobHUD.summary(files: out.outputs.count, seconds: secs, before: before, after: after),
                           detail: out.notes.count == 1 ? out.notes[0] : out.notes.isEmpty ? nil : "\(out.notes.count) notes · open Show for details",
                           outputs: out.outputs, longJob: secs > 20)
                Log.event("quick action \(actionID) done in \(String(format: "%.2f", secs)) s, \(out.outputs.count) outputs")
                Memory.relieve()
            } catch is CancellationError {
                hud.finish(ok: false, message: "Cancelled", detail: nil, outputs: [])
            } catch {
                hud.finish(ok: false, message: "\(action.title) failed", detail: error.localizedDescription, outputs: [])
                Log.event("quick action \(actionID) failed: \(error.localizedDescription)")
            }
        }
        hud.onCancel = { task.cancel() }
    }

    /// Reads the current Finder selection (asks once for permission to talk to Finder).
    func openFinderSelection() {
        let script = """
        tell application "Finder"
            set out to ""
            repeat with a in (selection as alias list)
                set out to out & POSIX path of a & linefeed
            end repeat
            return out
        end tell
        """
        var err: NSDictionary?
        let result = NSAppleScript(source: script)?.executeAndReturnError(&err).stringValue ?? ""
        let urls = result.split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
        if urls.isEmpty {
            Toast.show(err == nil ? "Select files in Finder first" : "Allow MacPanda to read Finder's selection in System Settings → Privacy → Automation",
                       symbol: "folder.badge.questionmark", duration: 2.5)
            return
        }
        open(urls)
    }

    /// Installs ffmpeg with Homebrew in the background (MP3 / GIF / WAV-from-video need it).
    func installFFmpeg() {
        guard !installingFFmpeg else { return }
        guard let brew = FFmpeg.brewPath else {
            NSWorkspace.shared.open(URL(string: "https://brew.sh")!)
            Toast.show("Install Homebrew first (brew.sh), then click Install ffmpeg again", symbol: "shippingbox", duration: 4)
            return
        }
        installingFFmpeg = true
        NotificationCenter.default.post(name: Self.ffmpegDidChange, object: nil)
        Toast.show("Installing ffmpeg with Homebrew… (a few minutes)", symbol: "shippingbox", duration: 4)
        Task {
            let r = try? await Proc.run(brew, ["install", "ffmpeg"])
            installingFFmpeg = false
            NotificationCenter.default.post(name: Self.ffmpegDidChange, object: nil)
            if FFmpeg.isAvailable {
                Toast.show("ffmpeg installed — MP3, GIF and WAV are ready", symbol: "checkmark.circle.fill", duration: 3)
            } else {
                Toast.show("ffmpeg install failed", symbol: "xmark.octagon", detail: r?.stderr.suffix(200).description, duration: 5)
            }
        }
    }
}

// MARK: - Panel

/// The File Tools window: what you selected (with previews), the actions that fit it as big
/// buttons (most likely first), the choices that matter for the picked action (quality, size…),
/// and a Run button that says exactly what will happen ("Convert 3 videos to MP3").
@MainActor
final class FileToolsPanel: NSWindowController, NSWindowDelegate {
    private static var panels: [FileToolsPanel] = []

    static func show(_ urls: [URL], action: String? = nil) {
        // Reuse an idle panel if one is open; otherwise make a new one.
        let p: FileToolsPanel
        if let idle = panels.first(where: { !$0.isRunning }) {
            p = idle
            p.setInputs(urls.isEmpty ? p.inputs : urls)
        } else {
            p = FileToolsPanel(inputs: urls)
            panels.append(p)
        }
        if let action, let a = p.actions.first(where: { $0.id == action }) { p.pick(a) }
        p.present()
    }

    static func closeAll() { panels.forEach { $0.window?.close() } }

    private(set) var inputs: [URL] = []
    private var actions: [FileAction] = []          // suggested first, then the rest
    private var suggestions: [Suggest.Item] = []
    private var selected: FileAction?
    private var options = JobOptions()
    private var runTask: Task<Void, Never>?
    private var isRunning: Bool { runTask != nil }
    private var lastOutputs: [URL] = []
    private var showAll = false
    private var gentle: String?

    private let content = DropView()
    private let header = NSStackView()
    private let cards = NSStackView()
    private let allToggle = NSButton()
    private let actionList = NSStackView()
    private var allScroll: NSScrollView!
    private let optionsCard = Card()
    private let progress = NSProgressIndicator()
    private let status = NSTextField(wrappingLabelWithString: "")
    private var runButton: NSButton!
    private var revealButton: NSButton!
    private var closeButton: NSButton!
    private var observer: NSObjectProtocol?

    private init(inputs: [URL]) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 560),
                              styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "File Tools"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        super.init(window: window)
        window.delegate = self
        buildUI()
        setInputs(inputs)
        observer = NotificationCenter.default.addObserver(forName: FileTools.ffmpegDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildActions() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func present() {
        guard let window else { return }
        fitWindow()
        if SelfTest.isRunning { window.setFrameOrigin(NSPoint(x: -30000, y: -30000)); window.orderBack(nil); return }
        let wasVisible = window.isVisible
        window.presentOnActiveScreen()
        if !wasVisible { Motion.popIn(window) }
    }

    func windowWillClose(_ notification: Notification) {
        runTask?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        Self.panels.removeAll { $0 === self }
        DispatchQueue.main.async { Memory.relieve() }
    }

    /// Grows or shrinks the window to its content, keeping the top edge in place.
    private func fitWindow() {
        guard let window, let cv = window.contentView else { return }
        cv.layoutSubtreeIfNeeded()
        let h = min(max(cv.fittingSize.height, 420), (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 900)
        var f = window.frame
        let newH = h + (f.height - window.contentLayoutRect.height)
        f.origin.y += f.height - newH
        f.size.height = newH
        window.setFrame(f, display: true, animate: window.isVisible && !Motion.reduced)
    }

    // MARK: Layout

    private func buildUI() {
        guard let window else { return }
        content.onDrop = { [weak self] urls in self?.setInputs((self?.inputs ?? []) + urls); self?.fitWindow() }

        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 14

        cards.orientation = .vertical
        cards.alignment = .leading
        cards.spacing = 10

        allToggle.bezelStyle = .inline
        allToggle.isBordered = false
        allToggle.target = self
        allToggle.action = #selector(toggleAll)
        allToggle.font = .systemFont(ofSize: 12, weight: .medium)
        allToggle.contentTintColor = .secondaryLabelColor

        actionList.orientation = .vertical
        actionList.alignment = .leading
        actionList.spacing = 4
        let listDoc = FlippedView()
        listDoc.translatesAutoresizingMaskIntoConstraints = false
        actionList.translatesAutoresizingMaskIntoConstraints = false
        listDoc.addSubview(actionList)
        let scroll = NSScrollView()
        scroll.documentView = listDoc
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        allScroll = scroll
        NSLayoutConstraint.activate([
            actionList.leadingAnchor.constraint(equalTo: listDoc.leadingAnchor),
            actionList.trailingAnchor.constraint(equalTo: listDoc.trailingAnchor),
            actionList.topAnchor.constraint(equalTo: listDoc.topAnchor),
            actionList.bottomAnchor.constraint(equalTo: listDoc.bottomAnchor),
            listDoc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 220),
        ])

        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.isHidden = true
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 4
        status.preferredMaxLayoutWidth = 300

        closeButton = Kit.button("Close") { [weak self] in
            if self?.isRunning == true { self?.runTask?.cancel() } else { self?.window?.close() }
        }
        closeButton.keyEquivalent = "\u{1b}"
        revealButton = Kit.button("Show in Finder", symbol: "folder") { [weak self] in
            guard let self, !self.lastOutputs.isEmpty else { return }
            NSWorkspace.shared.activateFileViewerSelecting(Array(self.lastOutputs.prefix(200)))
        }
        revealButton.isHidden = true
        runButton = Kit.button("Run", symbol: "play.fill", prominent: true) { [weak self] in self?.start() }
        runButton.keyEquivalent = "\r"
        runButton.controlSize = .large
        let footer = Kit.hstack([status, Kit.spacer(), revealButton, closeButton, runButton], spacing: 8)

        let stack = Kit.vstack([header, Kit.separator(), cards, allToggle, scroll, optionsCard, progress, footer], spacing: 14)
        stack.edgeInsets = NSEdgeInsets(top: 36, left: 22, bottom: 20, right: 22)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        window.contentView = content
        let inner: CGFloat = -44
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 620),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: inner),
            stack.arrangedSubviews[1].widthAnchor.constraint(equalTo: stack.widthAnchor, constant: inner),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: inner),
            optionsCard.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: inner),
            progress.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: inner),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: inner),
        ])
    }

    private func setInputs(_ urls: [URL]) {
        var seen = Set<String>()
        let previous = inputs
        inputs = urls.filter { seen.insert($0.standardizedFileURL.path).inserted }
        if previous != inputs { selected = nil }   // fresh files → fresh default
        lastOutputs = []
        revealButton.isHidden = true
        progress.isHidden = true
        status.stringValue = ""
        rebuildHeader()
        rebuildActions()
    }

    // MARK: Header (previews, name, kinds, size)

    private func rebuildHeader() {
        header.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let thumbs = ThumbStack(urls: Array(inputs.prefix(3)))
        let title: String
        let detail: String
        if inputs.isEmpty {
            title = "Drop files or folders here"
            detail = "Or right-click files in Finder → MacPanda"
        } else {
            title = inputs.count == 1 ? inputs[0].lastPathComponent : "\(inputs.count) items"
            var counts: [String: Int] = [:]
            for u in inputs { counts[FileKind.of(u).label, default: 0] += 1 }
            let kinds = counts.sorted { $0.value > $1.value }.map { $0.value == 1 ? "1 \($0.key)" : "\($0.value) \($0.key)s" }.joined(separator: ", ")
            detail = inputs.count == 1 ? FileKind.of(inputs[0]).label : kinds
        }
        let titleLabel = Kit.label(title, size: 16, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let detailLabel = Kit.label(detail, size: 12, color: .secondaryLabelColor)
        let text = Kit.vstack([titleLabel, detailLabel], spacing: 3)
        let add = Kit.button("Add…", symbol: "plus") { [weak self] in self?.addFiles() }
        header.addArrangedSubview(thumbs)
        header.addArrangedSubview(text)
        header.addArrangedSubview(Kit.spacer())
        header.addArrangedSubview(add)
        // Total size off the main thread (folders can be big).
        let urls = inputs
        guard !urls.isEmpty else { return }
        Task.detached(priority: .userInitiated) {
            let total = urls.reduce(Int64(0)) { $0 + FileToolsPanel.size(of: $1) }
            let s = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            await MainActor.run { if self.inputs == urls { detailLabel.stringValue = detail + " · " + s } }
        }
    }

    nonisolated static func size(of url: URL) -> Int64 {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            var total: Int64 = 0
            if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
                for case let f as URL in e { total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            }
            return total
        }
        return (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    // MARK: Actions (suggested cards + all actions)

    private func pick(_ a: FileAction) {
        selected = a
        options = JobOptions(for: a.id)
        rebuildActions()
        fitWindow()
    }

    @objc private func toggleAll() { showAll.toggle(); rebuildActions(); fitWindow() }

    private func rebuildActions() {
        cards.arrangedSubviews.forEach { $0.removeFromSuperview() }
        actionList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let available = FileAction.available(for: inputs)
        suggestions = Suggest.items(for: inputs).filter { s in available.contains { $0.id == s.id } }
        let suggestedIDs = suggestions.map(\.id)
        actions = suggestedIDs.compactMap { id in available.first { $0.id == id } } + available.filter { !suggestedIDs.contains($0.id) }
        if selected.map({ s in !actions.contains { $0.id == s.id } }) ?? true {
            selected = FileAction.defaultAction(for: inputs, among: actions)
            if let s = selected { options = JobOptions(for: s.id) }
        }

        if inputs.isEmpty {
            cards.addArrangedSubview(Kit.wrapping("Drag files onto this window, or click Add…", size: 13))
        } else if actions.isEmpty {
            cards.addArrangedSubview(Kit.wrapping("No actions for this combination of files yet. Try selecting files of one type.", size: 13))
        } else {
            cards.addArrangedSubview(Kit.label("SUGGESTED", size: 10.5, weight: .semibold, color: .tertiaryLabelColor))
            let shown = suggestions.isEmpty ? Array(actions.prefix(3)).map { Suggest.Item(id: $0.id, title: $0.title, symbol: $0.symbol, asksFirst: false) } : suggestions
            var row: [NSView] = []
            for s in shown {
                guard let a = actions.first(where: { $0.id == s.id }) else { continue }
                let card = ActionCard(title: s.title, symbol: s.symbol, selected: a.id == selected?.id,
                                      badge: a.needsFFmpeg && !FFmpeg.isAvailable ? "needs ffmpeg" : nil) { [weak self] in self?.pick(a) }
                row.append(card)
                if row.count == 3 { cards.addArrangedSubview(Kit.hstack(row, spacing: 10)); row = [] }
            }
            if !row.isEmpty { cards.addArrangedSubview(Kit.hstack(row, spacing: 10)) }
        }

        let others = actions.count - suggestions.count
        allToggle.isHidden = inputs.isEmpty || others <= 0
        allToggle.title = showAll ? "Hide other actions ▴" : "All actions (\(actions.count)) ▾"
        allScroll.isHidden = !showAll || inputs.isEmpty
        if showAll {
            for group in FileAction.Group.allCases {
                let items = actions.filter { $0.group == group }
                guard !items.isEmpty else { continue }
                let h = Kit.label(group.rawValue.uppercased(), size: 10.5, weight: .semibold, color: .tertiaryLabelColor)
                actionList.addArrangedSubview(h)
                for a in items {
                    let row = ActionRow(action: a, selected: a.id == selected?.id,
                                        warning: a.needsFFmpeg && !FFmpeg.isAvailable ? "Needs ffmpeg" : nil) { [weak self] in self?.pick(a) }
                    actionList.addArrangedSubview(row)
                    row.widthAnchor.constraint(equalTo: actionList.widthAnchor).isActive = true
                }
                if let last = actionList.arrangedSubviews.last { actionList.setCustomSpacing(12, after: last) }
            }
        }
        rebuildOptions()
    }

    /// What the Run button says: "Convert 3 videos to MP3", "Compress to a size", …
    private var runTitle: String {
        guard let a = selected else { return "Run" }
        let t = suggestions.first { $0.id == a.id }?.title ?? a.title
        return t.replacingOccurrences(of: "…", with: "")
    }

    // MARK: Options

    private func rebuildOptions() {
        optionsCard.stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        runButton.title = runTitle
        runButton.isEnabled = selected != nil && !inputs.isEmpty && !isRunning
        guard let a = selected, !inputs.isEmpty else { optionsCard.isHidden = true; return }
        optionsCard.isHidden = false
        if a.needsFFmpeg && !FFmpeg.isAvailable {
            runButton.isEnabled = false
            let install = Kit.button(FileTools.shared.installingFFmpeg ? "Installing ffmpeg…" : "Install ffmpeg (free)",
                                     symbol: "arrow.down.circle", prominent: true) { FileTools.shared.installFFmpeg() }
            install.isEnabled = !FileTools.shared.installingFFmpeg
            optionsCard.add(Kit.hstack([Kit.wrapping("\(a.title) uses ffmpeg, the free open-source media engine. MacPanda installs it with Homebrew in one click.", size: 12, width: 330), Kit.spacer(), install]))
            return
        }
        func row(_ label: String, _ control: NSView, _ hint: String? = nil) {
            let l = Kit.label(label, size: 12.5, weight: .medium)
            l.translatesAutoresizingMaskIntoConstraints = false
            l.widthAnchor.constraint(equalToConstant: 92).isActive = true
            var views: [NSView] = [l, control]
            if let hint { views.append(Kit.label(hint, size: 11.5, color: .secondaryLabelColor)) }
            optionsCard.add(Kit.hstack(views, spacing: 10))
        }
        if let hints = a.qualityHints {
            let seg = NSSegmentedControl(labels: ["Best", "Balanced", "Smallest"], trackingMode: .selectOne, target: nil, action: nil)
            seg.selectedSegment = min(max(options.quality, 0), 2)
            let hintLabel = Kit.label(hints[seg.selectedSegment], size: 11.5, color: .secondaryLabelColor)
            let handler = SegmentHandler { [weak self] i in
                self?.options.quality = i
                hintLabel.stringValue = hints[i]
            }
            seg.target = handler
            seg.action = #selector(SegmentHandler.changed(_:))
            objc_setAssociatedObject(seg, &SegmentHandler.key, handler, .OBJC_ASSOCIATION_RETAIN)
            let l = Kit.label("Quality", size: 12.5, weight: .medium)
            l.translatesAutoresizingMaskIntoConstraints = false
            l.widthAnchor.constraint(equalToConstant: 92).isActive = true
            optionsCard.add(Kit.hstack([l, seg, hintLabel], spacing: 10))
        }
        for opt in a.options {
            switch opt {
            case .sizeMB:
                row("Part size", Kit.hstack([Kit.number(options.sizeMB) { [weak self] in self?.options.sizeMB = $0 }, Kit.label("MB max", color: .secondaryLabelColor)]))
            case .sizeOrRows:
                let mode = Kit.popup(["By size", a.id == "csvsplit" ? "By rows" : "By lines"], selected: options.splitByRows ? 1 : 0) { [weak self] i in
                    self?.options.splitByRows = i == 1
                    self?.rebuildOptions()
                }
                let field: NSView = options.splitByRows
                    ? Kit.hstack([Kit.number(Double(options.rows), width: 90) { [weak self] in self?.options.rows = Int($0) },
                                  Kit.label(a.id == "csvsplit" ? "rows per file (+ header)" : "lines per file", color: .secondaryLabelColor)])
                    : Kit.hstack([Kit.number(options.sizeMB) { [weak self] in self?.options.sizeMB = $0 }, Kit.label("MB per file", color: .secondaryLabelColor)])
                row("Split", Kit.hstack([mode, field]))
            case .pages:
                row("Pages", Kit.hstack([Kit.number(Double(options.pages)) { [weak self] in self?.options.pages = Int($0) }, Kit.label("per file", color: .secondaryLabelColor)]))
            case .mp3Quality:
                break
            case .bgStyle:
                row("Background", Kit.popup(["Transparent (PNG)", "White (JPEG)"], selected: options.bgWhite ? 1 : 0) { [weak self] in self?.options.bgWhite = $0 == 1 })
                row("Framing", Kit.popup(["Whole photo", "Crop to the subject"], selected: options.bgCrop ? 1 : 0) { [weak self] in self?.options.bgCrop = $0 == 1 })
            case .targetSize:
                let presets = CompressPreset.all
                let idx = presets.firstIndex { $0.kb == options.targetKB }
                let popup = Kit.popup(presets.map(\.label) + ["Custom…"], selected: idx ?? presets.count) { [weak self] i in
                    guard let self else { return }
                    if i < presets.count { self.options.targetKB = presets[i].kb } else if idx != nil { self.options.targetKB = 300 }
                    self.rebuildOptions()
                }
                var views: [NSView] = [popup]
                if idx == nil {
                    views += [Kit.number(Double(options.targetKB), width: 70) { [weak self] in self?.options.targetKB = max(20, Int($0)) },
                              Kit.label("KB", color: .secondaryLabelColor)]
                }
                row("Under", Kit.hstack(views))
            case .compressFormat:
                guard inputs.contains(where: { FileKind.of($0) == .image }) else { continue }
                row("Images as", Kit.popup(["JPEG · smallest, accepted everywhere", "Keep the original format"],
                                           selected: options.keepFormat ? 1 : 0) { [weak self] in self?.options.keepFormat = $0 == 1 })
            case .maxImage:
                let sizes = [800, 1280, 1600, 2048, 3000, 4096]
                let i = sizes.firstIndex(of: options.maxImage)
                row("Longest side", Kit.hstack([Kit.popup(sizes.map { "\($0) px" } + (i == nil ? ["\(options.maxImage) px"] : []),
                                                          selected: i ?? sizes.count) { [weak self] k in if k < sizes.count { self?.options.maxImage = sizes[k] } }]))
            }
        }
        // Where results go
        let dests = ["Next to the originals", "Downloads", "Choose a folder…"]
        let current = Prefs.fileOutputFolder
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        var labels = dests
        var sel = 0
        if let current {
            if current.standardizedFileURL == downloads?.standardizedFileURL { sel = 1 }
            else { labels.insert((current.path as NSString).abbreviatingWithTildeInPath, at: 2); sel = 2 }
        }
        row("Save to", Kit.popup(labels, selected: sel) { [weak self] i in
            switch labels[i] {
            case dests[0]: Prefs.fileOutputFolder = nil
            case dests[1]: Prefs.fileOutputFolder = downloads
            case dests[2]: self?.chooseFolder()
            default: break
            }
            self?.rebuildOptions()
        })
    }

    private func chooseFolder() {
        guard let window else { return }
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.canCreateDirectories = true
        p.prompt = "Save Here"
        p.beginSheetModal(for: window) { [weak self] r in
            if r == .OK, let u = p.url { Prefs.fileOutputFolder = u }
            self?.rebuildOptions()
        }
    }

    private func addFiles() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { [weak self] r in
            guard r == .OK, let self else { return }
            self.setInputs(self.inputs + panel.urls)
            self.fitWindow()
        }
    }

    // MARK: Run

    private func start() {
        guard let action = selected, !inputs.isEmpty, !isRunning else { return }
        options.remember(actionID: action.id)
        let inputs = self.inputs
        let opts = options
        let itemCount = action.together ? 1 : inputs.count
        let tracker = ProgressTracker(count: itemCount)
        let t0 = Date()
        progress.isHidden = false
        progress.doubleValue = 0
        revealButton.isHidden = true
        runButton.isEnabled = false
        closeButton.title = "Cancel"
        status.textColor = .secondaryLabelColor
        status.stringValue = "\(runTitle)…"
        Log.event("file tools: \(action.id) on \(inputs.count) item(s), quality \(opts.quality)")
        let before = inputs.reduce(Int64(0)) { $0 + Self.size(of: $1) }

        runTask = Task { [weak self] in
            do {
                let outcome = try await FileJobs.run(action, inputs: inputs, options: opts, interactive: true, onGentle: { reason in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.gentle = reason } }
                }) { index, fraction in
                    let (done, overall) = tracker.update(index, fraction)
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            self.progress.doubleValue = overall
                            let eta = JobHUD.eta(started: t0, fraction: overall)
                            var parts = [itemCount > 1 ? "\(done) of \(itemCount) done" : "\(Int(overall * 100))%"]
                            if itemCount > 1 { parts.append("\(Int(overall * 100))%") }
                            if let eta { parts.append(eta) }
                            if let g = self.gentle { parts.append(g) }
                            self.status.stringValue = parts.joined(separator: " · ")
                        }
                    }
                }
                guard let self else { return }
                let secs = Date().timeIntervalSince(t0)
                let after = outcome.outputs.reduce(Int64(0)) { $0 + Self.size(of: $1) }
                let head = "✓ " + JobHUD.summary(files: outcome.outputs.count, seconds: secs, before: before, after: after)
                self.finish(ok: true, message: head + (outcome.notes.isEmpty ? "" : "\n" + outcome.notes.prefix(4).joined(separator: "\n")), outputs: outcome.outputs)
                Log.event("file tools: \(action.id) done in \(String(format: "%.2f", secs)) s, \(outcome.outputs.count) outputs")
            } catch is CancellationError {
                self?.finish(ok: false, message: "Cancelled.", outputs: [])
            } catch {
                self?.finish(ok: false, message: "⚠︎ \(error.localizedDescription)", outputs: [])
                Log.event("file tools: \(action.id) failed: \(error.localizedDescription)")
            }
        }
    }

    private func finish(ok: Bool, message: String, outputs: [URL]) {
        runTask = nil
        progress.doubleValue = ok ? 1 : progress.doubleValue
        status.stringValue = message
        status.textColor = ok ? .labelColor : .systemOrange
        closeButton.title = "Done"
        runButton.isEnabled = true
        lastOutputs = outputs
        revealButton.isHidden = outputs.isEmpty
        if ok, !outputs.isEmpty, !SelfTest.isRunning {
            // Finder comes forward with the new files already selected.
            NSWorkspace.shared.activateFileViewerSelecting(Array(outputs.prefix(200)))
            if Prefs.fileCloseAfterRun {
                let lines = message.split(separator: "\n").map(String.init)
                Toast.show(lines.first ?? "Done", symbol: "checkmark.circle.fill",
                           detail: lines.dropFirst().prefix(3).joined(separator: "\n").nilIfEmpty, duration: 3.5)
                window?.close()
            } else {
                window?.makeKeyAndOrderFront(nil)
            }
        }
        fitWindow()
        Memory.relieve()
    }

    // Test hooks
    func runForTesting(_ id: String, options o: JobOptions) async -> (Bool, String, [URL]) {
        guard let a = actions.first(where: { $0.id == id }) else { return (false, "not offered", []) }
        do {
            let out = try await FileJobs.run(a, inputs: inputs, options: o) { _, _ in }
            return (true, out.notes.joined(separator: " "), out.outputs)
        } catch { return (false, error.localizedDescription, []) }
    }

    var offeredActionIDs: [String] { actions.map(\.id) }
    var selectedActionID: String? { selected?.id }
    static func testPanel(_ urls: [URL]) -> FileToolsPanel { let p = FileToolsPanel(inputs: urls); panels.append(p); p.fitWindow(); return p }
    var windowForTesting: NSWindow? { window }
    static var frontForDemo: NSWindow? { panels.last?.window }
}

/// Target for a segmented control's action (kept alive by the control).
final class SegmentHandler: NSObject {
    nonisolated(unsafe) static var key = 0
    let onChange: @MainActor (Int) -> Void
    init(_ onChange: @escaping @MainActor (Int) -> Void) { self.onChange = onChange }
    @objc func changed(_ sender: NSSegmentedControl) { let i = sender.selectedSegment; MainActor.assumeIsolated { onChange(i) } }
}

/// A suggested action: icon over a short title, as a big clickable tile.
final class ActionCard: NSControl {
    private let titleText: String
    private let symbol: String
    private let isSelected: Bool
    private let badge: String?
    private let onPick: @MainActor () -> Void
    private var hovering = false { didSet { needsDisplay = true } }

    init(title: String, symbol: String, selected: Bool, badge: String?, onPick: @escaping @MainActor () -> Void) {
        titleText = title; self.symbol = symbol; isSelected = selected; self.badge = badge; self.onPick = onPick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 185).isActive = true
        heightAnchor.constraint(equalToConstant: 74).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(title)
        toolTip = title
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
        let accent = NSColor.controlAccentColor
        (isSelected ? accent.withAlphaComponent(0.2) : hovering ? Kit.cardBG.blended(withFraction: 0.35, of: .labelColor)?.withAlphaComponent(0.5) ?? Kit.cardBG : Kit.cardBG).setFill()
        path.fill()
        (isSelected ? accent.withAlphaComponent(0.8) : Kit.cardBorder).setStroke()
        path.lineWidth = isSelected ? 1.5 : 1
        path.stroke()
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .medium).applying(.init(paletteColors: [isSelected ? accent : .secondaryLabelColor]))) {
            img.draw(in: NSRect(x: 14, y: 12, width: img.size.width, height: img.size.height))
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: titleText, attributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
                                                          .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
            .draw(with: NSRect(x: 14, y: 36, width: bounds.width - 24, height: 34), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if let badge {
            NSAttributedString(string: badge, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.systemOrange])
                .draw(at: NSPoint(x: bounds.width - 12 - (badge as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 10, weight: .medium)]).width, y: 12))
        }
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onPick() } }
    override func accessibilityPerformPress() -> Bool { onPick(); return true }
}

/// Up to three file previews, fanned out (QuickLook thumbnails, loaded in the background).
final class ThumbStack: NSView {
    init(urls: [URL]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 64).isActive = true
        heightAnchor.constraint(equalToConstant: 56).isActive = true
        let list = urls.isEmpty ? [] : urls
        if list.isEmpty {
            let v = NSImageView(image: NSImage(systemSymbolName: "tray.and.arrow.down", accessibilityDescription: nil) ?? NSImage())
            v.symbolConfiguration = .init(pointSize: 30, weight: .light)
            v.contentTintColor = .secondaryLabelColor
            v.frame = NSRect(x: 8, y: 4, width: 48, height: 48)
            addSubview(v)
            return
        }
        for (i, u) in list.enumerated().reversed() {
            let v = NSImageView(image: NSWorkspace.shared.icon(forFile: u.path))
            v.imageScaling = .scaleProportionallyUpOrDown
            let off = CGFloat(i) * 6
            v.frame = NSRect(x: off, y: off / 2, width: 52 - off / 2, height: 52 - off / 2)
            v.wantsLayer = true
            v.layer?.shadowOpacity = 0.25
            v.layer?.shadowRadius = 3
            v.layer?.shadowOffset = .init(width: 0, height: -1)
            addSubview(v)
            let req = QLThumbnailGenerator.Request(fileAt: u, size: CGSize(width: 52, height: 52),
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
                guard let img = rep?.nsImage else { return }
                DispatchQueue.main.async { v.image = img }
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// Selectable row: icon, title, subtitle. Drawn manually for consistent alignment.
final class ActionRow: NSControl {
    private let fileAction: FileAction
    private let isSelected: Bool
    private let warning: String?
    private let onPick: @MainActor () -> Void
    private var hovering = false { didSet { needsDisplay = true } }

    init(action: FileAction, selected: Bool, warning: String?, onPick: @escaping @MainActor () -> Void) {
        self.fileAction = action
        self.isSelected = selected
        self.warning = warning
        self.onPick = onPick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 46).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(action.title)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9)
        if isSelected {
            NSColor.controlAccentColor.withAlphaComponent(0.18).setFill(); path.fill()
            NSColor.controlAccentColor.withAlphaComponent(0.7).setStroke(); path.lineWidth = 1.2; path.stroke()
        } else if hovering {
            Kit.cardBG.setFill(); path.fill()
        }
        if let img = NSImage(systemSymbolName: fileAction.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .regular)
                .applying(.init(paletteColors: [isSelected ? .controlAccentColor : .secondaryLabelColor]))) {
            let s = img.size
            img.draw(in: NSRect(x: 12 + (24 - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height))
        }
        NSAttributedString(string: fileAction.title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium),
                                                              .foregroundColor: NSColor.labelColor])
            .draw(at: NSPoint(x: 46, y: 6))
        let sub = warning.map { "\($0) · " + fileAction.subtitle } ?? fileAction.subtitle
        NSAttributedString(string: sub, attributes: [.font: NSFont.systemFont(ofSize: 11),
                                                     .foregroundColor: warning == nil ? NSColor.secondaryLabelColor : NSColor.systemOrange])
            .draw(at: NSPoint(x: 46, y: 25))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPick() }
    }
    override func accessibilityPerformPress() -> Bool { onPick(); return true }
}

/// Accepts files dragged from Finder.
final class DropView: NSView {
    var onDrop: (@MainActor ([URL]) -> Void)?
    private var highlighted = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { highlighted = true; return .copy }
    override func draggingExited(_ sender: NSDraggingInfo?) { highlighted = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlighted = false
        let urls = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                         options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else { return false }
        onDrop?(urls)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard highlighted else { return }
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 6), xRadius: 14, yRadius: 14)
        p.lineWidth = 2
        p.setLineDash([6, 4], count: 2, phase: 0)
        NSColor.controlAccentColor.setStroke()
        p.stroke()
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
