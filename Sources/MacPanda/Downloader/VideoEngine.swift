import AppKit
import CryptoKit

/// What a link holds, as yt-dlp reports it (`yt-dlp -J`).
struct VideoInfo {
    struct Format {
        let id: String
        let ext: String
        let height: Int?
        let fps: Double?
        let vcodec: String?
        let acodec: String?
        let size: Int64?        // exact or approximate bytes
        let tbr: Double?        // kbit/s
        var hasVideo: Bool { vcodec != nil && vcodec != "none" }
        var hasAudio: Bool { acodec != nil && acodec != "none" }
        /// H.264 / HEVC: plays in QuickTime, Photos, iPhone, WhatsApp, PowerPoint…
        var playsEverywhere: Bool { guard let v = vcodec?.lowercased() else { return false }; return v.hasPrefix("avc") || v.hasPrefix("h264") || v.hasPrefix("hvc") || v.hasPrefix("hev") }
    }

    var id: String
    var title: String
    var uploader: String?
    var duration: Double?
    var thumbnail: URL?
    var webpageURL: URL?
    var extractor: String
    var description: String?
    var formats: [Format]
    var isLive: Bool
    /// For playlists: how many entries and their titles.
    var playlistCount: Int?
    var playlistTitles: [String] = []

    var isPlaylist: Bool { playlistCount != nil }
    var hasVideo: Bool { formats.contains { $0.hasVideo } || formats.isEmpty && !isPlaylist }

