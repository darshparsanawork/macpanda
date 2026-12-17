import AppKit
import ApplicationServices

/// Right-hand side of the clipboard panel: the selected item in full, where it came from, and actions.
@MainActor
final class ClipPreview: NSView {
    var onAction: ((ClipboardPanel.ItemAction) -> Void)?

    private let header = NSStackView()
    private let content = NSView()
    private let meta = NSTextField(wrappingLabelWithString: "")
    private let actions = NSStackView()
    private var current: Clip?
    /// The password currently revealed (only matters when "Hide passwords on screen" is on).
    private var revealedID: Int64?

    init() {
        super.init(frame: .zero)
        header.orientation = .horizontal
        header.spacing = 8
        meta.font = .systemFont(ofSize: 11)
        meta.textColor = .secondaryLabelColor
        meta.isSelectable = true
        actions.orientation = .horizontal
        actions.spacing = 8
        for v in [header, content, meta, actions] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            header.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -18),
            content.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 10),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            content.bottomAnchor.constraint(equalTo: meta.topAnchor, constant: -10),
            meta.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            meta.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            meta.bottomAnchor.constraint(equalTo: actions.topAnchor, constant: -10),
            actions.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            actions.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -18),
            actions.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
        meta.preferredMaxLayoutWidth = 420
    }

    required init?(coder: NSCoder) { fatalError() }

    func clear() { show(nil) }
    private var highlight: [String] = []
    private var value: String?

    /// Several items selected: what will be pasted together.
    func showMany(_ clips: [Clip]) {
        current = nil
        header.arrangedSubviews.forEach { $0.removeFromSuperview() }
        content.subviews.forEach { $0.removeFromSuperview() }
        actions.arrangedSubviews.forEach { $0.removeFromSuperview() }
        header.addArrangedSubview(chip("\(clips.count) items", tint: ModuleID.clipboard.tint))
        let tv = NSTextView()
        tv.isEditable = false
        tv.drawsBackground = false
        tv.font = .systemFont(ofSize: 12.5)
        tv.textColor = .labelColor
        tv.string = clips.map { String($0.text.prefix(2000)) }.joined(separator: "\n")
        let sv = NSScrollView()
        sv.documentView = tv
        sv.hasVerticalScroller = true
        sv.drawsBackground = false
        tv.autoresizingMask = [.width]
        tv.isVerticallyResizable = true
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        fill(sv, inset: 0)
        meta.stringValue = "Pasted together in this order, one per line."
        actions.addArrangedSubview(Kit.button("Paste Together", symbol: "arrow.down.doc", prominent: true) { [weak self] in self?.onAction?(.paste) })
        actions.addArrangedSubview(Kit.button("Pin All", symbol: "pin") { [weak self] in self?.onAction?(.pin) })
        actions.addArrangedSubview(Kit.button("", symbol: "trash") { [weak self] in self?.onAction?(.delete) })
    }

    func show(_ c: Clip?, highlight words: [String] = [], value v: String? = nil) {
        guard c != current || c == nil || words != highlight || v != value else { return }
        highlight = words
        value = v
        current = c
        header.arrangedSubviews.forEach { $0.removeFromSuperview() }
        content.subviews.forEach { $0.removeFromSuperview() }
        actions.arrangedSubviews.forEach { $0.removeFromSuperview() }
        meta.stringValue = ""
        guard let c else {
            let empty = Kit.wrapping(ClipStore.shared.count == 0
                ? "Nothing copied yet.\nCopy anything (text, links, code, images, files) and it shows up here."
                : "No matches.\nTry words from the content, or things like \"code yesterday\", \"link from slack\", \"screenshot\".",
                size: 13, color: .secondaryLabelColor, width: 360)
            empty.alignment = .center
            fill(empty, inset: 30)
            return
        }

        // Header: kind chip, name, pinned
        header.addArrangedSubview(chip(c.language.map { "\(c.kind.label) · \($0)" } ?? c.kind.label, tint: c.kind.tint))
        if c.pinned { header.addArrangedSubview(chip("Pinned", tint: ModuleID.clipboard.tint)) }
        if let n = c.customTitle, !n.isEmpty { header.addArrangedSubview(Kit.label(n, size: 13, weight: .semibold)) }

        // Body by kind
        switch c.kind {
        case .image:
            let iv = NSImageView()
            iv.imageScaling = .scaleProportionallyDown
            if let f = c.imageFile { iv.image = NSImage(contentsOf: ClipStore.imageURL(f)) }
            fill(iv, inset: 0)
        case .color:
            let sw = NSView()
            sw.wantsLayer = true
            sw.layer?.cornerRadius = 14
            sw.layer?.backgroundColor = NSColor(cssString: c.text)?.cgColor
            sw.layer?.borderWidth = 1
            sw.layer?.borderColor = NSColor.separatorColor.cgColor
            fill(sw, inset: 0)
        case .file:
            let list = NSStackView()
            list.orientation = .vertical
            list.alignment = .leading
            for u in c.fileURLs.prefix(8) {
                let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: u.path))
                icon.translatesAutoresizingMaskIntoConstraints = false
                icon.widthAnchor.constraint(equalToConstant: 28).isActive = true
                icon.heightAnchor.constraint(equalToConstant: 28).isActive = true
                let exists = FileManager.default.fileExists(atPath: u.path)
                list.addArrangedSubview(Kit.hstack([icon, Kit.vstack([Kit.label(u.lastPathComponent, size: 12.5, weight: .medium),
                                                                     Kit.label(exists ? u.deletingLastPathComponent().path : "Moved or deleted", size: 10.5,
                                                                               color: exists ? .secondaryLabelColor : .systemOrange)], spacing: 1)], spacing: 8))
            }
            if c.fileURLs.count > 8 { list.addArrangedSubview(Kit.label("+ \(c.fileURLs.count - 8) more", size: 11, color: .secondaryLabelColor)) }
            if let body = c.markdown {
                // A text/Markdown file: show what's inside (⌘T pastes it exactly, or formatted).
                let snippet = Kit.label(String(body.prefix(1_500)) + (body.count > 1_500 ? "\n…" : ""), size: 11)
                snippet.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                snippet.maximumNumberOfLines = 22
                snippet.lineBreakMode = .byTruncatingTail
                snippet.textColor = .secondaryLabelColor
                list.addArrangedSubview(snippet)
            }
            fill(list, inset: 0, top: true)
        default:
            let tv = NSTextView()
            tv.isEditable = false
            tv.isSelectable = true
            tv.drawsBackground = false
            tv.textContainerInset = NSSize(width: 0, height: 2)
            let mono = [.code, .json, .path, .markdown].contains(c.kind)
            // Short snippets read better large; long text and code stay compact.
            let short = c.text.count < 160 && !c.text.contains("\n")
            tv.font = mono ? .monospacedSystemFont(ofSize: short ? 15 : 12, weight: .regular)
                           : .systemFont(ofSize: short ? 18 : (c.kind == .link ? 14 : 13), weight: short ? .medium : .regular)
            tv.textColor = .labelColor
            let body: String
            if c.sensitive && Prefs.clipboardHidePasswords && revealedID != c.id { body = String(repeating: "•", count: min(max(c.text.count, 8), 24)) }
            else if c.kind == .json, let pretty = Self.prettyJSON(c.text) { body = pretty }
            else { body = String(c.text.prefix(20_000)) + (c.text.count > 20_000 ? "\n…" : "") }
            tv.string = body
            // Show where the search matched (and the exact value the Best-match row pastes).
            if let storage = tv.textStorage, !(c.sensitive && Prefs.clipboardHidePasswords && revealedID != c.id) {
                let ns = body as NSString
                func mark(_ needle: String, _ color: NSColor) {
                    var r = NSRange(location: 0, length: ns.length)
                    var n = 0
                    while n < 200 {
                        let f = ns.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive], range: r)
                        if f.location == NSNotFound { break }
                        storage.addAttribute(.backgroundColor, value: color, range: f)
                        r = NSRange(location: f.location + f.length, length: ns.length - f.location - f.length)
                        n += 1
                    }
                }
                for w in highlight where w.count >= 2 { mark(w, NSColor.systemYellow.withAlphaComponent(0.28)) }
                if let value, !value.isEmpty {
                    mark(value, ModuleID.clipboard.tint.withAlphaComponent(0.35))
                    let first = ns.range(of: value, options: .caseInsensitive)
                    if first.location != NSNotFound { DispatchQueue.main.async { tv.scrollRangeToVisible(first) } }
                }
            }
            tv.isHorizontallyResizable = false
            tv.textContainer?.widthTracksTextView = true
            let sv = NSScrollView()
            sv.documentView = tv
            sv.hasVerticalScroller = true
            sv.drawsBackground = false
            sv.autohidesScrollers = true
            tv.autoresizingMask = [.width]
            tv.minSize = NSSize(width: 0, height: 0)
            tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            tv.isVerticallyResizable = true
            if mono {
                let box = NSView()
                box.wantsLayer = true
                box.layer?.cornerRadius = 10
                box.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
                sv.translatesAutoresizingMaskIntoConstraints = false
                box.addSubview(sv)
                NSLayoutConstraint.activate([sv.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
                                             sv.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -6),
                                             sv.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
                                             sv.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8)])
                fill(box, inset: 0)
            } else {
                fill(sv, inset: 0)
            }
        }

        // Meta line
        var m: [String] = []
        let df = DateFormatter(); df.dateStyle = .medium; df.timeStyle = .short; df.doesRelativeDateFormatting = true
        m.append("Copied \(df.string(from: c.created))" + (c.appName.map { " from \($0)" } ?? ""))
        if c.useCount > 1 { m.append("\(c.useCount)× copied") }
        if let s = c.sourceURL, let h = URL(string: s)?.host { m.append("page: \(h)") }
        if c.kind == .image { m.append("\(c.imageWidth)×\(c.imageHeight) px · \(ByteCountFormatter.string(fromByteCount: Int64(c.bytes), countStyle: .file))") }
        if c.kind == .image, !c.text.isEmpty { m.append("contains text") }
        if let t = c.tags, !t.isEmpty { m.append("✨ " + t.replacingOccurrences(of: " ", with: ", ")) }
        if let f = c.facts, !f.isEmpty { m.append("noticed: " + f.replacingOccurrences(of: " ", with: ", ")) }
        if c.richType != nil { m.append("keeps formatting (⇧⏎ pastes plain)") }
        if c.markdown != nil { m.append(c.kind == .file ? "⌘T pastes the text inside" : "⌘T: Markdown / plain / formatted") }
        meta.stringValue = m.joined(separator: "  ·  ")

        // Actions
        let direct = Prefs.clipboardPasteDirectly && AXIsProcessTrusted()
        let pasteTitle = value.map { v in (direct ? "Paste " : "Copy ") + (v.count > 18 ? String(v.prefix(16)) + "…" : v) } ?? (direct ? "Paste" : "Copy")
        actions.addArrangedSubview(Kit.button(pasteTitle, symbol: direct ? "arrow.down.doc" : "doc.on.doc", prominent: true) { [weak self] in self?.onAction?(.paste) })
        if c.kind != .image && c.kind != .file {
            actions.addArrangedSubview(Kit.button("Edit", symbol: "pencil") { [weak self] in self?.onAction?(.edit) })
        }
        // Passwords, account numbers, codes: one click to type it where pasting is blocked.
        if c.sensitive || c.kind == .number || c.code != nil || value != nil {
            actions.addArrangedSubview(Kit.button("Type", symbol: "keyboard") { [weak self] in self?.onAction?(.type) })
        }
        actions.addArrangedSubview(Kit.button(c.pinned ? "Unpin" : "Pin", symbol: c.pinned ? "pin.slash" : "pin") { [weak self] in self?.onAction?(.pin) })
        switch c.kind {
        case .link: actions.addArrangedSubview(Kit.button("Open", symbol: "safari") { [weak self] in self?.onAction?(.open) })
        case .file: actions.addArrangedSubview(Kit.button("Show", symbol: "folder") { [weak self] in self?.onAction?(.open) })
        case .image:
            if !c.text.isEmpty { actions.addArrangedSubview(Kit.button("Copy Text", symbol: "text.viewfinder") { [weak self] in self?.onAction?(.copyText) }) }
            actions.addArrangedSubview(Kit.button("Show", symbol: "folder") { [weak self] in self?.onAction?(.reveal) })
        default:
            if c.sourceURL != nil { actions.addArrangedSubview(Kit.button("Source", symbol: "safari") { [weak self] in self?.onAction?(.open) }) }
        }
        if c.sensitive && Prefs.clipboardHidePasswords {
            let shown = revealedID == c.id
            actions.addArrangedSubview(Kit.button(shown ? "Hide" : "Show", symbol: shown ? "eye.slash" : "eye") { [weak self] in
                guard let self else { return }
                self.revealedID = shown ? nil : c.id
                self.current = nil
                self.show(c)
            })
        }
        actions.addArrangedSubview(Kit.button("Name…", symbol: "character.cursor.ibeam") { [weak self] in self?.onAction?(.rename) })
        actions.addArrangedSubview(Kit.button("", symbol: "trash") { [weak self] in self?.onAction?(.delete) })
    }

    private func fill(_ v: NSView, inset: CGFloat, top: Bool = false) {
        v.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(v)
        var cs = [v.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
                  v.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),
                  v.topAnchor.constraint(equalTo: content.topAnchor, constant: inset)]
        cs.append(top ? v.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor) : v.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -inset))
        NSLayoutConstraint.activate(cs)
    }

    private func chip(_ s: String, tint: NSColor) -> NSView {
        let l = Kit.label(s, size: 11, weight: .semibold, color: tint == .secondaryLabelColor ? .labelColor : tint)
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 9
        box.layer?.backgroundColor = tint.withAlphaComponent(0.15).cgColor
        l.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(l)
        NSLayoutConstraint.activate([l.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
                                     l.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
                                     l.topAnchor.constraint(equalTo: box.topAnchor, constant: 2),
                                     l.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -2)])
        return box
    }

    static func prettyJSON(_ s: String) -> String? {
        guard s.count < 300_000, let o = try? JSONSerialization.jsonObject(with: Data(s.utf8), options: [.fragmentsAllowed]),
              let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(data: d, encoding: .utf8)
    }
}
