import AppKit

/// Small AppKit component kit used by the Dashboard and File Tools.
/// Everything is drawn/laid out explicitly so alignment never depends on NSButton quirks.

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
enum Kit {
    static let accent = NSColor.controlAccentColor
    static let cardBG = NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(white: 1, alpha: 0.055) : NSColor(white: 0, alpha: 0.04) }
    static let cardBorder = NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(white: 1, alpha: 0.08) : NSColor(white: 0, alpha: 0.08) }

    static func label(_ s: String, size: CGFloat = 13, weight: NSFont.Weight = .regular,
                      color: NSColor = .labelColor) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.lineBreakMode = .byTruncatingTail
        return l
    }

    static func wrapping(_ s: String, size: CGFloat = 12, color: NSColor = .secondaryLabelColor, width: CGFloat = 520) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = .systemFont(ofSize: size)
        l.textColor = color
        l.preferredMaxLayoutWidth = width
        l.setContentCompressionResistancePriority(.defaultHigh, for: .vertical)
        return l
    }

    static func symbol(_ name: String, size: CGFloat = 15, weight: NSFont.Weight = .regular, color: NSColor? = nil) -> NSImageView {
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight)) ?? NSImage()
        let v = NSImageView(image: img)
        v.contentTintColor = color
        v.setContentHuggingPriority(.required, for: .horizontal)
        return v
    }

    static func button(_ title: String, symbol: String? = nil, prominent: Bool = false, action: @escaping @MainActor () -> Void) -> NSButton {
        let b = ClosureButton(title: title, action: action)
        if let symbol { b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title); b.imagePosition = .imageLeading }
        b.bezelStyle = .push
        b.controlSize = .regular
        if prominent { b.bezelColor = .controlAccentColor; b.keyEquivalent = "" }
        return b
    }

    static func checkbox(_ title: String, _ on: Bool, _ change: @escaping @MainActor (Bool) -> Void) -> NSButton {
        let b = ClosureButton(title: title) {}
        b.setButtonType(.switch)
        b.state = on ? .on : .off
        b.onPress = { [weak b] in change(b?.state == .on) }
        return b
    }

    static func toggle(_ on: Bool, _ change: @escaping @MainActor (Bool) -> Void) -> NSSwitch {
        let s = ClosureSwitch()
        s.state = on ? .on : .off
        s.onChange = change
        return s
    }

    static func popup(_ items: [String], selected: Int, _ change: @escaping @MainActor (Int) -> Void) -> NSPopUpButton {
        let p = ClosurePopUp()
        p.addItems(withTitles: items)
        p.selectItem(at: max(0, min(selected, items.count - 1)))
        p.onChange = change
        return p
    }

    static func number(_ value: Double, width: CGFloat = 70, _ change: @escaping @MainActor (Double) -> Void) -> NSTextField {
        let f = ClosureNumberField(string: value.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(value)) : String(value))
        f.alignment = .right
        f.onChange = change
        f.translatesAutoresizingMaskIntoConstraints = false
        f.widthAnchor.constraint(equalToConstant: width).isActive = true
        return f
    }

    /// Text field that reports every edit.
    static func text(_ value: String, placeholder: String = "", width: CGFloat = 300, _ change: @escaping @MainActor (String) -> Void) -> NSTextField {
        let f = ClosureTextField(string: value)
        f.placeholderString = placeholder
        f.onChange = change
        f.translatesAutoresizingMaskIntoConstraints = false
        f.widthAnchor.constraint(equalToConstant: width).isActive = true
        return f
    }

    static func hstack(_ views: [NSView], spacing: CGFloat = 8, align: NSLayoutConstraint.Attribute = .centerY) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.spacing = spacing
        s.alignment = align
        return s
    }

    static func vstack(_ views: [NSView], spacing: CGFloat = 10, align: NSLayoutConstraint.Attribute = .leading) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .vertical
        s.spacing = spacing
        s.alignment = align
        s.setHuggingPriority(.required, for: .vertical)
        return s
    }

    static func spacer() -> NSView {
        let v = NSView()
        v.setContentHuggingPriority(.init(1), for: .horizontal)
        v.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        return v
    }

    static func separator() -> NSBox {
        let b = NSBox()
        b.boxType = .separator
        return b
    }
}

