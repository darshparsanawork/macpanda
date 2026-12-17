import AppKit

/// All downloads: paste a link from any site, watch progress, open or show finished files.
@MainActor
final class DownloadsWindow: NSObject, NSWindowDelegate {
    static let shared = DownloadsWindow()

    private var window: NSWindow?
    private let list = NSStackView()
    private var rows: [UUID: DownloadRow] = [:]
    private var observer: NSObjectProtocol?
    private let empty = Kit.label("Copy a video link from YouTube, Instagram, TikTok, X… and a popup offers to download it.\nOr paste any link above.",
                                  size: 12.5, color: .secondaryLabelColor)
    private let folderLabel = Kit.label("", size: 11.5, color: .secondaryLabelColor)
    private var field: NSTextField!

    func show() {
        if window == nil { build() }
        refresh()
        updateFolder()
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(field)
    }

    var isOpen: Bool { window?.isVisible == true }
    var rowCountForTesting: Int { rows.count }

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 520), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "Downloads"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 480, height: 320)
        w.delegate = self
        let root = NSView()
        w.contentView = root

        field = Kit.text("", placeholder: "Paste a video link (YouTube, Instagram, TikTok, X, Vimeo… any site)", width: 400) { _ in }
        field.target = self
        field.action = #selector(submit)
        let go = Kit.button("Download", symbol: "arrow.down.circle.fill", prominent: true) { [weak self] in self?.submit() }
        let pasteButton = Kit.button("", symbol: "doc.on.clipboard") { [weak self] in
            guard let self, let s = NSPasteboard.general.string(forType: .string) else { return }
            self.field.stringValue = s; self.submit()
        }
        pasteButton.toolTip = "Download the link on the clipboard"
        let top = Kit.hstack([field, pasteButton, go], spacing: 8)
        let change = Kit.button("Change…", symbol: nil) { [weak self] in self?.chooseFolder() }
        change.controlSize = .small
        let clear = Kit.button("Clear Finished", symbol: nil) { VideoDownloads.shared.clearFinished() }
        clear.controlSize = .small
        let settings = Kit.button("Settings", symbol: "gearshape") { Dashboard.show(.videos) }
        settings.controlSize = .small
        let second = Kit.hstack([Kit.symbol("folder", size: 11, color: .secondaryLabelColor), folderLabel, change, Kit.spacer(), clear, settings], spacing: 6)

        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 0
        list.translatesAutoresizingMaskIntoConstraints = false
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(list)
        let scroll = NSScrollView()
        scroll.documentView = doc
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        empty.alignment = .center
        empty.maximumNumberOfLines = 3
        for v in [top, second, scroll, empty] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            top.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            second.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 8),
            second.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            second.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: second.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            list.topAnchor.constraint(equalTo: doc.topAnchor),
            list.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            empty.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -40),
        ])
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        window = w
        observer = NotificationCenter.default.addObserver(forName: VideoDownloads.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    @objc private func submit() {
        let s = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        if VideoDownloader.shared.offer(s) { field.stringValue = "" } else { NSSound.beep() }
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.directoryURL = VideoDownloader.folder
        p.prompt = "Save Videos Here"
        guard p.runModal() == .OK, let u = p.url else { return }
        Prefs.videoFolder = u.path
        updateFolder()
    }

    private func updateFolder() {
        folderLabel.stringValue = "Saving to " + VideoDownloader.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    func refresh() {
        guard window != nil else { return }
        let jobs = VideoDownloads.shared.jobs
        let ids = Set(jobs.map(\.id))
        for (id, row) in rows where !ids.contains(id) { row.removeFromSuperview(); rows[id] = nil }
        for (i, job) in jobs.enumerated() {
            let row = rows[job.id] ?? DownloadRow(job: job)
            if rows[job.id] == nil {
                rows[job.id] = row
                list.insertArrangedSubview(row, at: min(i, list.arrangedSubviews.count))
                row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
            }
            row.update()
        }
        empty.isHidden = !jobs.isEmpty
    }

    func windowWillClose(_ notification: Notification) {}
}


/// One download in the list.
@MainActor
final class DownloadRow: NSView {
    let job: VideoJob
    private let thumb: ThumbView
    private let title = Kit.label("", size: 13, weight: .semibold)
    private let status = Kit.label("", size: 11.5, color: .secondaryLabelColor)
    private let bar = NSProgressIndicator()
    private let buttons = NSStackView()
    private var lastState: VideoJob.State?
    private var thumbLoaded = false

    init(job: VideoJob) {
        self.job = job
        thumb = ThumbView(vertical: false)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        thumb.removeConstraints(thumb.constraints)
        thumb.widthAnchor.constraint(equalToConstant: 80).isActive = true
        thumb.heightAnchor.constraint(equalToConstant: 45).isActive = true
        title.lineBreakMode = .byTruncatingTail
        status.lineBreakMode = .byTruncatingTail
        bar.style = .bar
        bar.isIndeterminate = false
        bar.minValue = 0; bar.maxValue = 1
        bar.controlSize = .small
        buttons.orientation = .horizontal
        buttons.spacing = 4
        let text = Kit.vstack([title, status, bar], spacing: 3)
        for v in [thumb, text, buttons] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        let sep = NSBox(); sep.boxType = .separator; sep.translatesAutoresizingMaskIntoConstraints = false; addSubview(sep)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 66),
            thumb.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            thumb.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.leadingAnchor.constraint(equalTo: thumb.trailingAnchor, constant: 12),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -10),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            buttons.centerYAnchor.constraint(equalTo: centerYAnchor),
            bar.widthAnchor.constraint(equalToConstant: 260),
            title.widthAnchor.constraint(lessThanOrEqualToConstant: 330),
            status.widthAnchor.constraint(lessThanOrEqualToConstant: 330),
            sep.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            sep.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            sep.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func update() {
        title.stringValue = job.title
        if !thumbLoaded, let t = job.info?.thumbnail {
            thumbLoaded = true
            Task { thumb.image = await VideoDownloader.thumbnail(t) }
        }
        bar.doubleValue = job.progress ?? 0
        bar.isHidden = !job.state.isActive
        var s: [String] = [job.link.platform.shortName, job.quality.label]
        switch job.state {
        case .reading: s.append("Reading the link…")
        case .queued: s.append("Waiting")
        case .downloading(let phase):
            s.append(phase + (job.progress.map { " \(Int($0 * 100))%" } ?? ""))
            if let sp = job.speed { s.append(sp) }
            if let e = job.eta { s.append(e + " left") }
        case .converting: s.append("Making it play everywhere \(Int((job.progress ?? 0) * 100))%")
        case .done(let u):
            let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
            s.append("✓ " + (size ?? "Saved"))
        case .failed(let p): s.append("⚠︎ " + p.message)
        case .cancelled: s.append("Cancelled")
        }
        status.stringValue = s.joined(separator: " · ")
        guard lastState != job.state else { return }
        lastState = job.state
        buttons.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func add(_ t: String, _ sym: String, _ a: @escaping @MainActor () -> Void) {
            let b = Kit.button(t, symbol: sym, action: a)
            b.controlSize = .small
            buttons.addArrangedSubview(b)
        }
        let job = self.job
        switch job.state {
        case .reading, .queued, .downloading, .converting:
            add("", "xmark.circle") { VideoDownloads.shared.cancel(job) }
        case .done(let u):
            add("Open", "play.circle") { NSWorkspace.shared.open(u) }
            add("", "magnifyingglass") { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        case .failed(let p):
            if case .needsSignIn = p {
                for b in VideoDownloader.signInBrowsers.prefix(2) { add("Use \(b.name)", "person.crop.circle") { VideoDownloads.shared.retry(job, cookiesFrom: b.id) } }
            } else {
                add("Retry", "arrow.clockwise") { VideoDownloads.shared.retry(job) }
            }
            add("", "trash") { VideoDownloads.shared.remove(job) }
        case .cancelled:
            add("Retry", "arrow.clockwise") { VideoDownloads.shared.retry(job) }
            add("", "trash") { VideoDownloads.shared.remove(job) }
        }
    }
}
