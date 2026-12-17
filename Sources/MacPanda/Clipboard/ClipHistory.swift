import AppKit
import Carbon
import ApplicationServices
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// Clipboard history: records what you copy (text, links, code, images, files) with the app it
/// came from, and puts items back on the clipboard (or pastes them straight into the app you're in).
@MainActor
final class ClipHistory {
    static let shared = ClipHistory()

    /// Apps whose copies are never recorded. Empty by default (you choose in the Dashboard).
    nonisolated static let defaultExcluded: [String] = []
    /// What v1.3.0 excluded by default; an unchanged list is migrated to the new empty default.
    nonisolated static let oldDefaultExcluded = ["com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password",
                                  "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.lastpass.LastPass",
                                  "com.dashlane.dashlanephonefinal", "com.apple.systempreferences"]

    private var capturesSincePrune = 0
    private let maxTextChars = 1_000_000
    private let maxImageBytes = 30_000_000

    var isEnabled: Bool { Modules.isEnabled(.clipboard) }

    // MARK: Pause (e.g. while screen sharing)

    static let pauseDidChange = Notification.Name("MacPandaClipPause")
    private var resumeTask: Task<Void, Never>?

    var pausedUntil: Date? {
        let t = UserDefaults.standard.double(forKey: "clipboardPausedUntil")
        return t > Date().timeIntervalSince1970 ? Date(timeIntervalSince1970: t) : nil
    }
    var isPaused: Bool { pausedUntil != nil }

