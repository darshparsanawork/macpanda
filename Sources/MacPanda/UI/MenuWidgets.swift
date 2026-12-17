import AppKit

/// The widgets the 🐼 panel can show, one per tool. Order and visibility live in Prefs
/// (Dashboard → Menu Bar). Widgets of tools that are switched off are skipped automatically.
enum MenuWidget: String, CaseIterable, Codable {
    case clipboard, screenshot, aiUsage, fileTools, videos, linkCleaner, battery

    var module: ModuleID {
        switch self {
        case .clipboard: .clipboard
        case .screenshot: .screenshot
        case .aiUsage: .aiUsage
        case .fileTools: .fileTools
        case .linkCleaner: .linkCleaner
        case .videos: .videos
        case .battery: .battery
        }
    }

    var detail: String {
        switch self {
        case .clipboard: "Search, plus your pins and latest copies; click to copy"
        case .screenshot: "Capture tiles (choose which below)"
        case .aiUsage: "Live 5-hour and weekly bars per account"
        case .fileTools: "File Tools tiles"
        case .linkCleaner: "On/off switch and count"
        case .videos: "Downloads in progress; open the Downloads window"
        case .battery: "Charge, state and limit marker"
        }
    }
}

extension Prefs {
    /// Visible widgets, in order.
    static var menuBarWidgets: [MenuWidget] {
        get {
            let order = menuBarWidgetOrder
            let hidden = Set(UserDefaults.standard.stringArray(forKey: "menuBarHiddenWidgets") ?? [])
            return order.filter { !hidden.contains($0.rawValue) }
        }
    }

    /// All widgets in their chosen order (new ones appended).
    static var menuBarWidgetOrder: [MenuWidget] {
        get {
            let saved = (UserDefaults.standard.stringArray(forKey: "menuBarWidgetOrder") ?? []).compactMap(MenuWidget.init)
            return saved + MenuWidget.allCases.filter { !saved.contains($0) }
        }
        set { UserDefaults.standard.set(newValue.map(\.rawValue), forKey: "menuBarWidgetOrder") }
    }

    static func setWidget(_ w: MenuWidget, visible: Bool) {
        var hidden = Set(UserDefaults.standard.stringArray(forKey: "menuBarHiddenWidgets") ?? [])
        if visible { hidden.remove(w.rawValue) } else { hidden.insert(w.rawValue) }
        UserDefaults.standard.set(Array(hidden), forKey: "menuBarHiddenWidgets")
    }

    /// Separate menu-bar icons next to 🐼.
    static var extraIconClipboard: Bool {
        get { UserDefaults.standard.object(forKey: "extraIconClipboard") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "extraIconClipboard") }
    }
    static var extraIconAI: Bool {
        get { UserDefaults.standard.object(forKey: "extraIconAI") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "extraIconAI") }
    }
    /// What the AI icon shows next to it: "percent" (highest live %), or "icon" only.
    static var extraIconAIShowsPercent: Bool {
        get { UserDefaults.standard.object(forKey: "extraIconAIPercent") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "extraIconAIPercent") }
    }
}

// MARK: - Separate menu-bar icons

/// Optional icons next to 🐼: Clipboard (opens the clipboard window) and AI Usage (shows the highest
/// live limit, e.g. "42%", and opens the AI widget). Each is one click away from its tool.
@MainActor
final class ExtraStatusItems {
    static let shared = ExtraStatusItems()
    private var clip: NSStatusItem?
    private var ai: NSStatusItem?
    private var timer: Timer?