    static func parse(_ data: Data) -> VideoInfo? {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func str(_ k: String) -> String? { (j[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let formats: [Format] = (j["formats"] as? [[String: Any]] ?? []).compactMap { f in
            guard let id = f["format_id"] as? String else { return nil }
            let proto = (f["protocol"] as? String) ?? ""
            if proto.contains("mhtml") { return nil }   // storyboards
            let size = (f["filesize"] as? NSNumber)?.int64Value ?? (f["filesize_approx"] as? NSNumber)?.int64Value
            return Format(id: id, ext: f["ext"] as? String ?? "", height: (f["height"] as? NSNumber)?.intValue,
                          fps: (f["fps"] as? NSNumber)?.doubleValue, vcodec: f["vcodec"] as? String, acodec: f["acodec"] as? String,
                          size: size, tbr: (f["tbr"] as? NSNumber)?.doubleValue)
        }
        let type = str("_type")
        let entries = j["entries"] as? [[String: Any]]
        var info = VideoInfo(id: str("id") ?? "", title: str("title") ?? str("fulltitle") ?? "Video", uploader: str("uploader") ?? str("channel") ?? str("uploader_id"),
                             duration: (j["duration"] as? NSNumber)?.doubleValue,
                             thumbnail: str("thumbnail").flatMap(URL.init(string:)) ?? ((j["thumbnails"] as? [[String: Any]])?.last?["url"] as? String).flatMap(URL.init(string:)),
                             webpageURL: str("webpage_url").flatMap(URL.init(string:)), extractor: str("extractor_key") ?? str("extractor") ?? "",
                             description: str("description"), formats: formats, isLive: (j["is_live"] as? Bool) ?? false)
        if type == "playlist" || entries != nil {
            info.playlistCount = (j["playlist_count"] as? NSNumber)?.intValue ?? entries?.count ?? 0
            info.playlistTitles = (entries ?? []).prefix(200).compactMap { $0["title"] as? String }
            // A "playlist" of one (Instagram/X posts with a single video): treat as that video.
            if let e = entries, e.count == 1, let one = try? JSONSerialization.data(withJSONObject: e[0]), var single = parse(one) {
                if single.title == "Video" || single.title.isEmpty { single.title = info.title }
                return single
            }
        }
        return info
    }
}

/// A choice in the popup: "1080p · 84 MB", "Audio (MP3)".
struct QualityOption: Equatable {
    enum Kind: Equatable { case video(height: Int?), audioMP3, audioM4A }
    let kind: Kind
    let label: String
    let detail: String
    /// The best format at this height isn't H.264 (e.g. YouTube 4K is VP9/AV1).
    let needsConversion: Bool

    static let audioMP3 = QualityOption(kind: .audioMP3, label: "Audio only (MP3)", detail: "", needsConversion: false)

    var isAudio: Bool { if case .video = kind { return false }; return true }
    var height: Int? { if case .video(let h) = kind { return h }; return nil }
    /// Short id for prefs and tests: "best", "1080", "mp3", "m4a".
    var key: String {
        switch kind {
        case .video(let h): h.map(String.init) ?? "best"
        case .audioMP3: "mp3"
        case .audioM4A: "m4a"
        }
    }
}

enum VideoQuality {
    /// The options a video offers, best first, with estimated sizes.
    static func options(for info: VideoInfo) -> [QualityOption] {
        let videos = info.formats.filter(\.hasVideo)
        let audios = info.formats.filter { $0.hasAudio && !$0.hasVideo }
        let bestAudio = audios.max { ($0.tbr ?? 0) < ($1.tbr ?? 0) }
        func size(_ f: VideoInfo.Format?) -> Int64? {
            guard let f else { return nil }
            if let s = f.size { return s }
            if let t = f.tbr, let d = info.duration { return Int64(t * 1000 / 8 * d) }
            return nil
        }
        var heights = Array(Set(videos.compactMap(\.height))).filter { $0 >= 144 }.sorted(by: >)
        // Keep the useful steps only.
        let ladder = [4320, 2160, 1440, 1080, 720, 480, 360]
        heights = heights.filter { h in ladder.contains(h) || !heights.contains { ladder.contains($0) && abs($0 - h) < 60 && $0 != h } }
        var out: [QualityOption] = []
        let maxCompat = videos.filter(\.playsEverywhere).compactMap(\.height).max() ?? 0
        for h in heights.prefix(6) {
            let atH = videos.filter { $0.height == h }
            let pick = atH.filter(\.playsEverywhere).max { ($0.tbr ?? 0) < ($1.tbr ?? 0) } ?? atH.max { ($0.tbr ?? 0) < ($1.tbr ?? 0) }
            let total = [size(pick), pick?.hasAudio == true ? 0 : size(bestAudio)].compactMap { $0 }.reduce(0, +)
            let fps = (pick?.fps ?? 0) >= 48 ? " \(Int(pick!.fps!.rounded()))fps" : ""
            let name = h >= 2160 ? "\(h / 540 == 8 ? "8K" : "4K")" : h == 1440 ? "1440p (2K)" : "\(h)p"
            out.append(QualityOption(kind: .video(height: h), label: name + fps, detail: total > 0 ? approx(total) : "",
                                     needsConversion: h > maxCompat && maxCompat > 0))
        }
        if out.isEmpty, !videos.isEmpty || info.formats.isEmpty {
            out.append(QualityOption(kind: .video(height: nil), label: "Best quality", detail: "", needsConversion: false))
        }
        let audioSize = size(bestAudio).map(approx) ?? ""
        out.append(QualityOption(kind: .audioMP3, label: "Audio only (MP3)", detail: audioSize, needsConversion: false))
        out.append(QualityOption(kind: .audioM4A, label: "Audio only (M4A)", detail: audioSize, needsConversion: false))
        return out
    }

    /// The option to preselect: your default quality, else the best one that isn't above it.
    static func preferred(_ options: [QualityOption], key: String) -> QualityOption? {
        if let exact = options.first(where: { $0.key == key }) { return exact }
        if let cap = Int(key) { return options.first { ($0.height ?? 0) <= cap && !$0.isAudio } ?? options.first }
        return options.first
    }

    static func approx(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file).replacingOccurrences(of: "Zero KB", with: "")
    }

    /// yt-dlp arguments for a choice. Video prefers H.264 + AAC in MP4 so it plays everywhere.
    static func arguments(for q: QualityOption) -> [String] {
        switch q.kind {
        case .audioMP3:
            return ["-f", "ba/b", "-x", "--audio-format", "mp3", "--audio-quality", "0", "--embed-thumbnail"]
        case .audioM4A:
            return ["-f", "ba[acodec^=mp4a]/ba/b", "-x", "--audio-format", "m4a"]
        case .video(let h):
            let cap = h.map { "[height<=\($0)]" } ?? ""
            let f = [
                "bv*\(cap)[vcodec^=avc1]+ba[acodec^=mp4a]",
                "bv*\(cap)[vcodec^=avc1]+ba",
                "bv*\(cap)+ba[acodec^=mp4a]",
                "bv*\(cap)+ba",
                "b\(cap)",
                "bv*+ba/b",
            ].joined(separator: "/")
            // Prefer the chosen height, then H.264 at that height, then higher bitrate.
            return ["-f", f, "-S", "res\(h.map { ":\($0)" } ?? ""),vcodec:h264,acodec:aac,br", "--merge-output-format", "mp4", "--remux-video", "mp4"]
        }
    }
}

/// Smart file names: "How Rockets Work — Veritasium (1080p).mp4", "Reel by @nasa — Moon landing.mp4".
enum VideoNames {
    static func base(for info: VideoInfo, platform: VideoPlatform, quality: QualityOption) -> String {
        var title = info.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let generic = title.isEmpty || title.range(of: #"^(video|reel|post|untitled|instagram|tiktok)( by .*)?$"#, options: [.regularExpression, .caseInsensitive]) != nil
            || title.allSatisfy { $0.isNumber || $0 == "_" || $0 == "-" } || title.hasPrefix("Video by ")
        // Instagram/TikTok/X titles are often "Video by user" or the whole caption: use the caption's first line.
        if generic || [.instagram, .tiktok, .x, .threads, .facebook].contains(platform), let caption = captionTitle(info.description) {
            title = caption
        } else if generic {
            title = "\(platform.shortName) \(info.id)"
        }
        var name = title
        if let u = info.uploader?.trimmingCharacters(in: .whitespaces), !u.isEmpty, !name.localizedCaseInsensitiveContains(u) {
            name += " — " + ([.instagram, .tiktok, .x, .threads].contains(platform) && !u.contains(" ") ? "@" + u.trimmingCharacters(in: CharacterSet(charactersIn: "@")) : u)
        }
        if let h = quality.height, !quality.isAudio { name += " (\(h >= 2160 ? "4K" : "\(h)p"))" }
        return sanitize(name)
    }

    /// First meaningful line of a caption: no hashtags, mentions-only lines or links; ≤ 70 characters.
    static func captionTitle(_ s: String?) -> String? {
        guard let s else { return nil }
        for line in s.components(separatedBy: .newlines) {
            var t = line.replacingOccurrences(of: #"(#\w+|https?://\S+)"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            if t.count < 3 || t.allSatisfy({ !$0.isLetter }) { continue }
            if t.count > 70 {
                let cut = t.prefix(70)
                t = String(cut[..<(cut.lastIndex(of: " ") ?? cut.endIndex)]) + "…"
            }
            return t
        }
        return nil
    }

    /// Safe on every disk and in every app: no / : or control characters, no leading dots, ≤ 180 chars.
    static func sanitize(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "/", with: "∕").replacingOccurrences(of: ":", with: " -")
            .replacingOccurrences(of: #"[\x00-\x1F\x7F"\\|?*<>]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        if t.isEmpty { t = "Video" }
        if t.count > 180 { t = String(t.prefix(180)).trimmingCharacters(in: .whitespaces) }
        return t
    }

    /// A name not used yet in `folder` (adds " 2", " 3"… if needed).
    static func unique(_ base: String, ext: String, in folder: URL) -> String {
        let fm = FileManager.default
        func taken(_ b: String) -> Bool {
            ["mp4", "mp3", "m4a", "mkv", "webm", "mov", ext].contains { fm.fileExists(atPath: folder.appendingPathComponent("\(b).\($0)").path) }
        }
        if !taken(base) { return base }
        for i in 2...999 where !taken("\(base) \(i)") { return "\(base) \(i)" }
        return base + " " + UUID().uuidString.prefix(6)
    }
}

/// Finds and runs yt-dlp (plus ffmpeg and a JavaScript runtime, which YouTube now requires).
enum VideoEngine {
    struct Tools {
        var ytdlp: String?
        var ffmpeg: String?
        var jsRuntime: (name: String, path: String)?
        var managed: Bool
    }

    static var binDir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacPanda/bin")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static var managedYTDLP: URL { binDir.appendingPathComponent("yt-dlp") }

    static func tools() -> Tools {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        func firstExec(_ paths: [String]) -> String? { paths.first { fm.isExecutableFile(atPath: $0) } }
        let managed = fm.isExecutableFile(atPath: managedYTDLP.path)
        let y = managed ? managedYTDLP.path : firstExec(["/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp", "\(home)/.local/bin/yt-dlp", "/opt/local/bin/yt-dlp"])
        let ff = firstExec([binDir.appendingPathComponent("ffmpeg").path, "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/opt/local/bin/ffmpeg"])
        var js: (String, String)?
        if let d = firstExec(["/opt/homebrew/bin/deno", "\(home)/.deno/bin/deno", "/usr/local/bin/deno", binDir.appendingPathComponent("deno").path]) { js = ("deno", d) }
        else if let n = firstExec(["/opt/homebrew/bin/node", "/usr/local/bin/node", "\(home)/.local/bin/node", "\(home)/.volta/bin/node"]) { js = ("node", n) }
        return Tools(ytdlp: y, ffmpeg: ff, jsRuntime: js, managed: managed)
    }

    /// Arguments every run gets: no user config (so nothing unexpected), tools located explicitly
    /// (MacPanda runs without your shell's PATH), retries for flaky networks, faster fragments.
    static func baseArguments(_ t: Tools, cookiesFrom browser: String?) -> [String] {
        var a = ["--ignore-config", "--no-color", "--socket-timeout", "20", "--retries", "5", "--fragment-retries", "10",
                 "--concurrent-fragments", "4", "--no-mtime", "--no-playlist"]
        if let ff = t.ffmpeg { a += ["--ffmpeg-location", (ff as NSString).deletingLastPathComponent] }
        if let js = t.jsRuntime { a += ["--js-runtimes", "\(js.name):\(js.path)"] }
        if let b = browser { a += ["--cookies-from-browser", b] }
        return a
    }

    /// Runs yt-dlp and returns (stdout, stderr, status). Cancels the process if the task is cancelled.
    static func run(_ args: [String], tools t: Tools, onLine: (@Sendable (String) -> Void)? = nil) async -> (out: Data, err: String, status: Int32) {
        guard let y = t.ytdlp else { return (Data(), "yt-dlp isn't installed", -1) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: y)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["PYTHONUNBUFFERED"] = "1"
        env["LC_ALL"] = "en_US.UTF-8"
        p.environment = env
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        p.standardInput = FileHandle.nullDevice
        let box = RunBox()
        outPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            box.appendOut(d)
            if let onLine { for l in (String(data: d, encoding: .utf8) ?? "").split(separator: "\n") { onLine(String(l)) } }
        }
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            let s = String(data: d, encoding: .utf8) ?? ""
            box.appendErr(s)
            if let onLine { for l in s.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) { onLine(String(l)) } }
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<(out: Data, err: String, status: Int32), Never>) in
                p.terminationHandler = { proc in
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    let rest = outPipe.fileHandleForReading.readDataToEndOfFile()
                    box.appendOut(rest)
                    box.appendErr(String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
                    c.resume(returning: (box.out, box.err, proc.terminationStatus))
                }
                do { try p.run(); box.process = p } catch { c.resume(returning: (Data(), error.localizedDescription, -1)) }
            }
        } onCancel: {
            box.terminate()
        }
    }

