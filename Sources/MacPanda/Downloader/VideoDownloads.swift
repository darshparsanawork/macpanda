import AppKit

/// One download: a link, what it holds, the chosen quality, and where it stands.
@MainActor
final class VideoJob {
    enum State: Equatable {
        case reading                // asking the site what the link holds
        case queued
        case downloading(String)    // phase: "Downloading", "Downloading audio", "Merging", "Converting to MP3"
        case converting             // making 4K / VP9 / AV1 play everywhere (HEVC)
        case done(URL)
        case failed(VideoEngine.Problem)
        case cancelled

        var isActive: Bool {
            switch self { case .reading, .queued, .downloading, .converting: true; default: false }
        }
    }

    let id = UUID()
    let link: VideoLink
    var info: VideoInfo?
    var quality: QualityOption
    var state: State = .queued
    /// 0…1, or nil while unknown.
    var progress: Double?
    var speed: String?
    var eta: String?
    var cookiesFrom: String?
    var wholePlaylist = false
    let created = Date()
    fileprivate var task: Task<Void, Never>?

    init(link: VideoLink, info: VideoInfo?, quality: QualityOption) {
        self.link = link; self.info = info; self.quality = quality
    }

    var title: String { info?.title ?? link.kindLabel }
    var fileURL: URL? { if case .done(let u) = state { return u }; return nil }
}

/// The download queue: a few at a time, newest on top, and a short history of finished ones.
@MainActor
final class VideoDownloads {
    static let shared = VideoDownloads()
    static let didChange = Notification.Name("MacPandaVideoJobsChanged")

    private(set) var jobs: [VideoJob] = []
    private var lastPost = Date.distantPast
    private var postPending = false

    var activeCount: Int { jobs.filter { $0.state.isActive }.count }

    // MARK: Adding

    @discardableResult
    func add(_ link: VideoLink, info: VideoInfo?, quality: QualityOption, cookiesFrom: String? = nil, wholePlaylist: Bool = false) -> VideoJob {
        let job = VideoJob(link: link, info: info, quality: quality)
        job.cookiesFrom = cookiesFrom ?? VideoDownloader.autoSignIn(for: link.platform)
        job.wholePlaylist = wholePlaylist
        job.state = info == nil ? .reading : .queued
        jobs.insert(job, at: 0)
        if jobs.count > 200 { jobs.removeLast(jobs.count - 200) }
        changed(force: true)
        pump()
        return job
    }

    func cancel(_ job: VideoJob) {
        job.task?.cancel()
        job.task = nil
        if job.state.isActive { job.state = .cancelled }
        changed(force: true)
        pump()
    }

    func retry(_ job: VideoJob, cookiesFrom: String? = nil) {
        guard !job.state.isActive else { return }
        if let c = cookiesFrom { job.cookiesFrom = c }
        job.state = job.info == nil ? .reading : .queued
        job.progress = nil
        changed(force: true)
        pump()
    }

    func remove(_ job: VideoJob) {
        cancel(job)
        jobs.removeAll { $0.id == job.id }
        changed(force: true)
    }

    func clearFinished() {
        jobs.removeAll { !$0.state.isActive }
        changed(force: true)
    }

    // MARK: Running

    private func pump() {
        let running = jobs.filter { $0.task != nil }.count
        let limit = max(1, min(4, Prefs.videoParallel))
        guard running < limit else { return }
        for job in jobs.reversed() where job.task == nil && (job.state == .queued || job.state == .reading) {
            job.task = Task { [weak self] in
                await self?.run(job)
                job.task = nil
                self?.changed(force: true)
                self?.pump()
            }
            if jobs.filter({ $0.task != nil }).count >= limit { break }
        }
    }

