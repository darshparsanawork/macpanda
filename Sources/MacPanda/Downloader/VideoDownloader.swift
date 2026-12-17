import AppKit

/// Video Downloader: copy a YouTube / Instagram / TikTok / X… link and a popup offers to download it.
///
/// - The clipboard monitor hands each copy to `clipboardChanged`; only links on platforms you've left
///   switched on (Dashboard → Video Downloader) bring up the popup.
/// - Downloads run with yt-dlp (+ ffmpeg), never in a browser; nothing is uploaded anywhere.
@MainActor
final class VideoDownloader {
    static let shared = VideoDownloader()

    var isEnabled: Bool { Modules.isEnabled(.videos) }
    private var lastLinks: [VideoLink] = []
    private var lastLinksAt = Date.distantPast

    /// Called for every clipboard change (after Link Cleaner).
    func clipboardChanged(_ pb: NSPasteboard) {
        guard isEnabled, !PasteboardMonitor.isPassword(pb), !PasteboardMonitor.isTransient(pb),
              let text = pb.string(forType: .string), text.count < 20_000 else { return }
        let links = VideoLinks.find(in: text).filter { Self.popsUp(for: $0.platform) }
        guard !links.isEmpty else { return }
        // Copying the same link twice in a row (e.g. ⌘C pressed twice) shows it once.
        if links == lastLinks, Date().timeIntervalSince(lastLinksAt) < 20 { return }
        lastLinks = links
        lastLinksAt = Date()
        // Ignore copies made by MacPanda's own windows (e.g. Copy in the Downloads list).
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier, NSApp.keyWindow != nil { return }
        LinkPopup.show(links)
    }

    /// Manually: a link pasted into the Downloads window, or macpanda://videos?url=…
    func offer(_ text: String) -> Bool {
        var links = VideoLinks.find(in: text)
        if links.isEmpty, let u = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), u.scheme?.hasPrefix("http") == true {
            links = [VideoLink(url: u, platform: .other, kind: .video)]   // any site yt-dlp knows
        }
        guard !links.isEmpty else { return false }
        LinkPopup.show(links, manual: true)
        return true
    }

    // MARK: Settings helpers

    static func popsUp(for p: VideoPlatform) -> Bool { p != .other && !Prefs.videoQuietPlatforms.contains(p.rawValue) }

    static var folder: URL {
        let path = Prefs.videoFolder
        let u = path.isEmpty ? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] : URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Browsers yt-dlp can borrow a sign-in from, that are installed here.
    static var signInBrowsers: [(id: String, name: String)] {
        let all: [(String, String, String)] = [
            ("chrome", "Chrome", "com.google.Chrome"), ("safari", "Safari", "com.apple.Safari"),
            ("firefox", "Firefox", "org.mozilla.firefox"), ("brave", "Brave", "com.brave.Browser"),
            ("edge", "Edge", "com.microsoft.edgemac"), ("vivaldi", "Vivaldi", "com.vivaldi.Vivaldi"),
            ("opera", "Opera", "com.operasoftware.Opera"), ("chromium", "Chromium", "org.chromium.Chromium"),
        ]
        return all.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.2) != nil }.map { ($0.0, $0.1) }
    }

    /// The browser to use without asking (your setting), or nil to ask / never.
    static func autoSignIn(for p: VideoPlatform, evenIfAsk: Bool = false) -> String? {
        let s = Prefs.videoSignIn
        if s == "ask" || s == "never" || s.isEmpty { return nil }
        return signInBrowsers.contains { $0.id == s } ? s : nil
    }

    // MARK: Files

    /// Removes the pieces a cancelled or failed download leaves (".part", ".ytdl", "f137.mp4"…).
    static func cleanPartials(template: String) {
        let url = URL(fileURLWithPath: template)
        let dir = url.deletingLastPathComponent()
        let stem = url.lastPathComponent.components(separatedBy: ".%(ext)s").first ?? ""
        guard !stem.isEmpty, !stem.contains("%("), let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for n in names where n.hasPrefix(stem + ".") {
            let rest = n.dropFirst(stem.count + 1)
            if rest.hasSuffix(".part") || rest.hasSuffix(".ytdl") || rest.hasPrefix("temp.") || rest.contains(".temp.") || rest.hasSuffix(".temp") || rest.hasPrefix("f") && rest.contains(".") && rest.dropFirst().first?.isNumber == true {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(n))
            }
        }
    }

    /// Re-encodes VP9/AV1 video to HEVC with the Mac's media engine (fast, cool, quiet), keeping audio.
    /// The original is replaced only if the conversion succeeds.
    static func convertToHEVC(_ file: URL, ffmpeg: String, duration: Double?, onProgress: @escaping @Sendable (Double) -> Void) async -> URL? {
        let out = file.deletingPathExtension().appendingPathExtension("hevc.mp4")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        p.arguments = ["-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-i", file.path,
                       "-map", "0:v:0", "-map", "0:a?", "-c:v", "hevc_videotoolbox", "-q:v", "62", "-tag:v", "hvc1",
                       "-c:a", "aac", "-b:a", "192k", "-map_metadata", "0", "-movflags", "+faststart", "-progress", "pipe:1", out.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        let total = max(1, duration ?? 0)
        pipe.fileHandleForReading.readabilityHandler = { h in
            let s = String(data: h.availableData, encoding: .utf8) ?? ""
            for l in s.split(separator: "\n") where l.hasPrefix("out_time_us=") {
                if let us = Double(l.dropFirst(12)) { onProgress(min(1, us / 1_000_000 / total)) }
            }
        }
        let ok: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                p.terminationHandler = { c.resume(returning: $0.terminationStatus == 0) }
                do { try p.run() } catch { c.resume(returning: false) }
            }
        } onCancel: { p.terminate() }
        pipe.fileHandleForReading.readabilityHandler = nil
        guard ok, (try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) ?? 0 > 0 else {
            try? FileManager.default.removeItem(at: out); return nil
        }
        let final = file.deletingPathExtension().appendingPathExtension("mp4")
        try? FileManager.default.removeItem(at: file)
        if FileManager.default.fileExists(atPath: final.path) { try? FileManager.default.removeItem(at: final) }
        try? FileManager.default.moveItem(at: out, to: final)
        return final
    }

    // MARK: Thumbnails

    private static let thumbs = NSCache<NSURL, NSImage>()

    static func thumbnail(_ url: URL?) async -> NSImage? {
        guard let url else { return nil }
        if let c = thumbs.object(forKey: url as NSURL) { return c }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")
        guard let (d, _) = try? await URLSession.shared.data(for: req), let img = NSImage(data: d) else { return nil }
        thumbs.setObject(img, forKey: url as NSURL)
        return img
    }
}
