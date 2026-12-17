import AppKit

/// The card that appears when you copy a video link: thumbnail, title, quality, Download.
/// It never takes focus from the app you're in, waits while your pointer is on it, and turns into
/// a progress card once you click Download ("✓ Saved · Show in Finder" at the end).
@MainActor
final class LinkPopup {
    private static var live: [LinkPopup] = []
    static let width: CGFloat = 392

    static func show(_ links: [VideoLink], manual: Bool = false) {
        // The same link already on screen: just bring it forward.
        if let existing = live.first(where: { $0.links == links }) { existing.restartTimer(); return }
        // An unused popup for an earlier link is replaced; ones that are downloading stay.
        for p in live where p.jobs.isEmpty { p.close(animated: false) }
        let p = LinkPopup(links: links, manual: manual)
        live.append(p)
        p.start()
    }

    static func showForTesting(_ link: VideoLink, info: VideoInfo) {
        let p = LinkPopup(links: [link], manual: false)
        live.append(p)
        p.info = info
        p.options = VideoQuality.options(for: info)
        p.chosen = p.options.firstIndex(of: VideoQuality.preferred(p.options, key: Prefs.videoQuality) ?? p.options[0]) ?? 0
        p.renderReady()
        p.present()
    }

    static func isShowing(_ job: VideoJob) -> Bool { live.contains { $0.jobs.contains { $0 === job } } }
    static var countForTesting: Int { live.count }
    static var summaryForTesting: String { live.map { $0.summary }.joined(separator: " | ") }
    static func closeAll() { for p in live { p.close(animated: false) } }

    // MARK: Instance

    let links: [VideoLink]
    private let manual: Bool
    private let panel: NSPanel
    private let root = HoverView()
    private let stack = NSStackView()
    private var info: VideoInfo?
    private var options: [QualityOption] = []
    private var chosen = 0
    private(set) var jobs: [VideoJob] = []
    private var timer: Timer?
    private var hovering = false
    private var observer: NSObjectProtocol?
    private var probeTask: Task<Void, Never>?
    private var wholePlaylist = false
    private var cookies: String?
    private var summary = ""

    private init(links: [VideoLink], manual: Bool) {
        self.links = links
        self.manual = manual
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 120),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.appearance = NSAppearance(named: .vibrantDark)