    private func run(_ job: VideoJob) async {
        // 1. Read the link if we don't know what it holds yet ("Download all" from several links).
        if job.info == nil || job.wholePlaylist && job.info?.isPlaylist != true {
            job.state = .reading
            changed(force: true)
            let target = job.wholePlaylist ? (job.link.playlistURL ?? job.link.url) : job.link.url
            switch await VideoEngine.probe(target, playlist: job.wholePlaylist, cookiesFrom: job.cookiesFrom) {
            case .success(let info): job.info = info
            case .failure(let p):
                if Task.isCancelled { return }
                if case .needsSignIn = p, job.cookiesFrom == nil, let b = VideoDownloader.autoSignIn(for: job.link.platform, evenIfAsk: false) {
                    job.cookiesFrom = b
                    return await run(job)
                }
                job.state = .failed(p); return
            }
            // Keep the quality you picked if it exists, else the closest one.
            if let info = job.info, !info.isPlaylist {
                job.quality = VideoQuality.preferred(VideoQuality.options(for: info), key: job.quality.key) ?? job.quality
            }
        }
        guard !Task.isCancelled, let info = job.info else { return }

        // 2. Download.
        let folder = VideoDownloader.folder
        let tools = VideoEngine.tools()
        var args = VideoEngine.baseArguments(tools, cookiesFrom: job.cookiesFrom) + VideoQuality.arguments(for: job.quality)
        let outTemplate: String
        if info.isPlaylist {
            args = args.filter { $0 != "--no-playlist" } + ["--yes-playlist"]
            let dir = folder.appendingPathComponent(VideoNames.unique(VideoNames.sanitize(info.title), ext: "", in: folder))
            outTemplate = dir.path + "/%(playlist_index)03d %(title).150B.%(ext)s"
        } else {
            let base = VideoNames.unique(VideoNames.base(for: info, platform: job.link.platform, quality: job.quality),
                                         ext: job.quality.isAudio ? (job.quality.kind == .audioMP3 ? "mp3" : "m4a") : "mp4", in: folder)
            outTemplate = folder.appendingPathComponent(base).path + ".%(ext)s"
        }
        args += ["--newline", "--progress",
                 "--progress-template", "download:MPDL %(progress.downloaded_bytes)s %(progress.total_bytes)s %(progress.total_bytes_estimate)s %(progress.speed)s %(progress.eta)s %(info.playlist_index)s",
                 "--progress-template", "postprocess:MPPP %(progress.postprocessor)s",
                 "--print", "after_move:MPFILE %(filepath)s",
                 "--xattrs", "--embed-metadata", "-o", outTemplate, "--",
                 (info.isPlaylist ? (job.link.playlistURL ?? job.link.url) : (info.webpageURL ?? job.link.url)).absoluteString]
        job.state = .downloading(job.quality.isAudio ? "Downloading audio" : "Downloading")
        job.progress = 0
        changed(force: true)

        let parts = job.quality.isAudio || info.formats.contains { $0.hasVideo && $0.hasAudio && $0.height == job.quality.height } ? 1 : 2
        let tracker = VideoProgress(parts: info.isPlaylist ? 1 : parts, playlistCount: info.playlistCount)
        let r = await VideoEngine.run(args, tools: tools) { line in
            Task { @MainActor [weak self] in
                guard let self, job.state.isActive else { return }
                if let u = tracker.feed(line) {
                    job.progress = u.progress ?? job.progress
                    job.speed = u.speed
                    job.eta = u.eta
                    if let phase = u.phase { job.state = .downloading(phase) }
                    self.changed()
                }
            }
        }
        if Task.isCancelled || job.state == .cancelled {
            VideoDownloader.cleanPartials(template: outTemplate)
            job.state = .cancelled; return
        }
        let files = (String(data: r.out, encoding: .utf8) ?? "").split(separator: "\n").compactMap { l -> URL? in
            l.hasPrefix("MPFILE ") ? URL(fileURLWithPath: String(l.dropFirst(7))) : nil
        }
        guard r.status == 0, var file = files.last, FileManager.default.fileExists(atPath: file.path) || info.isPlaylist else {
            VideoDownloader.cleanPartials(template: outTemplate)
            let p = VideoEngine.problem(from: r.err)
            if case .needsSignIn = p, job.cookiesFrom == nil, let b = VideoDownloader.autoSignIn(for: job.link.platform, evenIfAsk: false) {
                job.cookiesFrom = b
                return await run(job)
            }
            job.state = .failed(p)
            Log.event("video download failed (\(job.link.platform.rawValue)): \(r.err.suffix(300))")
            return
        }
        if info.isPlaylist { file = file.deletingLastPathComponent() }

        // 3. Make it play everywhere (YouTube 4K/1440p is VP9 or AV1 only).
        if !info.isPlaylist, job.quality.needsConversion, Prefs.videoConvertHEVC, let ff = tools.ffmpeg {
            job.state = .converting
            job.progress = 0
            changed(force: true)
            if let out = await VideoDownloader.convertToHEVC(file, ffmpeg: ff, duration: info.duration, onProgress: { p in
                Task { @MainActor in job.progress = p; self.changed() }
            }) { file = out }
            if Task.isCancelled { return }
        }

        job.progress = 1
        job.state = .done(file)
        Prefs.videoCount += 1
        Log.event("video downloaded (\(job.link.platform.rawValue), \(job.quality.key))")
        if Prefs.videoNotify, !LinkPopup.isShowing(job) {
            Toast.show("Downloaded", symbol: "arrow.down.circle.fill", detail: file.lastPathComponent + " · click to show", duration: 3.5) {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
        }
    }

    // MARK: Change notifications (progress lines arrive many times a second)

    func changed(force: Bool = false) {
        if force || Date().timeIntervalSince(lastPost) > 0.15 {
            lastPost = Date()
            postPending = false
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        } else if !postPending {
            postPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
                guard let self, self.postPending else { return }
                self.changed(force: true)
            }
        }
    }
}

