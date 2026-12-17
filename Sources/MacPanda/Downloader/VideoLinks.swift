import AppKit

/// Sites the downloader recognises when you copy a link. Anything else yt-dlp supports can still be
/// downloaded by pasting the link into the Downloads window.
enum VideoPlatform: String, CaseIterable, Codable {
    case youtube, instagram, tiktok, x, facebook, reddit, vimeo, threads, linkedin, pinterest, twitch, dailymotion, soundcloud, other

    var name: String {
        switch self {
        case .youtube: "YouTube"
        case .instagram: "Instagram"
        case .tiktok: "TikTok"
        case .x: "X (Twitter)"
        case .facebook: "Facebook"
        case .reddit: "Reddit"
        case .vimeo: "Vimeo"
        case .threads: "Threads"
        case .linkedin: "LinkedIn"
        case .pinterest: "Pinterest"
        case .twitch: "Twitch clips & videos"
        case .dailymotion: "Dailymotion"
        case .soundcloud: "SoundCloud"
        case .other: "Other sites"
        }
    }

    var shortName: String { self == .x ? "X" : self == .twitch ? "Twitch" : name }

    var symbol: String {
        switch self {
        case .youtube: "play.rectangle.fill"
        case .instagram: "camera"
        case .tiktok: "music.note"
        case .x: "bubble.left"
        case .facebook: "person.2"
        case .reddit: "bubble.left.and.bubble.right"
        case .vimeo: "film"
        case .threads: "at"
        case .linkedin: "briefcase"
        case .pinterest: "pin"
        case .twitch: "gamecontroller"
        case .dailymotion: "play.tv"
        case .soundcloud: "waveform"
        case .other: "globe"
        }
    }

    var tint: NSColor {
        switch self {
        case .youtube: NSColor(srgbRed: 0.95, green: 0.20, blue: 0.20, alpha: 1)
        case .instagram: NSColor(srgbRed: 0.86, green: 0.24, blue: 0.55, alpha: 1)
        case .tiktok: NSColor(srgbRed: 0.10, green: 0.75, blue: 0.80, alpha: 1)
        case .x: NSColor.labelColor
        case .facebook: NSColor(srgbRed: 0.10, green: 0.47, blue: 0.95, alpha: 1)
        case .reddit: NSColor(srgbRed: 1.00, green: 0.35, blue: 0.10, alpha: 1)
        case .vimeo: NSColor(srgbRed: 0.10, green: 0.70, blue: 0.93, alpha: 1)
        case .threads: NSColor.labelColor
        case .linkedin: NSColor(srgbRed: 0.04, green: 0.40, blue: 0.76, alpha: 1)
        case .pinterest: NSColor(srgbRed: 0.90, green: 0.00, blue: 0.14, alpha: 1)
        case .twitch: NSColor(srgbRed: 0.57, green: 0.27, blue: 1.00, alpha: 1)
        case .dailymotion: NSColor(srgbRed: 0.00, green: 0.40, blue: 0.95, alpha: 1)
        case .soundcloud: NSColor(srgbRed: 1.00, green: 0.45, blue: 0.00, alpha: 1)
        case .other: NSColor.secondaryLabelColor
        }
    }

    /// Links on these sites always hold a video (show the popup at once); on the others a post may
    /// have no video, so the popup only appears once one is found.
    var alwaysVideo: Bool { [.youtube, .instagram, .tiktok, .vimeo, .twitch, .dailymotion, .soundcloud].contains(self) }

    /// Audio-only sites.
    var isAudio: Bool { self == .soundcloud }

    /// Sites whose videos often need you signed in.
    var oftenNeedsSignIn: Bool { [.instagram, .facebook, .x, .threads, .linkedin].contains(self) }
}

struct VideoLink: Equatable, Hashable {
    enum Kind: String { case video, short, reel, post, story, playlist, clip, track, live }
    let url: URL
    let platform: VideoPlatform
    let kind: Kind
    /// YouTube watch links that are also inside a playlist (watch?v=…&list=…).
    var playlistURL: URL? = nil

    var kindLabel: String {
        switch (platform, kind) {
        case (.youtube, .short): "YouTube Short"
        case (.youtube, .playlist): "YouTube playlist"
        case (.youtube, .live): "YouTube live video"
        case (.instagram, .reel): "Instagram reel"
        case (.instagram, .story): "Instagram story"
        case (.instagram, _): "Instagram post"
        case (.tiktok, _): "TikTok video"
        case (.twitch, .clip): "Twitch clip"
        case (.soundcloud, _): "SoundCloud track"
        case (_, .playlist): "\(platform.shortName) playlist"
        default: "\(platform.shortName) video"
        }
    }
}

