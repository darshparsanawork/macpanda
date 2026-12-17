import AppKit

/// Dashboard → Video Downloader.
extension DashboardPages {
    static func videos() -> NSView {
        var views: [NSView] = [moduleHeader(.videos)]
        guard Modules.isEnabled(.videos) else {
            views.append(Kit.wrapping("Video Downloader is off. Switch it on above: copy a YouTube, Instagram, TikTok, X, Facebook or Vimeo link and a small popup offers to download it, with the quality you want and a clean file name.", size: 13, width: 640))
            return page(views)
        }

        // Start
        let top = Card()
        top.add(Kit.hstack([
            Kit.symbol("arrow.down.circle.fill", size: 24, color: ModuleID.videos.tint),
            Kit.vstack([Kit.label("\(Prefs.videoCount) downloaded", size: 15, weight: .semibold),
                        Kit.label("Copy a video link anywhere and the popup appears top-right. It never takes focus.", size: 11.5, color: .secondaryLabelColor)], spacing: 2),
            Kit.spacer(),
            Kit.button("Open Downloads", symbol: "list.bullet", prominent: true) { DownloadsWindow.shared.show() },
        ], spacing: 12))
        views.append(top)

        // Engine
        let engine = Card(title: "Downloader", subtitle: "MacPanda uses yt-dlp (open source, 1,800+ sites) with ffmpeg. Everything runs on this Mac.")
        let t = VideoEngine.tools()
        let status = Kit.label(t.ytdlp == nil ? "Not set up" : "Checking version…", size: 12, color: .secondaryLabelColor)
        let source = t.managed ? "MacPanda's own copy · updates itself daily" : t.ytdlp.map { "Using \($0.replacingOccurrences(of: NSHomeDirectory(), with: "~"))" } ?? "Not installed"
        let setupTitle = t.ytdlp == nil ? "Set Up" : (t.managed ? "Update Now" : "Use Auto-Updating Copy")
        let setup = Kit.button(setupTitle, symbol: "arrow.triangle.2.circlepath") {
            status.stringValue = "Working…"
            Task {
                let err: String?
                if VideoEngine.tools().managed { err = await VideoEngine.updateIfDue(force: true).flatMap { $0.lowercased().contains("error") ? $0 : nil } }
                else { err = await VideoEngine.installManaged() }
                let v = await VideoEngine.version() ?? ""
                status.stringValue = err.map { "⚠︎ \($0)" } ?? "Ready · \(v)"
            }
        }
        engine.add(SettingRow("yt-dlp", detail: source, symbol: "shippingbox", control: Kit.hstack([status, setup], spacing: 8)))
        Task { if t.ytdlp != nil { let v = await VideoEngine.version() ?? "?"; status.stringValue = "Version " + v } }
        engine.add(SettingRow("ffmpeg", detail: t.ffmpeg.map { "For HD (joins video + audio) and MP3 · \($0.replacingOccurrences(of: NSHomeDirectory(), with: "~"))" }
                                ?? "Needed for HD and MP3. Install with Homebrew: brew install ffmpeg",
                              symbol: "film.stack", control: Kit.label(t.ffmpeg == nil ? "Missing" : "✓", size: 12, weight: .medium,
                                                                         color: t.ffmpeg == nil ? .systemOrange : .systemGreen)))
        engine.add(SettingRow("JavaScript runtime", detail: t.jsRuntime.map { "YouTube needs one · \($0.name) at \($0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))" }
                                ?? "YouTube now needs Deno or Node 22+. Install with: brew install deno",
                              symbol: "curlybraces", control: Kit.label(t.jsRuntime == nil ? "Missing" : "✓", size: 12, weight: .medium,
                                                                         color: t.jsRuntime == nil ? .systemOrange : .systemGreen)))
        views.append(engine)

        // Platforms
        let plats = Card(title: "Pop up when I copy a link from", subtitle: "Switch a site off to copy its links quietly. You can still paste any link into Downloads.")
        for p in VideoPlatform.allCases where p != .other {
            plats.add(SettingRow(p.name, detail: platformDetail(p), symbol: p.symbol, control: Kit.toggle(VideoDownloader.popsUp(for: p)) { on in
                var q = Prefs.videoQuietPlatforms
                if on { q.remove(p.rawValue) } else { q.insert(p.rawValue) }
                Prefs.videoQuietPlatforms = q
            }))
        }
        views.append(plats)

        // Defaults
        let opts = Card(title: "Downloads")
        let qualities: [(String, String)] = [("Best available", "best"), ("4K (2160p)", "2160"), ("1440p", "1440"), ("1080p", "1080"), ("720p", "720"), ("480p", "480"), ("Audio only (MP3)", "mp3")]
        opts.add(SettingRow("Preselected quality", detail: "Picked in the popup; a video that doesn't have it gets the next best. The popup remembers your last choice.",
                            symbol: "slider.horizontal.3",
                            control: Kit.popup(qualities.map(\.0), selected: qualities.firstIndex { $0.1 == Prefs.videoQuality } ?? 3) { Prefs.videoQuality = qualities[$0].1 }))
        let folderLabel = Kit.label(VideoDownloader.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), size: 12, color: .secondaryLabelColor)
        opts.add(SettingRow("Save to", detail: "File names come from the title and channel, e.g. \"How Rockets Work — Veritasium (1080p).mp4\"", symbol: "folder",
                            control: Kit.hstack([folderLabel, Kit.button("Change…") {
                                let p = NSOpenPanel()
                                p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
                                p.directoryURL = VideoDownloader.folder
                                if p.runModal() == .OK, let u = p.url { Prefs.videoFolder = u.path; folderLabel.stringValue = u.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }
                            }], spacing: 8)))
        opts.add(SettingRow("Make 4K and 1440p play everywhere", detail: "YouTube only offers those as VP9/AV1, which QuickTime, Photos and iPhone can't play. MacPanda converts them to HEVC with the Mac's media engine.",
                            symbol: "play.rectangle.on.rectangle", control: Kit.toggle(Prefs.videoConvertHEVC) { Prefs.videoConvertHEVC = $0 }))
        let browsers = VideoDownloader.signInBrowsers
        let signChoices = [("Ask each time", "ask")] + browsers.map { ("Always use \($0.name)", $0.id) } + [("Never", "never")]
        opts.add(SettingRow("Videos that need a sign-in", detail: "Many Instagram reels and some X, Facebook and age-restricted YouTube videos. yt-dlp reads the sign-in from your browser on this Mac; MacPanda never sees or stores it.",
                            symbol: "person.crop.circle.badge.checkmark",
                            control: Kit.popup(signChoices.map(\.0), selected: signChoices.firstIndex { $0.1 == Prefs.videoSignIn } ?? 0) { Prefs.videoSignIn = signChoices[$0].1 }))
        opts.add(SettingRow("Downloads at the same time", detail: "More than 2 rarely makes it faster", symbol: "square.stack",
                            control: Kit.popup(["1", "2", "3", "4"], selected: max(0, min(3, Prefs.videoParallel - 1))) { Prefs.videoParallel = $0 + 1 }))
        opts.add(SettingRow("Popup stays for", detail: "It also stays while your pointer is on it", symbol: "timer",
                            control: Kit.popup(["8 seconds", "12 seconds", "20 seconds", "30 seconds"], selected: [8, 12, 20, 30].firstIndex(of: Prefs.videoPopupSeconds) ?? 1) {
                                Prefs.videoPopupSeconds = [8, 12, 20, 30][$0]
                            }))
        opts.add(SettingRow("Notify when a download finishes", detail: "Click the notice to show the file", symbol: "bell",
                            control: Kit.toggle(Prefs.videoNotify) { Prefs.videoNotify = $0 }))
        views.append(opts)

        views.append(Kit.wrapping("Download only videos you have the right to keep, such as your own uploads or videos the creator allows. Some sites' terms forbid downloading.", size: 11, color: .tertiaryLabelColor, width: 640))
        return page(views)
    }

    private static func platformDetail(_ p: VideoPlatform) -> String {
        switch p {
        case .youtube: "Videos, Shorts, live replays and playlists"
        case .instagram: "Reels, posts and stories (most need your sign-in)"
        case .tiktok: "Videos and photo slideshows"
        case .x: "Posts with video"
        case .facebook: "Videos, reels and fb.watch links"
        case .reddit: "Posts with video (with sound)"
        case .vimeo: "Public videos"
        case .threads: "Posts with video"
        case .linkedin: "Posts with video"
        case .pinterest: "Video pins"
        case .twitch: "Clips and past broadcasts"
        case .dailymotion: "Videos"
        case .soundcloud: "Tracks, saved as audio"
        case .other: ""
        }
    }
}