    /// Stops recording for `minutes` (nil = until resumed). Copies still work, they just aren't kept.
    func pause(minutes: Int?) {
        let until = minutes.map { Date().addingTimeInterval(Double($0) * 60) } ?? Date.distantFuture
        UserDefaults.standard.set(until.timeIntervalSince1970, forKey: "clipboardPausedUntil")
        resumeTask?.cancel()
        if let minutes {
            resumeTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(minutes) * 60_000_000_000)
                if !Task.isCancelled { self.resume() }
            }
        }
        Log.event("clipboard history paused \(minutes.map { "for \($0) min" } ?? "until resumed")")
        NotificationCenter.default.post(name: Self.pauseDidChange, object: nil)
    }

    func resume() {
        UserDefaults.standard.removeObject(forKey: "clipboardPausedUntil")
        resumeTask?.cancel()
        NotificationCenter.default.post(name: Self.pauseDidChange, object: nil)
    }

    // MARK: Capture

    /// Records the current clipboard content (called by `PasteboardMonitor` on each change).
    func capture(_ pb: NSPasteboard, app: NSRunningApplication?) {
        guard isEnabled, !PasteboardMonitor.isTransient(pb), !isPaused else { return }
        let isPassword = PasteboardMonitor.isPassword(pb)
        if isPassword && !Prefs.clipboardSavePasswords { return }
        if let id = app?.bundleIdentifier, Prefs.clipboardExcludedApps.contains(id) { return }
        let appName = app?.localizedName
        let bundle = app?.bundleIdentifier
        let sourceURL = pb.string(forType: .init("org.chromium.source-url"))
        let types = pb.types ?? []

        // Files copied in Finder (or anywhere that puts file URLs on the clipboard).
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            let text = urls.map(\.path).joined(separator: "\n")
            let title = urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files · \(urls[0].lastPathComponent)…"
            insert(Clip.make(kind: .file, text: text, title: title, app: appName, bundle: bundle, source: sourceURL,
                             hash: "f:" + sha(text), bytes: text.utf8.count))
            return
        }

        let string = pb.string(forType: .string)
        let hasImage = types.contains(.png) || types.contains(.tiff) || types.contains(.init("public.jpeg")) || types.contains(.init("public.heic"))
        let stringIsJustURL = string.map { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines))?.scheme?.hasPrefix("http") == true } ?? true

        if hasImage, string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true || stringIsJustURL {
            captureImage(pb, app: appName, bundle: bundle, source: sourceURL ?? (stringIsJustURL ? string : nil))
            return
        }

        guard var text = string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if text.count > maxTextChars { text = String(text.prefix(maxTextChars)) }
        let c = ClipClassifier.classify(text)
        // Same text with different surrounding spaces/newlines counts as the same copy.
        var clip = Clip.make(kind: c.kind, text: text, title: c.title, app: appName, bundle: bundle, source: sourceURL,
                             hash: "t:" + sha(text.trimmingCharacters(in: .whitespacesAndNewlines)), bytes: text.utf8.count)
        clip.language = c.language
        let facts = ClipFacts.detect(text, kind: c.kind, app: appName)
        if !facts.words.isEmpty { clip.facts = facts.words.joined(separator: " ") }
        clip.code = facts.code
        if let t = facts.title { clip.title = t }
        // Keep formatting (bold, links, tables…) for prose copied from rich apps; code stays plain.
        if c.kind == .text || c.kind == .link {
            if let rtf = pb.data(forType: .rtf), rtf.count <= 2_000_000 { clip.richType = "rtf"; ClipStore.shared.pendingRich = rtf }
            else if let html = pb.data(forType: .html), html.count <= 2_000_000 { clip.richType = "html"; ClipStore.shared.pendingRich = html }
        }
        // Passwords and keys are kept like everything else; the flag only labels them (🔑) and,
        // if you turn on "Hide passwords on screen", masks them until you reveal one.
        clip.sensitive = isPassword || c.sensitive
        if isPassword && clip.kind == .text { clip.title = "Password" + (appName.map { " · \($0)" } ?? "") }
        insert(clip)
    }

    private func captureImage(_ pb: NSPasteboard, app: String?, bundle: String?, source: String?) {
        let data = pb.data(forType: .png) ?? pb.data(forType: .tiff) ?? pb.data(forType: .init("public.jpeg")) ?? pb.data(forType: .init("public.heic"))
        guard let data, data.count <= maxImageBytes else { return }
        let hash = "i:" + sha(data)
        if let existing = ClipStore.shared.id(forHash: hash) { ClipStore.shared.touch(existing); return }
        // Encode PNG + thumbnail off the main thread, then insert.
        Task.detached(priority: .utility) {
            guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }
            let file = UUID().uuidString + ".png"
            let url = ClipStore.imageURL(file)
            let isPNG = (CGImageSourceGetType(src) as String?) == UTType.png.identifier
            if isPNG { try? data.write(to: url) }
            else if let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
            }
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 480,
                                         kCGImageSourceCreateThumbnailWithTransform: true]
            if let t = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary),
               let d = CGImageDestinationCreateWithURL(ClipStore.thumbURL(file) as CFURL, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(d, t, nil); CGImageDestinationFinalize(d)
            }
            let w = img.width, h = img.height, bytes = data.count
            await MainActor.run {
                var clip = Clip.make(kind: .image, text: "", title: "Image \(w)×\(h)", app: app, bundle: bundle, source: source,
                                     hash: hash, bytes: bytes)
                clip.imageFile = file; clip.imageWidth = w; clip.imageHeight = h
                ClipHistory.shared.insert(clip)
            }
        }
    }

    private func insert(_ clip: Clip) {
        defer { ClipStore.shared.pendingRich = nil }
        guard let id = ClipStore.shared.upsert(clip) else { return }
        capturesSincePrune += 1
        if capturesSincePrune >= 25 { pruneNow() }
        ClipAI.shared.enqueue(id)
    }

    func pruneNow() {
        capturesSincePrune = 0
        ClipStore.shared.prune(maxItems: Prefs.clipboardMaxItems, maxDays: Prefs.clipboardMaxDays)
    }

    private func sha(_ s: String) -> String { sha(Data(s.utf8)) }
    private func sha(_ d: Data) -> String { SHA256.hash(data: d).prefix(16).map { String(format: "%02x", $0) }.joined() }

    // MARK: Using an item

    /// Puts the item on the clipboard (Universal Clipboard then offers it to your iPhone/iPad too).
    /// Text copied with formatting goes back with it unless `plainText`.
    func copy(_ clip: Clip, plainText: Bool = false) {
        switch clip.kind {
        case .image:
            guard let f = clip.imageFile, let data = try? Data(contentsOf: ClipStore.imageURL(f)) else {
                Toast.show("That image is no longer available", symbol: "exclamationmark.triangle", duration: 1.6); return
            }
            PasteboardMonitor.shared.write(data: data, type: .png)
        case .file:
            let urls = clip.fileURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
            if urls.isEmpty { PasteboardMonitor.shared.write(string: clip.text) }
            else { PasteboardMonitor.shared.write(objects: urls as [NSURL]) }
        case .link:
            PasteboardMonitor.shared.write(string: clip.text.trimmingCharacters(in: .whitespacesAndNewlines), asURL: !plainText)
        default:
            if !plainText, let type = clip.richType, let rich = ClipStore.shared.richData(clip.id) {
                PasteboardMonitor.shared.write(string: clip.text, rich: rich, type: type == "rtf" ? .rtf : .html)
            } else {
                PasteboardMonitor.shared.write(string: clip.text)
            }
        }
        ClipStore.shared.touch(clip.id)
    }

    /// Copies the item and pastes it into the app that was in front.
    func paste(_ clip: Clip, into app: NSRunningApplication?, plainText: Bool = false) {
        copy(clip, plainText: plainText)
        sendPaste(to: app)
    }

    /// Pastes arbitrary text (a value picked from an item, a transformed version, several items joined).
    func paste(text: String, into app: NSRunningApplication?) {
        PasteboardMonitor.shared.write(string: text)
        sendPaste(to: app)
    }

    /// ⌘V into `app`, once it's really in front. Falls back to "Copied — press ⌘V" when MacPanda isn't
    /// allowed to type (Accessibility), or when a password field has taken secure keyboard input.
    private func sendPaste(to app: NSRunningApplication?) {
        guard Prefs.clipboardPasteDirectly, AXIsProcessTrusted(), let app, !app.isTerminated else {
            Toast.show("Copied", symbol: "doc.on.clipboard", detail: "Press ⌘V to paste", duration: 1.4)
            return
        }
        app.activate()
        Task { @MainActor in
            // Wait (up to 0.6 s) for the app to come to the front; slow apps miss an early ⌘V.
            for _ in 0..<30 where NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
            if IsSecureEventInputEnabled() {
                Toast.show("Copied", symbol: "lock", detail: "A secure field is active: press ⌘V to paste", duration: 1.8)
                return
            }
            let src = CGEventSource(stateID: .combinedSessionState)
            let v: CGKeyCode = 9
            let down = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: true)
            let up = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: false)
            down?.flags = .maskCommand; up?.flags = .maskCommand
            down?.post(tap: .cghidEventTap); up?.post(tap: .cghidEventTap)
        }
    }
}

extension Clip {
    static func make(kind: ClipKind, text: String, title: String, app: String?, bundle: String?, source: String?,
                     hash: String, bytes: Int) -> Clip {
        let now = Date()
        return Clip(id: 0, kind: kind, text: text, title: title, customTitle: nil, appName: app, appBundleID: bundle,
                    sourceURL: source, created: now, firstCopied: now, useCount: 1, pinned: false, pinOrder: 0,
                    sensitive: false, language: nil, tags: nil, imageFile: nil, imageWidth: 0, imageHeight: 0,
                    bytes: bytes, hash: hash)
    }
}