enum VideoLinks {
    /// All video links in copied text (several links → several downloads), without duplicates.
    static func find(in text: String) -> [VideoLink] {
        guard text.count <= 20_000 else { return [] }
        var out: [VideoLink] = []
        let candidates = text.split(whereSeparator: { $0.isWhitespace || $0 == "<" || $0 == ">" || $0 == "\"" })
        for raw in candidates.prefix(500) {
            var s = String(raw).trimmingCharacters(in: CharacterSet(charactersIn: "()[]{},;'`"))
            if !s.lowercased().hasPrefix("http") {
                // Bare "youtu.be/abc" or "www.instagram.com/reel/…" copied without the scheme.
                guard s.range(of: #"^(www\.|m\.)?(youtu\.be|youtube\.com|instagram\.com|tiktok\.com|vm\.tiktok\.com|x\.com|twitter\.com)/"#, options: [.regularExpression, .caseInsensitive]) != nil else { continue }
                s = "https://" + s
            }
            guard let u = URL(string: s), let link = parse(u), !out.contains(where: { $0.url == link.url }) else { continue }
            out.append(link)
            if out.count >= 50 { break }
        }
        return out
    }

    /// Recognises one link; nil for pages that aren't a single video (channel pages, search, home…).
    static func parse(_ url: URL) -> VideoLink? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = url.host?.lowercased() else { return nil }
        for p in ["www.", "m.", "mobile.", "music."] where host.hasPrefix(p) { host.removeFirst(p.count) }
        let parts = url.pathComponents.filter { $0 != "/" }
        let q = Dictionary(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.compactMap { i in i.value.map { (i.name, $0) } } ?? [],
                           uniquingKeysWith: { a, _ in a })
        func first(_ i: Int) -> String? { parts.count > i ? parts[i].lowercased() : nil }
        func make(_ s: String) -> URL? { URL(string: s) }

        switch host {
        case "youtube.com", "youtube-nocookie.com":
            if first(0) == "watch", let v = q["v"], isYouTubeID(v) {
                var link = VideoLink(url: make("https://www.youtube.com/watch?v=\(v)" + (q["t"].map { "&t=\($0)" } ?? ""))!, platform: .youtube, kind: .video)
                if let l = q["list"], !l.hasPrefix("RD"), !l.hasPrefix("UL") { link.playlistURL = make("https://www.youtube.com/playlist?list=\(l)") }
                return link
            }
            if ["shorts", "live", "embed", "v", "e"].contains(first(0) ?? ""), parts.count > 1, isYouTubeID(parts[1]) {
                let kind: VideoLink.Kind = first(0) == "shorts" ? .short : first(0) == "live" ? .live : .video
                return VideoLink(url: make((kind == .short ? "https://www.youtube.com/shorts/" : "https://www.youtube.com/watch?v=") + parts[1])!, platform: .youtube, kind: kind)
            }
            if first(0) == "playlist", let l = q["list"] { return VideoLink(url: make("https://www.youtube.com/playlist?list=\(l)")!, platform: .youtube, kind: .playlist) }
            if first(0) == "clip", parts.count > 1 { return VideoLink(url: url, platform: .youtube, kind: .clip) }
            return nil
        case "youtu.be":
            guard let id = parts.first, isYouTubeID(id) else { return nil }
            var link = VideoLink(url: make("https://www.youtube.com/watch?v=\(id)" + (q["t"].map { "&t=\($0)" } ?? ""))!, platform: .youtube, kind: .video)
            if let l = q["list"] { link.playlistURL = make("https://www.youtube.com/playlist?list=\(l)") }
            return link
        case "instagram.com", "instagr.am":
            // /reel/ID, /reels/ID, /p/ID, /tv/ID, /<user>/reel/ID, /stories/<user>/<id>
            if let i = parts.firstIndex(where: { ["reel", "reels", "p", "tv"].contains($0.lowercased()) }), parts.count > i + 1 {
                let kind: VideoLink.Kind = parts[i].lowercased().hasPrefix("reel") ? .reel : .post
                let seg = kind == .reel ? "reel" : parts[i].lowercased()
                return VideoLink(url: make("https://www.instagram.com/\(seg)/\(parts[i + 1])/")!, platform: .instagram, kind: kind)
            }
            if first(0) == "stories", parts.count >= 3 { return VideoLink(url: clean(url), platform: .instagram, kind: .story) }
            return nil
        case "tiktok.com", "vm.tiktok.com", "vt.tiktok.com":
            if host != "tiktok.com", !parts.isEmpty { return VideoLink(url: clean(url), platform: .tiktok, kind: .video) }
            if parts.count >= 3, parts[0].hasPrefix("@"), ["video", "photo"].contains(parts[1].lowercased()) {
                return VideoLink(url: clean(url), platform: .tiktok, kind: .video)
            }
            if first(0) == "t", parts.count > 1 { return VideoLink(url: clean(url), platform: .tiktok, kind: .video) }
            return nil
        case "x.com", "twitter.com", "fxtwitter.com", "vxtwitter.com", "fixupx.com":
            guard parts.count >= 3, parts[1].lowercased() == "status", parts[2].allSatisfy(\.isNumber) else { return nil }
            return VideoLink(url: make("https://x.com/\(parts[0])/status/\(parts[2])")!, platform: .x, kind: .post)
        case "facebook.com", "fb.watch", "web.facebook.com":
            if host == "fb.watch", !parts.isEmpty { return VideoLink(url: clean(url), platform: .facebook, kind: .video) }
            if first(0) == "watch", q["v"] != nil { return VideoLink(url: url, platform: .facebook, kind: .video) }
            if first(0) == "reel", parts.count > 1 { return VideoLink(url: clean(url), platform: .facebook, kind: .reel) }
            if first(0) == "share", ["v", "r"].contains(first(1) ?? "") { return VideoLink(url: clean(url), platform: .facebook, kind: .video) }
            if parts.contains(where: { $0.lowercased() == "videos" }) { return VideoLink(url: clean(url), platform: .facebook, kind: .video) }
            return nil
        case "reddit.com", "old.reddit.com", "new.reddit.com", "v.redd.it", "redd.it":
            if host == "v.redd.it" || host == "redd.it" { return parts.isEmpty ? nil : VideoLink(url: clean(url), platform: .reddit, kind: .post) }
            if parts.count >= 4, first(0) == "r", first(2) == "comments" { return VideoLink(url: clean(url), platform: .reddit, kind: .post) }
            if parts.count >= 4, first(0) == "r", first(2) == "s" { return VideoLink(url: clean(url), platform: .reddit, kind: .post) }
            return nil
        case "vimeo.com", "player.vimeo.com":
            guard parts.contains(where: { $0.allSatisfy(\.isNumber) && $0.count >= 6 }) else { return nil }
            return VideoLink(url: clean(url), platform: .vimeo, kind: .video)
        case "threads.net", "threads.com":
            guard parts.count >= 3, parts[0].hasPrefix("@"), first(1) == "post" else { return nil }
            return VideoLink(url: clean(url), platform: .threads, kind: .post)
        case "linkedin.com":
            guard first(0) == "posts" || (first(0) == "feed" && first(1) == "update") else { return nil }
            return VideoLink(url: clean(url), platform: .linkedin, kind: .post)
        case "pinterest.com", "in.pinterest.com", "pin.it":
            if host == "pin.it", !parts.isEmpty { return VideoLink(url: clean(url), platform: .pinterest, kind: .post) }
            guard first(0) == "pin", parts.count > 1 else { return nil }
            return VideoLink(url: clean(url), platform: .pinterest, kind: .post)
        case "clips.twitch.tv":
            return parts.isEmpty ? nil : VideoLink(url: clean(url), platform: .twitch, kind: .clip)
        case "twitch.tv":
            if first(0) == "videos", parts.count > 1 { return VideoLink(url: clean(url), platform: .twitch, kind: .video) }
            if parts.count >= 3, first(1) == "clip" { return VideoLink(url: clean(url), platform: .twitch, kind: .clip) }
            return nil
        case "dailymotion.com", "dai.ly":
            if host == "dai.ly", !parts.isEmpty { return VideoLink(url: clean(url), platform: .dailymotion, kind: .video) }
            guard first(0) == "video", parts.count > 1 else { return nil }
            return VideoLink(url: clean(url), platform: .dailymotion, kind: .video)
        case "soundcloud.com", "on.soundcloud.com":
            if host == "on.soundcloud.com", !parts.isEmpty { return VideoLink(url: clean(url), platform: .soundcloud, kind: .track) }
            guard parts.count == 2, !["discover", "search", "you", "stream", "upload", "pages"].contains(first(0) ?? "") else {
                if parts.count == 3, first(1) == "sets" { return VideoLink(url: clean(url), platform: .soundcloud, kind: .playlist) }
                return nil
            }
            return VideoLink(url: clean(url), platform: .soundcloud, kind: .track)
        default:
            return nil
        }
    }

    static func isYouTubeID(_ s: String) -> Bool {
        s.count == 11 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// Drops share/tracking parameters (igsh, si, utm_…) that make no difference to the video.
    static func clean(_ url: URL) -> URL {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let drop: (String) -> Bool = { n in
            let n = n.lowercased()
            return n.hasPrefix("utm_") || ["igsh", "igshid", "si", "feature", "_r", "_t", "is_from_webapp", "sender_device", "share_app_id",
                                            "mibextid", "rdid", "ref", "ref_src", "s", "refsrc", "fbclid", "context", "share_id"].contains(n)
        }
        c.queryItems = c.queryItems?.filter { !drop($0.name) }
        if c.queryItems?.isEmpty == true { c.queryItems = nil }
        return c.url ?? url
    }
}