    final class RunBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _out = Data(), _err = ""
        var process: Process? {
            get { lock.lock(); defer { lock.unlock() }; return _p }
            set { lock.lock(); _p = newValue; lock.unlock() }
        }
        private var _p: Process?
        var out: Data { lock.lock(); defer { lock.unlock() }; return _out }
        var err: String { lock.lock(); defer { lock.unlock() }; return _err }
        func appendOut(_ d: Data) { lock.lock(); _out.append(d); lock.unlock() }
        func appendErr(_ s: String) { lock.lock(); _err += s; if _err.count > 200_000 { _err = String(_err.suffix(100_000)) }; lock.unlock() }
        func terminate() {
            guard let p = process, p.isRunning else { return }
            // yt-dlp runs ffmpeg as a child: stop it too, or it keeps writing the file.
            let k = Process()
            k.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            k.arguments = ["-TERM", "-P", "\(p.processIdentifier)"]
            try? k.run(); k.waitUntilExit()
            p.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        }
    }

    // MARK: Reading a link

    enum Problem: Error, Equatable {
        case notInstalled
        case needsSignIn(String)
        case unavailable(String)
        case noVideo
        case failed(String)

        var message: String {
            switch self {
            case .notInstalled: "The downloader (yt-dlp) isn't set up yet"
            case .needsSignIn(let m), .unavailable(let m), .failed(let m): m
            case .noVideo: "No video in this post"
            }
        }
    }

    /// Turns yt-dlp's error output into one plain sentence (and whether signing in would help).
    static func problem(from err: String) -> Problem {
        let lines = err.split(separator: "\n").map(String.init)
        let e = (lines.last { $0.hasPrefix("ERROR:") } ?? lines.last ?? "").replacingOccurrences(of: "ERROR: ", with: "")
        let l = err.lowercased()
        if l.contains("there is no video in this") || l.contains("no video formats found") && !l.contains("sign in") || l.contains("no video could be found") { return .noVideo }
        if l.contains("sign in to confirm your age") || l.contains("age-restricted") { return .needsSignIn("This video is age-restricted: it needs your sign-in") }
        if l.contains("sign in to confirm you") || l.contains("not a bot") { return .needsSignIn("YouTube wants a sign-in to confirm you're not a bot") }
        if l.contains("login required") || l.contains("log in") || l.contains("logged-in") || l.contains("requires authentication")
            || l.contains("cookies") && (l.contains("use --cookies") || l.contains("authentication")) || l.contains("rate-limit reached") || l.contains("empty media response") {
            return .needsSignIn("This needs you signed in")
        }
        if l.contains("private video") || l.contains("this video is private") { return .unavailable("This video is private") }
        if l.contains("video unavailable") || l.contains("has been removed") || l.contains("not available") || l.contains("http error 404") { return .unavailable("This video isn't available (removed, private or blocked in your region)") }
        if l.contains("is live") || l.contains("live event will begin") || l.contains("premieres in") { return .unavailable("This is a live stream that hasn't finished yet") }
        if l.contains("unable to download webpage") || l.contains("timed out") || l.contains("network is unreachable") || l.contains("nodename nor servname") {
            return .failed("Couldn't reach the site. Check your internet connection")
        }
        if l.contains("http error 403") { return .failed("The site refused the download (403). Updating the downloader usually fixes this") }
        if l.contains("unsupported url") { return .unavailable("This link isn't a downloadable video") }
        return .failed(e.isEmpty ? "The download didn't work" : String(e.prefix(200)))
    }

    static func probe(_ url: URL, playlist: Bool = false, cookiesFrom browser: String? = nil) async -> Result<VideoInfo, Problem> {
        let t = tools()
        guard t.ytdlp != nil else { return .failure(.notInstalled) }
        var args = baseArguments(t, cookiesFrom: browser) + ["-J", "--skip-download"]
        if playlist { args = args.filter { $0 != "--no-playlist" } + ["--flat-playlist", "--yes-playlist"] }
        let r = await run(args + ["--", url.absoluteString], tools: t)
        if r.status == 0, let info = VideoInfo.parse(r.out) { return .success(info) }
        return .failure(problem(from: r.err))
    }

    // MARK: Version and updates

    static func version() async -> String? {
        let t = tools()
        guard t.ytdlp != nil else { return nil }
        let r = await run(["--version"], tools: t)
        return String(data: r.out, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Installs MacPanda's own copy of yt-dlp (official macOS build from GitHub), checked against the
    /// published SHA-256. It updates itself (`yt-dlp -U`), so YouTube changes are fixed within a day.
    static func installManaged() async -> String? {
        let base = "https://github.com/yt-dlp/yt-dlp/releases/latest/download/"
        do {
            let (sums, r1) = try await URLSession.shared.data(from: URL(string: base + "SHA2-256SUMS")!)
            guard (r1 as? HTTPURLResponse)?.statusCode == 200, let text = String(data: sums, encoding: .utf8),
                  let line = text.split(separator: "\n").first(where: { $0.hasSuffix(" yt-dlp_macos") }),
                  let expected = line.split(separator: " ").first.map(String.init) else { return "Couldn't read the checksum list" }
            let (bin, r2) = try await URLSession.shared.data(from: URL(string: base + "yt-dlp_macos")!)
            guard (r2 as? HTTPURLResponse)?.statusCode == 200 else { return "Download failed" }
            let got = SHA256.hash(data: bin).map { String(format: "%02x", $0) }.joined()
            guard got == expected.lowercased() else { return "The download didn't match its checksum, so it wasn't installed" }
            let tmp = binDir.appendingPathComponent("yt-dlp.new")
            try bin.write(to: tmp, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmp.path)
            _ = try? FileManager.default.replaceItemAt(managedYTDLP, withItemAt: tmp)
            if !FileManager.default.fileExists(atPath: managedYTDLP.path) { try FileManager.default.moveItem(at: tmp, to: managedYTDLP) }
            Prefs.videoEngineChecked = Date()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Updates MacPanda's own copy (at most once a day); Homebrew copies are left to Homebrew.
    static func updateIfDue(force: Bool = false) async -> String? {
        let t = tools()
        guard t.managed else { return nil }
        if !force, let last = Prefs.videoEngineChecked, Date().timeIntervalSince(last) < 86_400 { return nil }
        Prefs.videoEngineChecked = Date()
        let r = await run(["-U"], tools: t)
        let s = (String(data: r.out, encoding: .utf8) ?? "") + r.err
        return s.split(separator: "\n").last.map(String.init)
    }
}