// MARK: - Closure-based controls (no target/action boilerplate)

final class ClosureButton: NSButton {
    var onPress: @MainActor () -> Void
    init(title: String, action: @escaping @MainActor () -> Void) {
        onPress = action
        super.init(frame: .zero)
        self.title = title
        target = self
        self.action = #selector(fire)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func fire() { onPress() }
}

final class ClosureSwitch: NSSwitch {
    var onChange: (@MainActor (Bool) -> Void)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        target = self
        action = #selector(fire)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func fire() { onChange?(state == .on) }
}

/// Segmented control that calls back with the selected index.
final class ClosureSegmented: NSSegmentedControl {
    private var onChange: (@MainActor (Int) -> Void)?
    convenience init(labels: [String], selected: Int, _ change: @escaping @MainActor (Int) -> Void) {
        self.init(labels: labels, trackingMode: .selectOne, target: nil, action: nil)
        selectedSegment = selected
        onChange = change
        target = self
        action = #selector(fire)
        segmentDistribution = .fillEqually
        translatesAutoresizingMaskIntoConstraints = false
    }
    @objc private func fire() { onChange?(selectedSegment) }
}

final class ClosurePopUp: NSPopUpButton {
    var onChange: (@MainActor (Int) -> Void)?
    init() {
        super.init(frame: .zero, pullsDown: false)
        target = self
        action = #selector(fire)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func fire() { onChange?(indexOfSelectedItem) }
}

final class ClosureNumberField: NSTextField, NSTextFieldDelegate {
    var onChange: (@MainActor (Double) -> Void)?
    convenience init(string: String) {
        self.init(frame: .zero)
        stringValue = string
        delegate = self
        bezelStyle = .roundedBezel
    }
    func controlTextDidChange(_ obj: Notification) {
        let v = Double(stringValue.replacingOccurrences(of: ",", with: "")) ?? 0
        if v > 0 { onChange?(v) }
    }
}

final class ClosureTextField: NSTextField, NSTextFieldDelegate {
    var onChange: (@MainActor (String) -> Void)?
    convenience init(string: String) {
        self.init(frame: .zero)
        stringValue = string
        delegate = self
        bezelStyle = .roundedBezel
        lineBreakMode = .byTruncatingMiddle
    }
    func controlTextDidChange(_ obj: Notification) { onChange?(stringValue) }
}

// MARK: - Card

/// A rounded panel with an optional title, holding a vertical list of rows.
final class Card: NSView {
    let stack = NSStackView()

    init(title: String? = nil, subtitle: String? = nil, rows: [NSView] = []) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        if let title {
            var header: [NSView] = [Kit.label(title, size: 13, weight: .semibold)]
            if let subtitle { header.append(Kit.wrapping(subtitle, size: 11.5)) }
            stack.addArrangedSubview(Kit.vstack(header, spacing: 3))
        }
        rows.forEach { add($0) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func add(_ v: NSView) {
        stack.addArrangedSubview(v)
        if v is NSBox || v is SettingRow {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -36).isActive = true
        }
    }

    override func updateLayer() {
        layer?.backgroundColor = Kit.cardBG.cgColor
        layer?.borderColor = Kit.cardBorder.cgColor
    }
    override var wantsUpdateLayer: Bool { true }
}

/// "Label ............ control" row with an optional detail line.
final class SettingRow: NSView {
    init(_ title: String, detail: String? = nil, symbol: String? = nil, control: NSView) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        var left: [NSView] = []
        if let symbol {
            // Fixed-size slot so icons of different widths still line up in a column.
            let icon = Kit.symbol(symbol, size: 14, color: .secondaryLabelColor)
            icon.imageAlignment = .alignCenter
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 22).isActive = true
            left.append(icon)
        }
        // Long explanations wrap onto more lines instead of being cut off.
        let detailView: NSView? = detail.map { d in
            d.count > 60 ? Kit.wrapping(d, size: 11, color: .secondaryLabelColor, width: 380) as NSView
                         : Kit.label(d, size: 11, color: .secondaryLabelColor)
        }
        let text = Kit.vstack([Kit.label(title)] + (detailView.map { [$0] } ?? []), spacing: 2)
        left.append(text)
        let row = Kit.hstack(left + [Kit.spacer(), control], spacing: 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 26),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Tile (quick action)

/// Square-ish action tile: icon on top, title, and shortcut. Drawn manually for pixel-exact alignment.
final class Tile: NSControl {
    private let symbolName: String
    private let title: String
    private var detail: String
    private let tint: NSColor
    private let onPress: @MainActor () -> Void
    /// Brighter in the menu-bar popover, whose translucent background washes out secondary text.
    var detailColor: NSColor = .secondaryLabelColor
    private var hovering = false { didSet { needsDisplay = true } }
    private var pressing = false { didSet { needsDisplay = true } }

