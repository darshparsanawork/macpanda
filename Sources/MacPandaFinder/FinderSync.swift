import AppKit
import FinderSync
import PandaSuggest

/// Finder right-click → **MacPanda ▸** with the actions that fit the selection
/// (an MP4 offers "Convert to MP3", "Compress video", "Make a GIF"…; 5 photos offer
/// "Convert 5 images to PNG", "Combine 5 images into one PDF"…), then "More options…".
///
/// The extension never touches files: it hands the paths to MacPanda through the
/// macpanda:// URL scheme, and the app does the work (and asks for choices when needed).
@objc(MacPandaFinderSync)
final class FinderSync: FIFinderSync {
    override init() {
        super.init()
        // Offer the menu everywhere (all volumes).
        var dirs: Set<URL> = [URL(fileURLWithPath: "/")]
        for v in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [] { dirs.insert(v) }
        FIFinderSyncController.default().directoryURLs = dirs
    }

    private var selection: [URL] { FIFinderSyncController.default().selectedItemURLs() ?? [] }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForItems else { return nil }
        let urls = selection
        guard !urls.isEmpty else { return nil }
        let menu = NSMenu(title: "")
        let top = NSMenuItem(title: "MacPanda", action: nil, keyEquivalent: "")
        top.image = Self.pandaIcon
        let sub = NSMenu(title: "MacPanda")
        for (i, s) in Suggest.items(for: urls).prefix(6).enumerated() {
            let item = NSMenuItem(title: s.title, action: #selector(runSuggestion(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            item.image = NSImage(systemSymbolName: s.symbol, accessibilityDescription: nil)
            sub.addItem(item)
        }
        if !sub.items.isEmpty { sub.addItem(.separator()) }
        let more = NSMenuItem(title: "More options…", action: #selector(openOptions(_:)), keyEquivalent: "")
        more.target = self
        more.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        sub.addItem(more)
        top.submenu = sub
        menu.addItem(top)
        return menu
    }

    @objc private func runSuggestion(_ sender: NSMenuItem) {
        let urls = selection
        let items = Suggest.items(for: urls)
        guard sender.tag >= 0, sender.tag < items.count else { return openPanel(urls, action: nil) }
        let s = items[sender.tag]
        if s.asksFirst { openPanel(urls, action: s.id) } else { send("run", urls, action: s.id) }
    }

    @objc private func openOptions(_ sender: NSMenuItem) { openPanel(selection, action: nil) }

    private func openPanel(_ urls: [URL], action: String?) { send("choose", urls, action: action) }

    /// macpanda://files/<verb>?do=<action>&path=…&path=…
    private func send(_ verb: String, _ urls: [URL], action: String?) {
        var c = URLComponents()
        c.scheme = "macpanda"
        c.host = "files"
        c.path = "/" + verb
        c.queryItems = (action.map { [URLQueryItem(name: "do", value: $0)] } ?? []) + urls.map { URLQueryItem(name: "path", value: $0.path) }
        if let u = c.url { NSWorkspace.shared.open(u) }
    }

    /// The menu-bar panda, drawn in code.
    static let pandaIcon: NSImage = {
        let img = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
            NSColor.black.set()
            NSBezierPath(ovalIn: NSRect(x: 1, y: 10.2, width: 5, height: 5)).fill()
            NSBezierPath(ovalIn: NSRect(x: 10, y: 10.2, width: 5, height: 5)).fill()
            let face = NSBezierPath(ovalIn: NSRect(x: 2.1, y: 1.2, width: 11.8, height: 11.4))
            face.lineWidth = 1.5
            face.stroke()
            NSBezierPath(ovalIn: NSRect(x: 4.4, y: 5.8, width: 2.7, height: 3.3)).fill()
            NSBezierPath(ovalIn: NSRect(x: 8.9, y: 5.8, width: 2.7, height: 3.3)).fill()
            NSBezierPath(ovalIn: NSRect(x: 7.1, y: 3.2, width: 1.8, height: 1.3)).fill()
            return true
        }
        img.isTemplate = true
        return img
    }()
}
