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
            var clip = Clip.make(kind: .file, text: text, title: title, app: appName, bundle: bundle, source: sourceURL,
                                 hash: "f:" + sha(text), bytes: text.utf8.count)
            // One Markdown/text file: keep what's inside, exactly, so you can search it and paste its text later.
            if urls.count == 1, let body = Self.readTextFile(urls[0]) {
                clip.markdown = body
                clip.hash = "f:" + sha(text + "\u{0}" + body)
                clip.language = Self.markdownExtensions.contains(urls[0].pathExtension.lowercased()) ? "Markdown" : nil
            }
            insert(clip)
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
        // Web pages and chat apps draw list numbers and bullets themselves, so the plain text on the
        // clipboard often lacks them. Rebuild them from the HTML/RTF copy, and keep a Markdown version.
        let rtf = pb.data(forType: .rtf).flatMap { $0.count <= 2_000_000 ? $0 : nil }
        let html = pb.data(forType: .html).flatMap { $0.count <= 2_000_000 ? $0 : nil }
        let explicitMarkdown = types.contains(.init("net.daringfireball.markdown")) ? pb.string(forType: .init("net.daringfireball.markdown")) : nil
        var structured: MarkdownKit.Converted?
        if !isPassword {
            if let h = html, let s = String(data: h, encoding: .utf8) ?? String(data: h, encoding: .isoLatin1) { structured = MarkdownKit.fromHTML(s) }
            if structured?.hasStructure != true, let r = rtf, let conv = MarkdownKit.fromRTF(r) { structured = conv }
        }
        if let s = structured, s.hasLists, Self.sameWords(s.plain, text) { text = s.plain }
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
        if c.kind == .text || c.kind == .link || c.kind == .markdown {
            if let rtf { clip.richType = "rtf"; ClipStore.shared.pendingRich = rtf }
            else if let html { clip.richType = "html"; ClipStore.shared.pendingRich = html }
        }
        if let md = explicitMarkdown, !md.isEmpty { clip.markdown = md }
        else if c.kind == .markdown { clip.markdown = text }
        else if let s = structured, s.hasStructure, Self.sameWords(s.plain, text), s.markdown != text { clip.markdown = s.markdown }
        // Passwords and keys are kept like everything else; the flag only labels them (🔑) and,
        // if you turn on "Hide passwords on screen", masks them until you reveal one.
        clip.sensitive = isPassword || c.sensitive
        if isPassword && clip.kind == .text { clip.title = "Password" + (appName.map { " · \($0)" } ?? "") }
        insert(clip)
    }

    static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mdx"]
    private static let textExtensions: Set<String> = markdownExtensions.union(["txt", "text", "rst", "org", "csv", "tsv", "json", "yaml", "yml", "toml", "log"])

    /// Contents of a small text/Markdown file (≤1 MB, valid UTF-8), else nil.
    static func readTextFile(_ url: URL) -> String? {
        guard textExtensions.contains(url.pathExtension.lowercased()),
              let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0, size <= 1_000_000,
              let data = try? Data(contentsOf: url), let s = String(data: data, encoding: .utf8) else { return nil }
        return s
    }

    /// The rebuilt text must say the same thing as what the app put on the clipboard (only
    /// list markers and spacing may differ); otherwise the app's own text is kept.
    static func sameWords(_ a: String, _ b: String) -> Bool {
        func words(_ s: String) -> [Substring] {
            s.lowercased().split { !$0.isLetter && !$0.isNumber }
        }
        let wa = words(a), wb = words(b)
        guard !wb.isEmpty else { return false }
        // Allow added list numbers: every word of the original appears in order in the rebuilt text.
        var i = wa.startIndex
        for w in wb {
            while i < wa.endIndex, wa[i] != w { i += 1 }
            if i == wa.endIndex { return false }
            i += 1
        }
        return wa.count - wb.count <= max(40, wb.count / 2)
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
            var extras: [(NSPasteboard.PasteboardType, Data)] = []
            if !plainText, let type = clip.richType, let rich = ClipStore.shared.richData(clip.id) {
                extras.append((type == "rtf" ? .rtf : .html, rich))
            }
            // Markdown you copied goes back as Markdown (editors that know the type keep it as such).
            if !plainText, clip.kind == .markdown, let md = clip.markdown { extras.append((PasteboardMonitor.markdownType, Data(md.utf8))) }
            if extras.isEmpty { PasteboardMonitor.shared.write(string: clip.text) }
            else { PasteboardMonitor.shared.write(string: clip.text, extras: extras) }
        }
        ClipStore.shared.touch(clip.id)
    }

    /// Copies the item and pastes it into the app that was in front.
    func paste(_ clip: Clip, into app: NSRunningApplication?, plainText: Bool = false) {
        copy(clip, plainText: plainText)
        let typeable: Set<ClipKind> = [.text, .number, .phone, .email, .link, .code, .path, .color, .markdown]
        sendPaste(to: app, fallbackText: typeable.contains(clip.kind) ? clip.text.trimmingCharacters(in: .whitespacesAndNewlines) : nil)
    }

    /// Pastes arbitrary text (a value picked from an item, a transformed version, several items joined).
    func paste(text: String, into app: NSRunningApplication?) {
        PasteboardMonitor.shared.write(string: text)
        sendPaste(to: app, fallbackText: text)
    }

    /// Pastes one version of an item: plain text, optionally with HTML so it lands formatted.
    func paste(plain: String, html: String?, into app: NSRunningApplication?) {
        if let html { PasteboardMonitor.shared.write(string: plain, extras: [(.html, Data(html.utf8))]) }
        else { PasteboardMonitor.shared.write(string: plain) }
        sendPaste(to: app, fallbackText: html == nil ? plain : nil)
    }

    /// Types the text as key presses instead of pasting (⌥⏎ in the panel, or the "Type Clipboard" shortcut).
    func type(_ text: String, into app: NSRunningApplication?) {
        guard AXIsProcessTrusted() else { Permissions.requestAccessibility(); return }
        if text.count > Typist.maxLength {
            Toast.show("Too long to type", symbol: "keyboard", detail: "Up to \(Typist.maxLength) characters; this one was pasted instead.", duration: 2)
            paste(text: text, into: app); return
        }
        Task { @MainActor in
            if let app { app.activate(); await Self.waitUntilFront(app) }
            await Typist.type(text)
        }
    }

    /// "Type Clipboard" shortcut: types what's on the clipboard into the field you're in.
    func typeClipboard() {
        guard let s = NSPasteboard.general.string(forType: .string), !s.isEmpty else {
            Toast.show("Nothing to type", symbol: "keyboard", detail: "Copy some text first", duration: 1.4); return
        }
        type(s, into: NSWorkspace.shared.frontmostApplication)
    }

    private static func waitUntilFront(_ app: NSRunningApplication) async {
        for _ in 0..<30 where NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        try? await Task.sleep(nanoseconds: 40_000_000)
    }

    /// ⌘V into `app`, once it's really in front. Then makes sure it worked:
    /// - password fields get the text typed (many banks refuse pasted passwords);
    /// - if the field didn't change after ⌘V (the page blocks pasting), the text is typed instead.
    /// Without Accessibility permission it copies and asks you to press ⌘V.
    private func sendPaste(to app: NSRunningApplication?, fallbackText: String?) {
        guard Prefs.clipboardPasteDirectly, AXIsProcessTrusted(), let app, !app.isTerminated else {
            Toast.show("Copied", symbol: "doc.on.clipboard", detail: "Press ⌘V to paste", duration: 1.4)
            return
        }
        app.activate()
        Task { @MainActor in
            await Self.waitUntilFront(app)
            await Typist.waitForModifiersReleased()
            let smart = Prefs.clipboardSmartTyping ? fallbackText.flatMap { t in
                (!t.isEmpty && t.count <= 256 && !t.contains("\n")) ? t : nil
            } : nil
            let field = Typist.focusedField(in: app)
            if let text = smart, let field, field.isSecure {
                await Typist.type(text)
                Log.event("typed into a password field (\(text.count) chars)")
                return
            }
            let valueBefore = field.flatMap(Self.readableValue)
            let lengthBefore = field?.length
            Self.postCommandV()
            guard let text = smart, let field, field.isText else { return }
            try? await Task.sleep(nanoseconds: 350_000_000)
            // Blocked = the field is exactly as it was (readable value), or it was empty and still is.
            let blocked: Bool
            if let before = valueBefore, let after = Self.readableValue(field) { blocked = before == after && !before.hasSuffix(text) }
            else if let before = lengthBefore, let after = field.length { blocked = before == 0 && after == 0 }
            else { blocked = false }
            if blocked {
                await Typist.type(text)
                Toast.show("Typed it for you", symbol: "keyboard", detail: "This field doesn't allow pasting", duration: 1.8)
                Log.event("paste blocked in \(app.localizedName ?? "app"); typed \(text.count) chars instead")
            }
        }
    }

    private static func readableValue(_ f: Typist.Field) -> String? {
        guard !f.isSecure else { return nil }
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(f.element, kAXValueAttribute as CFString, &v) == .success ? v as? String : nil
    }

    private static func postCommandV() {
        let src = CGEventSource(stateID: .privateState)
        let v = CGKeyCode(kVK_ANSI_V)
        let down = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: false)
        down?.flags = .maskCommand; up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap); up?.post(tap: .cghidEventTap)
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