    func sync() {
        let wantClip = Prefs.extraIconClipboard && Modules.isEnabled(.clipboard)
        let wantAI = Prefs.extraIconAI && Modules.isEnabled(.aiUsage)
        if wantClip, clip == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "Clipboard")?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
            item.button?.toolTip = "Clipboard history"
            item.button?.target = self
            item.button?.action = #selector(clipClicked)
            item.autosaveName = "MacPandaClipboard"
            clip = item
        } else if !wantClip, let c = clip { NSStatusBar.system.removeStatusItem(c); clip = nil }

        if wantAI, ai == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.target = self
            item.button?.action = #selector(aiClicked)
            item.button?.imagePosition = .imageLeading
            item.autosaveName = "MacPandaAIUsage"
            ai = item
            let t = Timer(timeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { ExtraStatusItems.shared.updateAI() } }
            t.tolerance = 20
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if !wantAI, let a = ai {
            NSStatusBar.system.removeStatusItem(a); ai = nil
            timer?.invalidate(); timer = nil
        }
        updateAI()
    }

    func updateAI() {
        guard let button = ai?.button else { return }
        button.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "AI usage")?
            .withSymbolConfiguration(.init(pointSize: 12.5, weight: .medium))
        if Prefs.extraIconAIShowsPercent, let h = AIUsage.shared.headline() {
            let pct = Int(h.percent.rounded())
            button.attributedTitle = NSAttributedString(string: " \(pct)%", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: pct >= 90 ? NSColor.systemRed : pct >= 70 ? NSColor.systemOrange : NSColor.labelColor,
            ])
            button.toolTip = "\(h.account.name): \(h.window) limit \(pct)% used"
        } else {
            button.title = ""
            button.toolTip = "AI usage"
        }
    }

    @objc private func clipClicked() { ClipboardPanel.shared.toggle() }

    @objc private func aiClicked() {
        if let b = ai?.button { MenuBarPanel.shared.toggle(from: b, only: .aiUsage) }
    }
}

// MARK: - Small widget views

/// A search-field-looking button that opens the clipboard window.
final class SearchPill: NSControl {
    private let text: String, shortcut: String
    private let onPress: @MainActor () -> Void
    private var hovering = false { didSet { needsDisplay = true } }
    init(text: String, shortcut: String, onPress: @escaping @MainActor () -> Void) {
        self.text = text; self.shortcut = shortcut; self.onPress = onPress
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 30).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityRole(.button); setAccessibilityLabel(text)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        (hovering ? NSColor.labelColor.withAlphaComponent(0.12) : NSColor.labelColor.withAlphaComponent(0.07)).setFill()
        NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).fill()
        if let img = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium).applying(.init(paletteColors: [.secondaryLabelColor]))) {
            img.draw(in: NSRect(x: 10, y: (bounds.height - img.size.height) / 2, width: img.size.width, height: img.size.height))
        }
        NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: NSColor.secondaryLabelColor])
            .draw(at: NSPoint(x: 30, y: 7))
        let s = NSAttributedString(string: shortcut, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.tertiaryLabelColor])
        s.draw(at: NSPoint(x: bounds.width - s.size().width - 10, y: 8))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress() } }
    override func accessibilityPerformPress() -> Bool { onPress(); return true }
}

/// One clipboard item in the menu-bar widget: icon, title, time; click copies.
final class MiniClipRow: NSControl {
    private let clip: Clip
    private let onPress: @MainActor () -> Void
    private var hovering = false { didSet { needsDisplay = true } }
    init(clip: Clip, onPress: @escaping @MainActor () -> Void) {
        self.clip = clip; self.onPress = onPress
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 26).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        toolTip = clip.sensitive && Prefs.clipboardHidePasswords ? "Password (hidden on screen)" : String(clip.text.prefix(300))
        setAccessibilityRole(.button); setAccessibilityLabel("Copy \(clip.safeTitle)")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        if hovering {
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        let sym = clip.pinned ? "pin.fill" : clip.sensitive ? "key.fill" : clip.kind.symbol
        if let img = NSImage(systemSymbolName: sym, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .medium)
            .applying(.init(paletteColors: [clip.pinned ? ModuleID.clipboard.tint : (clip.kind.tint == .secondaryLabelColor ? .secondaryLabelColor : clip.kind.tint)]))) {
            img.draw(in: NSRect(x: 6 + (14 - img.size.width) / 2, y: (bounds.height - img.size.height) / 2, width: img.size.width, height: img.size.height))
        }
        let time = NSAttributedString(string: ClipRowView.ago(clip.created), attributes: [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: NSColor.tertiaryLabelColor])
        time.draw(at: NSPoint(x: bounds.width - time.size().width - 6, y: 6))
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
        let title = clip.kind == .image ? "Image \(clip.imageWidth)×\(clip.imageHeight)" : clip.safeTitle
        NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: NSColor.labelColor, .paragraphStyle: para])
            .draw(in: NSRect(x: 28, y: 5, width: bounds.width - 28 - time.size().width - 14, height: 17))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress() } }
    override func accessibilityPerformPress() -> Bool { onPress(); return true }
}