        let fx = NSVisualEffectView()
        fx.material = .hudWindow
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 16
        fx.layer?.masksToBounds = true
        panel.contentView = fx
        root.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(root)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: fx.topAnchor), root.bottomAnchor.constraint(equalTo: fx.bottomAnchor),
            root.leadingAnchor.constraint(equalTo: fx.leadingAnchor), root.trailingAnchor.constraint(equalTo: fx.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            root.widthAnchor.constraint(equalToConstant: Self.width),
        ])
        root.onHover = { [weak self] inside in
            self?.hovering = inside
            if !inside { self?.restartTimer() }
        }
        observer = NotificationCenter.default.addObserver(forName: VideoDownloads.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.jobsChanged() }
        }
    }

    private func start() {
        if links.count > 1 { renderMany(); present(); return }
        let link = links[0]
        if link.platform.alwaysVideo || manual {
            renderLoading()
            present()
        }
        probeTask = Task { [weak self] in
            guard let self else { return }
            let r = await VideoEngine.probe(link.url, cookiesFrom: self.cookies ?? VideoDownloader.autoSignIn(for: link.platform))
            guard !Task.isCancelled else { return }
            switch r {
            case .success(let info) where info.hasVideo || info.isPlaylist || link.platform.isAudio:
                self.info = info
                self.options = VideoQuality.options(for: info)
                self.chosen = self.options.firstIndex(of: VideoQuality.preferred(self.options, key: link.platform.isAudio ? "mp3" : Prefs.videoQuality) ?? self.options[0]) ?? 0
                self.renderReady()
                if !self.panel.isVisible { self.present() }
            case .success, .failure(.noVideo):
                // A post without a video: quietly nothing (or say so if you asked).
                if self.panel.isVisible { self.renderProblem(.noVideo) } else { self.close(animated: false) }
            case .failure(let p):
                if !self.panel.isVisible && !link.platform.alwaysVideo, case .unavailable = p { self.close(animated: false); return }
                self.renderProblem(p)
                if !self.panel.isVisible { self.present() }
            }
        }
    }

    // MARK: Layout

    private func header(_ title: String, symbol: String, tint: NSColor) -> NSView {
        let badge = Kit.symbol(symbol, size: 12, weight: .semibold, color: tint)
        let t = Kit.label(title.uppercased(), size: 10.5, weight: .semibold, color: NSColor.white.withAlphaComponent(0.6))
        let close = Kit.button("", symbol: "xmark") { [weak self] in self?.close(animated: true) }
        close.isBordered = false
        close.contentTintColor = NSColor.white.withAlphaComponent(0.55)
        close.toolTip = "Close (downloads keep going)"
        let row = Kit.hstack([badge, t, Kit.spacer(), close], spacing: 6)
        row.widthAnchor.constraint(equalToConstant: Self.width - 28).isActive = true
        return row
    }

    private func titleBlock(title: String, subtitle: String, thumb: URL?, vertical: Bool) -> NSView {
        let image = ThumbView(vertical: vertical)
        if let thumb { Task { image.image = await VideoDownloader.thumbnail(thumb) } }
        let t = Kit.label(title, size: 13.5, weight: .semibold, color: .white)
        t.maximumNumberOfLines = 2
        t.lineBreakMode = .byTruncatingTail
        t.cell?.wraps = true
        t.preferredMaxLayoutWidth = Self.width - 28 - image.widthValue - 12
        t.widthAnchor.constraint(equalToConstant: Self.width - 28 - image.widthValue - 12).isActive = true
        let s = Kit.label(subtitle, size: 11.5, color: NSColor.white.withAlphaComponent(0.65))
        s.lineBreakMode = .byTruncatingTail
        s.widthAnchor.constraint(lessThanOrEqualToConstant: Self.width - 28 - image.widthValue - 12).isActive = true
        return Kit.hstack([image, Kit.vstack([t, s], spacing: 3)], spacing: 12, align: .top)
    }

    private func reset(_ views: [NSView]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        views.forEach { stack.addArrangedSubview($0) }
        root.layoutSubtreeIfNeeded()
        resize()
    }

    private func renderLoading() {
        let link = links[0]
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        summary = "loading \(link.kindLabel)"
        reset([header(link.kindLabel, symbol: link.platform.symbol, tint: link.platform.tint),
               Kit.hstack([spinner, Kit.label("Reading the link…", size: 12.5, color: NSColor.white.withAlphaComponent(0.8))], spacing: 8)])
    }

    private func renderReady() {
        guard let info else { return }
        let link = links[0]
        var sub: [String] = []
        if let u = info.uploader { sub.append(u) }
        if let d = info.duration, d > 0 { sub.append(VideoProgress.time(Int(d))) }
        if info.isPlaylist { sub.append("\(info.playlistCount ?? 0) videos") }
        if info.isLive { sub.append("LIVE") }
        let vertical = link.kind == .reel || link.kind == .short || link.platform == .tiktok
        var views: [NSView] = [header(link.kindLabel, symbol: link.platform.symbol, tint: link.platform.tint),
                               titleBlock(title: info.title, subtitle: sub.joined(separator: " · "), thumb: info.thumbnail, vertical: vertical)]

        // Playlist: this video or all of it
        if link.playlistURL != nil && !info.isPlaylist {
            let seg = NSSegmentedControl(labels: ["This video", "Whole playlist"], trackingMode: .selectOne, target: nil, action: nil)
            seg.selectedSegment = wholePlaylist ? 1 : 0
            seg.controlSize = .small
            let h = PopupHandler { [weak self] i in self?.wholePlaylist = i == 1 }
            seg.target = h; seg.action = #selector(PopupHandler.fire(_:))
            objc_setAssociatedObject(seg, "h", h, .OBJC_ASSOCIATION_RETAIN)
            views.append(seg)
        }

        let popup = NSPopUpButton()
        popup.controlSize = .regular
        for o in options {
            popup.addItem(withTitle: o.detail.isEmpty ? o.label : "\(o.label)  ·  \(o.detail)")
            popup.lastItem?.toolTip = o.needsConversion ? "Converted to HEVC after downloading so it plays in QuickTime, Photos and on iPhone" : nil
        }
        popup.selectItem(at: chosen)
        let ph = PopupHandler { [weak self] i in self?.chosen = i; self?.restartTimer() }
        popup.target = ph; popup.action = #selector(PopupHandler.firePopup(_:))
        objc_setAssociatedObject(popup, "h", ph, .OBJC_ASSOCIATION_RETAIN)
        popup.widthAnchor.constraint(equalToConstant: 178).isActive = true

        let download = Kit.button("Download", symbol: "arrow.down.circle.fill", prominent: true) { [weak self] in self?.download() }
        download.keyEquivalent = "\r"
        download.setContentCompressionResistancePriority(.required, for: .horizontal)
        var row: [NSView] = [popup, Kit.spacer(), download]
        if !(options.indices.contains(chosen) && options[chosen].isAudio) && !link.platform.isAudio {
            let mp3 = Kit.button("MP3", symbol: "music.note") { [weak self] in
                guard let self, let i = self.options.firstIndex(where: { $0.kind == .audioMP3 }) else { return }
                self.chosen = i; self.download()
            }
            mp3.toolTip = "Just the audio, as MP3"
            mp3.setContentCompressionResistancePriority(.required, for: .horizontal)
            row.insert(mp3, at: 2)
        }
        let r = Kit.hstack(row, spacing: 8)
        r.widthAnchor.constraint(equalToConstant: Self.width - 28).isActive = true
        views.append(r)
        if !manual && Prefs.videoShowHint {
            let hint = Kit.label("Saves to \(VideoDownloader.folder.lastPathComponent) · stop pop-ups for \(link.platform.shortName) in 🐼 Settings", size: 10.5,
                                 color: NSColor.white.withAlphaComponent(0.45))
            views.append(hint)
        }
        summary = "ready \(info.title) [\(options.map(\.key).joined(separator: ","))] chosen=\(options[chosen].key)"
        reset(views)
        restartTimer()
    }

    private func renderProblem(_ p: VideoEngine.Problem) {
        let link = links[0]
        var views: [NSView] = [header(link.kindLabel, symbol: link.platform.symbol, tint: link.platform.tint)]
        if let info { views.append(titleBlock(title: info.title, subtitle: info.uploader ?? "", thumb: info.thumbnail, vertical: false)) }
        let msg = Kit.label(p.message, size: 12.5, color: .white)
        msg.maximumNumberOfLines = 3
        msg.cell?.wraps = true
        msg.preferredMaxLayoutWidth = Self.width - 28
        views.append(Kit.hstack([Kit.symbol("exclamationmark.triangle.fill", size: 13, color: .systemYellow), msg], spacing: 8, align: .top))
        switch p {
        case .notInstalled:
            views.append(Kit.hstack([Kit.button("Set Up Downloader", symbol: "arrow.down.app", prominent: true) { [weak self] in
                self?.setUpEngine()
            }, Kit.label("~35 MB, one time", size: 11, color: NSColor.white.withAlphaComponent(0.55))], spacing: 8))
        case .needsSignIn:
            let browsers = VideoDownloader.signInBrowsers
            if Prefs.videoSignIn != "never", !browsers.isEmpty {
                views.append(Kit.label("Use the sign-in from a browser where you're logged in:", size: 11.5, color: NSColor.white.withAlphaComponent(0.7)))
                views.append(Kit.hstack(browsers.prefix(4).map { b in
                    Kit.button(b.name, symbol: "person.crop.circle.badge.checkmark") { [weak self] in self?.retry(cookies: b.id) }
                }, spacing: 6))
            }
        case .failed:
            views.append(Kit.hstack([Kit.button("Try Again", symbol: "arrow.clockwise") { [weak self] in self?.retry(cookies: self?.cookies) },
                                     Kit.button("Update Downloader", symbol: "arrow.triangle.2.circlepath") { [weak self] in self?.updateEngine() }], spacing: 6))
        default: break
        }
        summary = "problem \(p.message)"
        reset(views)
        restartTimer(seconds: 9)
    }

    private func renderMany() {
        var views: [NSView] = [header("\(links.count) video links copied", symbol: "square.stack.3d.down.right", tint: .systemPink)]
        for l in links.prefix(5) {
            let t = Kit.label(l.url.absoluteString.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "www.", with: ""),
                              size: 11.5, color: NSColor.white.withAlphaComponent(0.8))
            t.lineBreakMode = .byTruncatingMiddle
            t.widthAnchor.constraint(lessThanOrEqualToConstant: Self.width - 60).isActive = true
            views.append(Kit.hstack([Kit.symbol(l.platform.symbol, size: 11, color: l.platform.tint), t], spacing: 6))
        }
        if links.count > 5 { views.append(Kit.label("+ \(links.count - 5) more", size: 11, color: NSColor.white.withAlphaComponent(0.5))) }
        let choices: [(String, String)] = [("Best quality", "best"), ("1080p", "1080"), ("720p", "720"), ("480p", "480"), ("Audio only (MP3)", "mp3")]
        var sel = choices.firstIndex { $0.1 == Prefs.videoQuality } ?? 0
        let popup = Kit.popup(choices.map(\.0), selected: sel) { sel = $0 }
        let go = Kit.button("Download All", symbol: "arrow.down.circle.fill", prominent: true) { [weak self] in
            guard let self else { return }
            let key = choices[sel].1
            let q: QualityOption = key == "mp3" ? .audioMP3 : QualityOption(kind: .video(height: Int(key)), label: choices[sel].0, detail: "", needsConversion: false)
            self.jobs = self.links.map { VideoDownloads.shared.add($0, info: nil, quality: q) }
            self.renderProgress()
        }
        let r = Kit.hstack([popup, Kit.spacer(), go], spacing: 8)
        r.widthAnchor.constraint(equalToConstant: Self.width - 28).isActive = true
        views.append(r)
        summary = "many \(links.count)"
        reset(views)
        restartTimer()
    }

    // MARK: Progress

    private var bar: ThinBar?
    private var status: NSTextField?
    private var cancelButton: NSButton?

    private func renderProgress() {
        timer?.invalidate()
        let link = links[0]
        var views: [NSView] = [header(jobs.count > 1 ? "Downloading \(jobs.count) videos" : link.kindLabel, symbol: "arrow.down.circle", tint: .systemGreen)]
        if jobs.count == 1, let info = jobs[0].info {
            views.append(titleBlock(title: info.title, subtitle: jobs[0].quality.label, thumb: info.thumbnail,
                                    vertical: link.kind == .reel || link.kind == .short || link.platform == .tiktok))
        }
        let b = ThinBar()
        b.tint = .systemGreen
        b.widthAnchor.constraint(equalToConstant: Self.width - 28).isActive = true
        let s = Kit.label("Starting…", size: 11.5, color: NSColor.white.withAlphaComponent(0.75))
        s.lineBreakMode = .byTruncatingTail
        s.widthAnchor.constraint(lessThanOrEqualToConstant: Self.width - 120).isActive = true
        let c = Kit.button("Cancel", symbol: "xmark.circle") { [weak self] in
            guard let self else { return }
            self.jobs.forEach { VideoDownloads.shared.cancel($0) }
        }
        bar = b; status = s; cancelButton = c
        let row = Kit.hstack([s, Kit.spacer(), c], spacing: 8)
        row.widthAnchor.constraint(equalToConstant: Self.width - 28).isActive = true
        views += [b, row]
        reset(views)
        jobsChanged()
    }

    private func jobsChanged() {
        guard !jobs.isEmpty, let bar, let status else { return }
        let active = jobs.filter { $0.state.isActive }
        let done = jobs.filter { $0.fileURL != nil }
        let failed = jobs.compactMap { j -> VideoEngine.Problem? in if case .failed(let p) = j.state { return p }; return nil }
        bar.value = jobs.map { j in j.fileURL != nil ? 1 : (j.progress ?? 0) }.reduce(0, +) / Double(jobs.count)
        if active.isEmpty {
            finish(done: done, failed: failed)
            return
        }
        if jobs.count == 1 {
            let j = jobs[0]
            var parts: [String] = []
            switch j.state {
            case .reading: parts.append("Reading the link…")
            case .queued: parts.append("Waiting for another download")
            case .downloading(let phase): parts.append(phase + (j.progress.map { " \(Int($0 * 100))%" } ?? ""))
            case .converting: parts.append("Making it play everywhere \(Int((j.progress ?? 0) * 100))%")
            default: break
            }
            if let sp = j.speed, case .downloading = j.state { parts.append(sp) }
            if let e = j.eta, case .downloading = j.state { parts.append(e + " left") }
            status.stringValue = parts.joined(separator: " · ")
        } else {
            status.stringValue = "\(done.count) of \(jobs.count) done" + (failed.isEmpty ? "" : " · \(failed.count) failed")
        }
        summary = "progress \(status.stringValue)"
    }

    private func finish(done: [VideoJob], failed: [VideoEngine.Problem]) {
        guard cancelButton != nil else { return }
        cancelButton = nil
        let cancelled = jobs.allSatisfy { $0.state == .cancelled }
        if cancelled { close(animated: true); return }
        var views: [NSView] = []
        if let first = done.first?.fileURL {
            let title = done.count > 1 ? "\(done.count) videos saved" : "Saved"
            let name = Kit.label(done.count > 1 ? first.deletingLastPathComponent().lastPathComponent : first.lastPathComponent, size: 12, color: .white)
            name.lineBreakMode = .byTruncatingMiddle
            name.widthAnchor.constraint(lessThanOrEqualToConstant: Self.width - 60).isActive = true
            views.append(header(title, symbol: "checkmark.circle.fill", tint: .systemGreen))
            views.append(name)
            let files = done.compactMap(\.fileURL)
            var row: [NSView] = [Kit.button("Show in Finder", symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting(files) }]
            if done.count == 1 { row.append(Kit.button("Open", symbol: "play.circle") { NSWorkspace.shared.open(first) }) }
            row.append(Kit.button("Copy", symbol: "doc.on.doc") {
                PasteboardMonitor.shared.write(objects: files as [NSURL])
                Toast.show("File copied: paste it in WhatsApp, Mail, Finder…", symbol: "doc.on.clipboard", duration: 1.6)
            })
            views.append(Kit.hstack(row, spacing: 6))
            summary = "done \(first.lastPathComponent)"
        }
        if let p = failed.first {
            if done.isEmpty { renderProblem(p); retryJobs = jobs.filter { if case .failed = $0.state { return true }; return false }; return }
            views.append(Kit.label("\(failed.count) couldn't be downloaded: \(p.message)", size: 11, color: .systemYellow))
        }
        reset(views)
        restartTimer(seconds: 6)
    }

    // MARK: Actions

    private var retryJobs: [VideoJob] = []

    private func download() {
        guard let info, options.indices.contains(chosen) else { return }
        let link = links[0]
        let job = VideoDownloads.shared.add(link, info: wholePlaylist ? nil : info, quality: options[chosen], cookiesFrom: cookies,
                                            wholePlaylist: wholePlaylist)
        if !options[chosen].isAudio && !link.platform.isAudio { Prefs.videoQuality = options[chosen].key }
        jobs = [job]
        renderProgress()
    }

    private func retry(cookies: String?) {
        self.cookies = cookies
        if !retryJobs.isEmpty {
            jobs = retryJobs
            retryJobs.forEach { VideoDownloads.shared.retry($0, cookiesFrom: cookies) }
            retryJobs = []
            renderProgress()
            return
        }
        jobs = []
        probeTask?.cancel()
        start()
    }

    private func setUpEngine() {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning; spinner.controlSize = .small; spinner.startAnimation(nil)
        reset([header("Setting up the downloader", symbol: "arrow.down.app", tint: .systemBlue),
               Kit.hstack([spinner, Kit.label("Downloading yt-dlp from GitHub and checking it…", size: 12, color: .white)], spacing: 8)])
        timer?.invalidate()
        Task {
            if let err = await VideoEngine.installManaged() { renderProblem(.failed("Setup failed: \(err)")) }
            else { start() }
        }
    }

    private func updateEngine() {
        Task {
            if VideoEngine.tools().managed { _ = await VideoEngine.updateIfDue(force: true) }
            else if let err = await VideoEngine.installManaged() { renderProblem(.failed("Update failed: \(err)")); return }
            retry(cookies: cookies)
        }
    }

    // MARK: Window

    private func present() {
        resize()
        place()
        panel.orderFrontRegardless()
        Motion.popIn(panel, rise: 12, duration: 0.22)
    }

    private func resize() {
        let h = stack.fittingSize.height + 24
        var f = panel.frame
        let top = f.maxY
        f.size = NSSize(width: Self.width, height: h)
        f.origin.y = top - h
        panel.setFrame(f, display: true, animate: panel.isVisible)
        if !panel.isVisible { place() }
    }

    private func place() {
        if SelfTest.isRunning { panel.setFrameOrigin(NSPoint(x: -30000, y: -30000)); return }
        let screen = NSScreen.underMouse.visibleFrame
        let index = Self.live.firstIndex { $0 === self } ?? 0
        let above = Self.live.prefix(index).reduce(CGFloat(0)) { $0 + $1.panel.frame.height + 10 }
        panel.setFrameOrigin(NSPoint(x: screen.maxX - Self.width - 14, y: screen.maxY - 10 - above - panel.frame.height))
    }

    private func restartTimer(seconds: Double? = nil) {
        timer?.invalidate()
        guard cancelButton == nil else { return }   // stays while downloading
        let s = seconds ?? Double(Prefs.videoPopupSeconds)
        timer = Timer.scheduledTimer(withTimeInterval: s, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.hovering { self.restartTimer(seconds: 3) } else { self.close(animated: true) }
            }
        }
    }

    func close(animated: Bool) {
        timer?.invalidate()
        probeTask?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        Self.live.removeAll { $0 === self }
        if animated { Motion.fadeOut(panel) { [panel] in panel.orderOut(nil) } } else { panel.orderOut(nil) }
    }

    var viewForDemo: NSView? { panel.contentView }
    static var firstForDemo: LinkPopup? { live.first }
}

/// Notices the pointer entering/leaving (to keep the popup open while you look at it).
final class HoverView: NSView {
    var onHover: ((Bool) -> Void)?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

/// Rounded thumbnail that fills its box (wide videos 16:9, reels/shorts 9:16).
final class ThumbView: NSView {
    let widthValue: CGFloat
    var image: NSImage? { didSet { layer?.contents = image } }
    init(vertical: Bool) {
        widthValue = vertical ? 54 : 128
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.contentsGravity = .resizeAspectFill
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: widthValue).isActive = true
        heightAnchor.constraint(equalToConstant: vertical ? 96 : 72).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class PopupHandler: NSObject {
    let f: (Int) -> Void
    init(_ f: @escaping (Int) -> Void) { self.f = f }
    @objc func fire(_ s: NSSegmentedControl) { f(s.selectedSegment) }
    @objc func firePopup(_ p: NSPopUpButton) { f(p.indexOfSelectedItem) }
}