    init(symbol: String, title: String, detail: String, tint: NSColor = .controlAccentColor,
         size: NSSize = NSSize(width: 132, height: 92), action: @escaping @MainActor () -> Void) {
        symbolName = symbol
        self.title = title
        self.detail = detail
        self.tint = tint
        onPress = action
        super.init(frame: NSRect(origin: .zero, size: size))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size.width).isActive = true
        heightAnchor.constraint(equalToConstant: size.height).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        toolTip = "\(title)\(detail.isEmpty ? "" : "  (\(detail))")"
    }

    required init?(coder: NSCoder) { fatalError() }

    func setDetail(_ s: String) { detail = s; needsDisplay = true }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
        (pressing ? tint.withAlphaComponent(0.28) : hovering ? tint.withAlphaComponent(0.16) : Kit.cardBG).setFill()
        path.fill()
        (hovering ? tint.withAlphaComponent(0.55) : Kit.cardBorder).setStroke()
        path.lineWidth = 1
        path.stroke()

        // Icon: centered horizontally, fixed top inset.
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 22, weight: .regular)
                .applying(.init(paletteColors: [tint]))) {
            let s = img.size
            img.draw(in: NSRect(x: (bounds.width - s.width) / 2, y: 16 + (26 - s.height) / 2, width: s.width, height: s.height))
        }
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold), .foregroundColor: NSColor.labelColor, .paragraphStyle: para,
        ]).draw(in: NSRect(x: 6, y: 50, width: bounds.width - 12, height: 17))
        if !detail.isEmpty {
            NSAttributedString(string: detail, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium), .foregroundColor: detailColor,
                .paragraphStyle: para,
            ]).draw(in: NSRect(x: 6, y: 68, width: bounds.width - 12, height: 15))
        }
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false; pressing = false }
    override func mouseDown(with event: NSEvent) { pressing = true }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressing = false
        if inside { onPress() }
    }
    override func accessibilityPerformPress() -> Bool { onPress(); return true }
}

// MARK: - Shortcut recorder

/// Click-to-record shortcut field.
final class RecorderButton: NSButton {
    private let recordAction: Action
    private var monitor: Any?
    private var recording = false { didSet { refresh() } }

    init(action: Action) {
        self.recordAction = action
        super.init(frame: .zero)
        bezelStyle = .push
        font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        target = self
        self.action = #selector(toggle)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 132).isActive = true
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        if recording {
            title = "Press keys…"
            contentTintColor = .controlAccentColor
        } else {
            title = ShortcutStore.shortcut(for: recordAction)?.display ?? "Not set"
            contentTintColor = nil
        }
    }

    @objc private func toggle() { recording ? stop() : start() }

    private func start() {
        recording = true
        HotKeyCenter.shared.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated { self.handle(event) }
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        switch event.keyCode {
        case 53:                                   // esc: cancel
            stop()
        case 51, 117:                              // delete: clear
            stop()
            ShortcutStore.set(nil, for: recordAction)
        default:
            guard let sc = Shortcut(event: event) else { NSSound.beep(); return nil }
            stop()
            if let owner = ShortcutStore.owner(of: sc, except: recordAction) {
                ShortcutStore.set(nil, for: owner)   // move it from the other action
            }
            ShortcutStore.set(sc, for: recordAction)
        }
        return nil
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        HotKeyCenter.shared.resume()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, recording { stop() }
        super.viewWillMove(toWindow: newWindow)
    }
}