/// Turns yt-dlp progress lines into one 0…1 progress for the whole job.
final class VideoProgress: @unchecked Sendable {
    struct Update { var progress: Double?; var speed: String?; var eta: String?; var phase: String? }
    private let parts: Int
    private let playlistCount: Int?
    private var part = 0
    private var lastFraction = 0.0

    init(parts: Int, playlistCount: Int? = nil) { self.parts = max(1, parts); self.playlistCount = playlistCount }

    func feed(_ line: String) -> Update? {
        if line.hasPrefix("MPPP ") {
            let pp = String(line.dropFirst(5))
            let phase = pp.contains("Merger") ? "Merging" : pp.contains("ExtractAudio") ? "Converting audio" : pp.contains("Metadata") ? "Finishing" : nil
            return phase.map { Update(progress: nil, speed: nil, eta: nil, phase: $0) }
        }
        guard line.hasPrefix("MPDL ") else { return nil }
        let f = line.dropFirst(5).split(separator: " ").map(String.init)
        guard f.count >= 5 else { return nil }
        let done = Double(f[0]) ?? 0
        let total = Double(f[1]) ?? Double(f[2]) ?? 0
        let frac = total > 0 ? min(1, done / total) : 0
        if frac + 0.2 < lastFraction, part < parts - 1 { part += 1 }   // the next stream (audio after video) started
        lastFraction = frac
        var overall: Double
        if let n = playlistCount, n > 0, f.count >= 6, let idx = Double(f[5]) {
            overall = ((idx - 1) + frac) / Double(n)
        } else if parts == 1 {
            overall = frac
        } else {
            // The video stream is most of the bytes.
            overall = part == 0 ? frac * 0.88 : 0.88 + frac * 0.12
        }
        let speed = Double(f[3]).map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) + "/s" }
        let eta = Int(f[4]).flatMap { $0 > 0 ? Self.time($0) : nil }
        let phase = parts > 1 ? (part == 0 ? "Downloading video" : "Downloading audio") : nil
        return Update(progress: overall, speed: speed, eta: eta, phase: phase)
    }

    static func time(_ s: Int) -> String {
        s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
