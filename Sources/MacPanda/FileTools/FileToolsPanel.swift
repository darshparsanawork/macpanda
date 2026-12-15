import AppKit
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

    func open(_ urls: [URL]) {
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
        FileToolsPanel.show(urls)
    }

    /// Runs one action straight away (Finder quick actions): toast while working,
    /// then Finder comes forward with the results selected.
    func quickRun(_ actionID: String, _ urls: [URL]) {
        Log.event("quick action \(actionID): \(urls.count) item(s)")
        guard Modules.isEnabled(.fileTools) else { open(urls); return }
        guard let action = FileAction.all.first(where: { $0.id == actionID }) else { return }
        let usable = urls.filter { action.kinds.contains(FileKind.of($0)) }
        guard !usable.isEmpty else {
            Toast.show("\(action.title) works on \(actionID == "png" ? "images" : "images and PDFs")", symbol: "exclamationmark.triangle", duration: 2.5)
            return
        }
        let what = actionID == "png" ? "Converting to PNG" : "Compressing under \(FileJobs.fmt(Prefs.compressTargetKB * 1000))"
        Toast.show("\(what)… (\(usable.count) file\(usable.count == 1 ? "" : "s"))", symbol: "hourglass", duration: 60)
        let t0 = Date()
        Task {
            do {
                let out = try await FileJobs.run(action, inputs: usable, options: JobOptions()) { _, _ in }
                let secs = String(format: "%.1f", Date().timeIntervalSince(t0))
                NSWorkspace.shared.activateFileViewerSelecting(out.outputs)
                let title = out.outputs.count == 1 ? "✓ \(out.outputs[0].lastPathComponent)" : "✓ \(out.outputs.count) files"
                Toast.show("\(title) · \(secs) s", symbol: "checkmark.circle.fill",
                           detail: out.notes.prefix(3).joined(separator: "\n").nilIfEmpty, duration: 4)
                Log.event("quick action \(actionID) done in \(secs) s: \(out.notes.joined(separator: " | "))")
            } catch {
                Toast.show("\(action.title) failed", symbol: "xmark.octagon", detail: error.localizedDescription, duration: 5)
            }
        }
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

@MainActor
final class FileToolsPanel: NSWindowController, NSWindowDelegate {
    private static var panels: [FileToolsPanel] = []

    static func show(_ urls: [URL]) {
        // Reuse an idle panel if one is open; otherwise make a new one.
        if let idle = panels.first(where: { !$0.isRunning }) {
            idle.setInputs(urls.isEmpty ? idle.inputs : urls)
            idle.present()
            return
        }
        let p = FileToolsPanel(inputs: urls)
        panels.append(p)
        p.present()
    }

    static func closeAll() { panels.forEach { $0.window?.close() } }

    private(set) var inputs: [URL] = []
    private var actions: [FileAction] = []
    private var selected: FileAction?
    private var options = JobOptions()
    private var runTask: Task<Void, Never>?
    private var isRunning: Bool { runTask != nil }
    private var lastOutputs: [URL] = []

    private let content = DropView()
    private let header = NSStackView()
    private let actionList = NSStackView()
    private let optionsBox = NSStackView()
    private let progress = NSProgressIndicator()
    private let status = NSTextField(wrappingLabelWithString: "")
    private var runButton: NSButton!
    private var revealButton: NSButton!
    private var closeButton: NSButton!
    private var observer: NSObjectProtocol?

    private init(inputs: [URL]) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "File Tools"
        window.titlebarAppearsTransparent = true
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
        if SelfTest.isRunning { window.setFrameOrigin(NSPoint(x: -30000, y: -30000)); window.orderBack(nil); return }
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        runTask?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        Self.panels.removeAll { $0 === self }
        DispatchQueue.main.async { Memory.relieve() }
    }

    // MARK: Layout

    private func buildUI() {
        guard let window else { return }
        content.onDrop = { [weak self] urls in self?.setInputs((self?.inputs ?? []) + urls) }

        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 12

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
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            actionList.leadingAnchor.constraint(equalTo: listDoc.leadingAnchor),
            actionList.trailingAnchor.constraint(equalTo: listDoc.trailingAnchor),
            actionList.topAnchor.constraint(equalTo: listDoc.topAnchor),
            actionList.bottomAnchor.constraint(equalTo: listDoc.bottomAnchor),
            listDoc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])

        optionsBox.orientation = .vertical
        optionsBox.alignment = .leading
        optionsBox.spacing = 8

        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.isHidden = true
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 4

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
        let footer = Kit.hstack([status, Kit.spacer(), revealButton, closeButton, runButton], spacing: 8)

        let stack = Kit.vstack([header, Kit.separator(), Kit.label("Choose an action", size: 12, weight: .semibold, color: .secondaryLabelColor),
                                scroll, optionsBox, progress, footer], spacing: 12)
        stack.edgeInsets = NSEdgeInsets(top: 40, left: 20, bottom: 18, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        window.contentView = content
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 240),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            progress.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            content.widthAnchor.constraint(equalToConstant: 560),
            content.heightAnchor.constraint(greaterThanOrEqualToConstant: 600),
        ])
        for v in [stack.arrangedSubviews[1]] { v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true }
    }

    private func setInputs(_ urls: [URL]) {
        var seen = Set<String>()
        let previous = inputs
        inputs = urls.filter { seen.insert($0.standardizedFileURL.path).inserted }
        if previous != inputs { selected = nil }   // fresh files → fresh default (PNG for photos)
        lastOutputs = []
        revealButton.isHidden = true
        progress.isHidden = true
        rebuildHeader()
        rebuildActions()
    }

    private func rebuildHeader() {
        header.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let icon = NSImageView(image: inputs.first.map { NSWorkspace.shared.icon(forFile: $0.path) }
                               ?? NSImage(systemSymbolName: "tray.and.arrow.down", accessibilityDescription: nil)!)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 44).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let title: String
        let detail: String
        if inputs.isEmpty {
            title = "Drop files or folders here"
            detail = "Or right-click files in Finder → Quick Actions / Services → Convert & Split with MacPanda"
        } else {
            title = inputs.count == 1 ? inputs[0].lastPathComponent : "\(inputs.count) items"
            let kinds = Array(Set(inputs.map { FileKind.of($0).label })).sorted().joined(separator: ", ")
            let total = inputs.reduce(Int64(0)) { $0 + Self.size(of: $1) }
            detail = "\(kinds) · \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"
        }
        let titleLabel = Kit.label(title, size: 15, weight: .semibold)
        let detailLabel = Kit.wrapping(detail, size: 12, width: 360)
        let text = Kit.vstack([titleLabel, detailLabel], spacing: 3)
        let add = Kit.button("Add…", symbol: "plus") { [weak self] in self?.addFiles() }
        header.addArrangedSubview(icon)
        header.addArrangedSubview(text)
        header.addArrangedSubview(Kit.spacer())
        header.addArrangedSubview(add)
    }

    private static func size(of url: URL) -> Int64 {
        if FileKind.of(url) == .folder {
            var total: Int64 = 0
            if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
                for case let f as URL in e { total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            }
            return total
        }
        return (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func rebuildActions() {
        actionList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        actions = FileAction.available(for: inputs)
        if selected.map({ s in !actions.contains { $0.id == s.id } }) ?? true {
            selected = FileAction.defaultAction(for: inputs, among: actions)
        }
        if inputs.isEmpty {
            actionList.addArrangedSubview(Kit.wrapping("Drag files onto this window, or click Add…", size: 13))
        } else if actions.isEmpty {
            actionList.addArrangedSubview(Kit.wrapping("No actions for this combination of files yet. Try selecting files of one type.", size: 13))
        }
        for group in FileAction.Group.allCases {
            let items = actions.filter { $0.group == group }
            guard !items.isEmpty else { continue }
            let h = Kit.label(group.rawValue.uppercased(), size: 10.5, weight: .semibold, color: .tertiaryLabelColor)
            actionList.addArrangedSubview(h)
            actionList.setCustomSpacing(6, after: h)
            for a in items {
                let row = ActionRow(action: a, selected: a.id == selected?.id,
                                    warning: a.needsFFmpeg && !FFmpeg.isAvailable ? "Needs ffmpeg" : nil) { [weak self] in
                    self?.selected = a
                    self?.rebuildActions()
                }
                actionList.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: actionList.widthAnchor).isActive = true
            }
            if let last = actionList.arrangedSubviews.last { actionList.setCustomSpacing(14, after: last) }
        }
        rebuildOptions()
    }

    private func rebuildOptions() {
        optionsBox.arrangedSubviews.forEach { $0.removeFromSuperview() }
        runButton.isEnabled = selected != nil && !inputs.isEmpty && !isRunning
        guard let a = selected else { return }
        if a.needsFFmpeg && !FFmpeg.isAvailable {
            runButton.isEnabled = false
            let install = Kit.button(FileTools.shared.installingFFmpeg ? "Installing ffmpeg…" : "Install ffmpeg (free)",
                                     symbol: "arrow.down.circle", prominent: true) { FileTools.shared.installFFmpeg() }
            install.isEnabled = !FileTools.shared.installingFFmpeg
            optionsBox.addArrangedSubview(Kit.hstack([Kit.wrapping("\(a.title) uses ffmpeg, the free open-source media engine. MacPanda installs it with Homebrew in one click.", size: 12, width: 300), Kit.spacer(), install]))
            return
        }
        for opt in a.options {
            switch opt {
            case .sizeMB:
                optionsBox.addArrangedSubview(Kit.hstack([Kit.label("Max size per part"), Kit.number(options.sizeMB) { [weak self] in self?.options.sizeMB = $0 }, Kit.label("MB", color: .secondaryLabelColor)]))
            case .sizeOrRows:
                let mode = Kit.popup(["By size", a.id == "csvsplit" ? "By rows" : "By lines"], selected: options.splitByRows ? 1 : 0) { [weak self] i in
                    self?.options.splitByRows = i == 1
                    self?.rebuildOptions()
                }
                let field: NSView = options.splitByRows
                    ? Kit.hstack([Kit.number(Double(options.rows), width: 90) { [weak self] in self?.options.rows = Int($0) },
                                  Kit.label(a.id == "csvsplit" ? "rows per file (+ header)" : "lines per file", color: .secondaryLabelColor)])
                    : Kit.hstack([Kit.number(options.sizeMB) { [weak self] in self?.options.sizeMB = $0 }, Kit.label("MB per file", color: .secondaryLabelColor)])
                optionsBox.addArrangedSubview(Kit.hstack([Kit.label("Split"), mode, field]))
            case .pages:
                optionsBox.addArrangedSubview(Kit.hstack([Kit.label("Pages per file"), Kit.number(Double(options.pages)) { [weak self] in self?.options.pages = Int($0) }]))
            case .mp3Quality:
                optionsBox.addArrangedSubview(Kit.hstack([Kit.label("Quality"),
                    Kit.popup(["Highest (~245 kbps)", "Standard (~190 kbps)", "Small (~130 kbps)"], selected: options.mp3Quality) { [weak self] in self?.options.mp3Quality = $0 }]))
            case .targetSize:
                let presets = CompressPreset.all
                let idx = presets.firstIndex { $0.kb == options.targetKB }
                let popup = Kit.popup(presets.map(\.label) + ["Custom…"], selected: idx ?? presets.count) { [weak self] i in
                    guard let self else { return }
                    if i < presets.count { self.options.targetKB = presets[i].kb } else if idx != nil { self.options.targetKB = 300 }
                    self.rebuildOptions()
                }
                var row: [NSView] = [Kit.label("Make each file under"), popup]
                if idx == nil {
                    row += [Kit.number(Double(options.targetKB), width: 70) { [weak self] in self?.options.targetKB = max(20, Int($0)) },
                            Kit.label("KB", color: .secondaryLabelColor)]
                }
                optionsBox.addArrangedSubview(Kit.hstack(row))
            case .compressFormat:
                guard inputs.contains(where: { FileKind.of($0) == .image }) else { continue }
                optionsBox.addArrangedSubview(Kit.hstack([Kit.label("Images as"),
                    Kit.popup(["JPEG — smallest, accepted by every portal", "Keep original format (PNG shrinks by resizing)"],
                              selected: options.keepFormat ? 1 : 0) { [weak self] in self?.options.keepFormat = $0 == 1 }]))
            case .maxImage:
                optionsBox.addArrangedSubview(Kit.hstack([Kit.label("Longest side"), Kit.number(Double(options.maxImage)) { [weak self] in self?.options.maxImage = Int($0) }, Kit.label("px", color: .secondaryLabelColor)]))
            }
        }
        let dest = Prefs.fileOutputFolder.map { "Results go to \($0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))" }
            ?? "Results are saved next to the originals"
        optionsBox.addArrangedSubview(Kit.label(dest, size: 11, color: .tertiaryLabelColor))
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
        }
    }

    // MARK: Run

    private func start() {
        guard let action = selected, !inputs.isEmpty, !isRunning else { return }
        options.remember()
        let inputs = self.inputs
        let opts = options
        let itemCount = action.together ? 1 : inputs.count
        let t0 = Date()
        progress.isHidden = false
        progress.doubleValue = 0
        revealButton.isHidden = true
        runButton.isEnabled = false
        closeButton.title = "Cancel"
        status.textColor = .secondaryLabelColor
        status.stringValue = "\(action.title)…"
        Log.event("file tools: \(action.id) on \(inputs.count) item(s)")

        runTask = Task { [weak self] in
            do {
                let outcome = try await FileJobs.run(action, inputs: inputs, options: opts) { index, fraction in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            self.progress.doubleValue = (Double(index) + min(max(fraction, 0), 1)) / Double(itemCount)
                            if !action.together, itemCount > 1 {
                                self.status.stringValue = "\(action.title): \(inputs[index].lastPathComponent) (\(index + 1)/\(itemCount))"
                            }
                        }
                    }
                }
                guard let self else { return }
                let secs = Date().timeIntervalSince(t0)
                self.finish(ok: true, message: "✓ Done in \(String(format: "%.1f", secs)) s — \(outcome.outputs.count) file\(outcome.outputs.count == 1 ? "" : "s") created"
                            + (outcome.notes.isEmpty ? "" : "\n" + outcome.notes.joined(separator: "\n")), outputs: outcome.outputs)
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
        Memory.relieve()
    }

    // Test hook
    func runForTesting(_ id: String, options o: JobOptions) async -> (Bool, String, [URL]) {
        guard let a = actions.first(where: { $0.id == id }) else { return (false, "not offered", []) }
        do {
            let out = try await FileJobs.run(a, inputs: inputs, options: o) { _, _ in }
            return (true, out.notes.joined(separator: " "), out.outputs)
        } catch { return (false, error.localizedDescription, []) }
    }

    var offeredActionIDs: [String] { actions.map(\.id) }
    var selectedActionID: String? { selected?.id }
    static func testPanel(_ urls: [URL]) -> FileToolsPanel { let p = FileToolsPanel(inputs: urls); panels.append(p); return p }
    var windowForTesting: NSWindow? { window }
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
