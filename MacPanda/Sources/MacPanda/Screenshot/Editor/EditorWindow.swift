import AppKit
import UniformTypeIdentifiers

final class EditorWindow: NSWindow {}

/// Remembers the most recent capture so an accidental Esc is never fatal.
/// Stored PNG-compressed (typically 5–10× smaller than the raw bitmap).
@MainActor
enum LastCapture {
    private static var png: Data?
    private(set) static var scale: CGFloat = 2
    private(set) static var annotations: [Annotation] = []
    static var exists: Bool { png != nil }

    static func store(_ img: CGImage, scale: CGFloat, annotations: [Annotation]) {
        self.scale = scale
        self.annotations = annotations
        Task.detached(priority: .utility) {
            let data = Output.pngData(img, scale: scale)
            await MainActor.run { LastCapture.png = data; Memory.relieve() }
        }
    }

    static func load() -> CGImage? {
        guard let png, let src = CGImageSourceCreateWithData(png as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}

/// One editor window per screenshot, laid out like Shottr: a single unified toolbar
/// (output actions · tools · readouts) above a checkerboard canvas.
@MainActor
final class EditorController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    private static var live: Set<EditorController> = []

    /// Tools always visible in the toolbar; the rest live in the "•••" menu.
    static let primaryTools: [Tool] = [.select, .arrow, .rect, .text, .step, .pen, .pixelate, .measure]
    static var overflowTools: [Tool] { Tool.allCases.filter { !primaryTools.contains($0) } }

    let canvas: CanvasView
    private var toolButtons: [Tool: ToolButton] = [:]
    private let moreButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private let styleButton = StyleButton()
    private let backdropButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private let sizeLabel = NSTextField(labelWithString: "")
    private let zoomLabel = NSTextField(labelWithString: "")
    private let hexLabel = NSTextField(labelWithString: "#——————")
    private let hexDot = NSView()
    private var stylePopover: NSPopover?

    private enum Item {
        static let output = NSToolbarItem.Identifier("output")
        static let tools = NSToolbarItem.Identifier("tools")
        static let readouts = NSToolbarItem.Identifier("readouts")
    }

    static func closeAll() { for c in live { c.window?.close() } }

    @discardableResult
    static func show(image: CGImage, scale: CGFloat, on screen: NSScreen?, annotations: [Annotation] = []) -> EditorController? {
        let c = EditorController(image: image, scale: scale, annotations: annotations)
        live.insert(c)
        c.present(on: screen ?? NSScreen.underMouse)
        return c
    }

    private init(image: CGImage, scale: CGFloat, annotations: [Annotation]) {
        canvas = CanvasView(image: image, pixelScale: scale, annotations: annotations)
        let window = EditorWindow(contentRect: .zero,
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.title = "MacPanda"
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(calibratedWhite: 0.14, alpha: 1)
        window.appearance = NSAppearance(named: .darkAqua)
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.minSize = NSSize(width: 900, height: 320)
        super.init(window: window)
        window.delegate = self

        let toolbar = NSToolbar(identifier: "MacPandaEditor")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.showsBaselineSeparator = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        canvas.translatesAutoresizingMaskIntoConstraints = false
        if let content = window.contentView {
            content.addSubview(canvas)
            NSLayoutConstraint.activate([
                canvas.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor),
                canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                canvas.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
        }

        canvas.onStateChange = { [weak self] in self?.syncToolbar() }
        canvas.onEscape = { [weak self] in self?.window?.performClose(nil) }
        canvas.onReturn = { [weak self] in self?.copyAndMaybeClose() }
        canvas.onBaseChange = { [weak self] in self?.updateSizeLabel() }
        canvas.onZoomChange = { [weak self] in self?.updateSizeLabel() }
        canvas.onHover = { [weak self] color, _ in
            guard let self else { return }
            self.hexLabel.stringValue = color.map(ImageUtil.hex) ?? "#——————"
            self.hexDot.layer?.backgroundColor = (color ?? .clear).cgColor
        }
        canvas.onColorPicked = { color in
            let hex = ImageUtil.hex(color)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(hex, forType: .string)
            Toast.show("Copied \(hex)", symbol: "eyedropper", swatch: color)
        }
        syncToolbar()
        updateSizeLabel()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Item.output, .flexibleSpace, Item.tools, .flexibleSpace, Item.readouts]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        switch id {
        case Item.output: item.view = outputGroup()
        case Item.tools: item.view = toolsGroup()
        case Item.readouts: item.view = readoutGroup()
        default: return nil
        }
        return item
    }

    private func outputGroup() -> NSView {
        let copy = ToolButton(symbol: "doc.on.doc", tip: "Copy to clipboard  ⌘C / ⏎") { [weak self] in self?.copyAndMaybeClose() }
        let save = ToolButton(symbol: "square.and.arrow.down", tip: "Save  ⌘S   (⇧⌘S Save As…)") { [weak self] in self?.saveScreenshot(nil) }
        let pin = ToolButton(symbol: "pin", tip: "Pin on top  ⌘P") { [weak self] in self?.pinScreenshot(nil) }

        backdropButton.isBordered = false
        backdropButton.toolTip = "Background: gradient frame for sharing"
        (backdropButton.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        backdropButton.addItem(withTitle: "")
        backdropButton.item(at: 0)?.image = NSImage(systemSymbolName: "rectangle.dashed.and.paperclip", accessibilityDescription: "Background")
            ?? NSImage(systemSymbolName: "photo.artframe", accessibilityDescription: "Background")
        for b in Backdrop.allCases {
            backdropButton.addItem(withTitle: b.title)
            backdropButton.lastItem?.image = Self.backdropSwatch(b)
            backdropButton.lastItem?.tag = b.rawValue
        }
        backdropButton.target = self
        backdropButton.action = #selector(backdropChanged(_:))
        return Kit.hstack([copy, Self.bar(), save, Self.bar(), pin, Self.gap(10), backdropButton], spacing: 4)
    }

    private func toolsGroup() -> NSView {
        var views: [NSView] = []
        for t in Self.primaryTools {
            let b = ToolButton(symbol: t.symbol, tip: "\(t.title)  (\(String(t.shortcut).uppercased()))") { [weak self] in
                self?.canvas.tool = t
                self?.window?.makeFirstResponder(self?.canvas)
            }
            toolButtons[t] = b
            views.append(b)
        }
        moreButton.isBordered = false
        moreButton.toolTip = "More tools"
        (moreButton.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        moreButton.addItem(withTitle: "")
        for t in Self.overflowTools {
            moreButton.addItem(withTitle: "\(t.title)    \(String(t.shortcut).uppercased())")
            moreButton.lastItem?.image = NSImage(systemSymbolName: t.symbol, accessibilityDescription: t.title)
            moreButton.lastItem?.representedObject = t.rawValue
        }
        moreButton.target = self
        moreButton.action = #selector(moreChanged(_:))
        moreButton.translatesAutoresizingMaskIntoConstraints = false
        moreButton.widthAnchor.constraint(equalToConstant: 34).isActive = true
        views.append(moreButton)
        views.append(Self.gap(6))

        styleButton.onPress = { [weak self] in self?.showStylePopover() }
        styleButton.toolTip = "Color, size and fill  (1–8, [ ], F)"
        views.append(styleButton)
        return Kit.hstack(views, spacing: 2)
    }

    private func readoutGroup() -> NSView {
        hexDot.wantsLayer = true
        hexDot.layer?.cornerRadius = 9
        hexDot.layer?.borderWidth = 1
        hexDot.layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        hexDot.translatesAutoresizingMaskIntoConstraints = false
        hexDot.widthAnchor.constraint(equalToConstant: 18).isActive = true
        hexDot.heightAnchor.constraint(equalToConstant: 18).isActive = true
        let color = Kit.hstack([hexDot, Self.readout(hexLabel, caption: "Tab to copy")], spacing: 7)
        let ocr = ToolButton(symbol: "text.viewfinder", tip: "Copy text (OCR)  ⇧⌘C") { [weak self] in self?.copyText(nil) }
        let drag = DragOutView(provider: { [weak self] in
            guard let self, let img = self.canvas.renderFinal() else { return nil }
            return (img, self.canvas.pixelScale)
        })
        return Kit.hstack([color, Self.bar(), Self.readout(sizeLabel, caption: "Image size"), Self.bar(),
                           Self.readout(zoomLabel, caption: "Zoom"), Self.gap(8), ocr, drag], spacing: 10)
    }

    private static func readout(_ value: NSTextField, caption: String) -> NSStackView {
        value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        value.textColor = .labelColor
        let cap = NSTextField(labelWithString: caption)
        cap.font = .systemFont(ofSize: 10.5)
        cap.textColor = .secondaryLabelColor
        let v = NSStackView(views: [value, cap])
        v.orientation = .vertical
        v.alignment = .leading
        v.spacing = 0
        return v
    }

    private static func bar() -> NSView {
        let v = NSBox()
        v.boxType = .custom
        v.borderWidth = 0
        v.fillColor = NSColor.white.withAlphaComponent(0.18)
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        v.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return v
    }

    private static func gap(_ w: CGFloat) -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: w).isActive = true
        return v
    }

    private static func backdropSwatch(_ b: Backdrop) -> NSImage {
        NSImage(size: NSSize(width: 28, height: 16), flipped: false) { r in
            let path = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
            if b == .none {
                NSColor.secondaryLabelColor.setStroke()
                path.stroke()
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: r.minX + 4, y: r.minY + 2))
                slash.line(to: NSPoint(x: r.maxX - 4, y: r.maxY - 2))
                slash.stroke()
            } else {
                NSGradient(starting: b.colors.0, ending: b.colors.1)?.draw(in: path, angle: -35)
            }
            return true
        }
    }

    private func syncToolbar() {
        for (t, b) in toolButtons { b.isActive = t == canvas.tool }
        let overflowActive = Self.overflowTools.contains(canvas.tool)
        moreButton.item(at: 0)?.image = NSImage(systemSymbolName: overflowActive ? canvas.tool.symbol : "ellipsis",
                                                accessibilityDescription: "More tools")
        moreButton.contentTintColor = overflowActive ? .controlAccentColor : nil
        styleButton.color = canvas.color
        styleButton.widthLevel = canvas.widthIndex
        styleButton.filled = canvas.fill
        updateSizeLabel()
    }

    private func updateSizeLabel() {
        let pts = "\(Int(CGFloat(canvas.base.width) / canvas.pixelScale))×\(Int(CGFloat(canvas.base.height) / canvas.pixelScale))pt"
        sizeLabel.stringValue = canvas.backdrop == .none ? pts : pts + " +bg"
        sizeLabel.toolTip = "\(canvas.base.width) × \(canvas.base.height) pixels"
        zoomLabel.stringValue = "\(canvas.zoomPercent)%"
    }

    // MARK: Style popover (color · size · fill)

    private func showStylePopover() {
        if let p = stylePopover, p.isShown { p.close(); return }
        let vc = NSViewController()
        var swatches: [NSView] = []
        for (i, c) in Config.palette.enumerated() {
            let s = SwatchButton(color: c, selected: i == canvas.colorIndex) { [weak self] in
                self?.canvas.setColor(index: i)
                self?.stylePopover?.close()
            }
            s.toolTip = "Color \(i + 1)"
            swatches.append(s)
        }
        let row1 = Kit.hstack(Array(swatches.prefix(4)), spacing: 8)
        let row2 = Kit.hstack(Array(swatches.suffix(from: 4)), spacing: 8)
        let widths = NSSegmentedControl(labels: ["Thin", "Medium", "Thick"], trackingMode: .selectOne,
                                        target: self, action: #selector(widthChanged(_:)))
        widths.selectedSegment = canvas.widthIndex
        let fill = Kit.checkbox("Filled shapes / label text  (F)", canvas.fill) { [weak self] on in self?.canvas.setFill(on) }
        let stack = Kit.vstack([Kit.label("Color", size: 11, weight: .semibold, color: .secondaryLabelColor), row1, row2,
                                Kit.label("Size", size: 11, weight: .semibold, color: .secondaryLabelColor), widths, fill], spacing: 8)
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        vc.view = stack
        let p = NSPopover()
        p.contentViewController = vc
        p.behavior = .transient
        p.show(relativeTo: styleButton.bounds, of: styleButton, preferredEdge: .maxY)
        stylePopover = p
    }

    @objc private func widthChanged(_ sender: NSSegmentedControl) {
        canvas.setWidth(index: max(0, sender.selectedSegment))
    }

    @objc private func moreChanged(_ sender: NSPopUpButton) {
        if let raw = sender.selectedItem?.representedObject as? String, let t = Tool(rawValue: raw) { canvas.tool = t }
        window?.makeFirstResponder(canvas)
    }

    @objc private func backdropChanged(_ sender: NSPopUpButton) {
        if let b = Backdrop(rawValue: sender.selectedItem?.tag ?? 0) { canvas.backdrop = b }
        updateSizeLabel()
        window?.makeFirstResponder(canvas)
    }

    // MARK: Presentation

    private func present(on screen: NSScreen) {
        guard let window else { return }
        let visible = screen.visibleFrame
        let imgPts = NSSize(width: CGFloat(canvas.base.width) / canvas.pixelScale,
                            height: CGFloat(canvas.base.height) / canvas.pixelScale)
        let w = min(max(imgPts.width + 48, 980), visible.width * 0.96)
        let h = min(max(imgPts.height + 52 + 48, 360), visible.height * 0.94)
        if SelfTest.isRunning {   // keep test windows off-screen and don't steal focus
            window.setFrame(NSRect(x: -30000, y: -30000, width: 1400, height: 900), display: true)
            window.orderBack(nil)
            return
        }
        window.setFrame(NSRect(x: visible.midX - w / 2, y: visible.midY - h / 2, width: w, height: h), display: false)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
        Log.event("editor window \(window.windowNumber) shown for \(canvas.base.width)x\(canvas.base.height)")
    }

    func windowWillClose(_ notification: Notification) {
        canvas.commitTextEditing()
        stylePopover?.close()
        LastCapture.store(canvas.base, scale: canvas.pixelScale, annotations: canvas.annotations)
        Self.live.remove(self)
        // Give freed bitmaps back to the OS right away instead of waiting for memory pressure.
        DispatchQueue.main.async { Memory.relieve(); Log.event("editor closed") }
    }

    // MARK: Menu / responder-chain actions (⌘C, ⌘S, ⇧⌘S, ⇧⌘C, ⌘P)

    @objc func copy(_ sender: Any?) { copyAndMaybeClose() }

    private func copyAndMaybeClose() {
        guard let img = canvas.renderFinal() else { return }
        Output.copyToClipboard(img, scale: canvas.pixelScale)
        Toast.show("Copied to clipboard", symbol: "doc.on.clipboard")
        if Prefs.closeAfterExport { window?.close() }
    }

    @objc func saveScreenshot(_ sender: Any?) {
        guard let img = canvas.renderFinal() else { return }
        do {
            let url = try Output.save(img, scale: canvas.pixelScale, in: Prefs.saveFolder)
            Toast.show("Saved to \(url.deletingLastPathComponent().lastPathComponent)", symbol: "checkmark.circle.fill",
                       onClick: { NSWorkspace.shared.activateFileViewerSelecting([url]) })
            if Prefs.closeAfterExport { window?.close() }
        } catch {
            Self.showError("Couldn't save the screenshot", error)
        }
    }

    @objc func saveScreenshotAs(_ sender: Any?) {
        guard let window, let img = canvas.renderFinal() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.directoryURL = Prefs.saveFolder
        panel.nameFieldStringValue = Output.defaultFileName()
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let self else { return }
            do {
                try Output.write(img, scale: self.canvas.pixelScale, to: url)
                Toast.show("Saved \(url.lastPathComponent)", symbol: "checkmark.circle.fill",
                           onClick: { NSWorkspace.shared.activateFileViewerSelecting([url]) })
            } catch {
                Self.showError("Couldn't save the screenshot", error)
            }
        }
    }

    @objc func copyText(_ sender: Any?) {
        Output.recognizeText(in: canvas.base) { OCR.deliver($0) }
    }

    @objc func pinScreenshot(_ sender: Any?) {
        guard let img = canvas.renderFinal() else { return }
        PinPanel.pin(img, scale: canvas.pixelScale, near: window?.frame)
        window?.close()
    }

    @objc func clearAnnotations(_ sender: Any?) { canvas.clearAll() }

    private static func showError(_ title: String, _ error: Error) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = error.localizedDescription
        a.runModal()
    }
}

/// Borderless toolbar icon button with a rounded "active" background (Shottr-style).
final class ToolButton: NSButton {
    private let onPress: @MainActor () -> Void
    var isActive = false { didSet { needsDisplay = true; contentTintColor = isActive ? .white : .secondaryLabelColor } }

    init(symbol: String, tip: String, action: @escaping @MainActor () -> Void) {
        onPress = action
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 28))
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        imagePosition = .imageOnly
        isBordered = false
        toolTip = tip
        contentTintColor = .secondaryLabelColor
        target = self
        self.action = #selector(fire)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 32).isActive = true
        heightAnchor.constraint(equalToConstant: 28).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func fire() { onPress() }

    override func draw(_ dirtyRect: NSRect) {
        if isActive {
            NSColor.white.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        }
        super.draw(dirtyRect)
    }
}

/// Current annotation color dot (with size + fill hint). Opens the style popover.
final class StyleButton: NSControl {
    var onPress: (@MainActor () -> Void)?
    var color: NSColor = .systemRed { didSet { needsDisplay = true } }
    var widthLevel = 1 { didSet { needsDisplay = true } }
    var filled = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 34).isActive = true
        heightAnchor.constraint(equalToConstant: 28).isActive = true
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let d: CGFloat = 18
        let r = NSRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)
        color.setFill()
        let dot = NSBezierPath(ovalIn: r)
        dot.fill()
        NSColor.white.withAlphaComponent(0.85).setStroke()
        dot.lineWidth = 1.5
        dot.stroke()
        // stroke-width pip
        let w = [2.0, 3.5, 5.5][min(max(widthLevel, 0), 2)]
        NSColor.white.setFill()
        NSBezierPath(roundedRect: NSRect(x: r.minX + 4, y: r.midY - w / 2, width: d - 8, height: w), xRadius: w / 2, yRadius: w / 2).fill()
        if filled {
            NSColor.white.withAlphaComponent(0.9).setFill()
            NSBezierPath(ovalIn: NSRect(x: r.maxX - 5, y: r.maxY - 5, width: 6, height: 6)).fill()
        }
    }

    override func mouseDown(with event: NSEvent) { onPress?() }
}

/// Round color swatch for the style popover.
final class SwatchButton: NSControl {
    private let color: NSColor
    private let selected: Bool
    private let onPick: @MainActor () -> Void
    init(color: NSColor, selected: Bool, onPick: @escaping @MainActor () -> Void) {
        self.color = color
        self.selected = selected
        self.onPick = onPick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 26).isActive = true
        heightAnchor.constraint(equalToConstant: 26).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        if selected {
            NSColor.controlAccentColor.setStroke()
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 2
            ring.stroke()
        }
        color.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 5, dy: 5)).fill()
        NSColor.labelColor.withAlphaComponent(0.25).setStroke()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 5, dy: 5)).stroke()
    }
    override func mouseUp(with event: NSEvent) { onPick() }
}

final class DragOutView: NSView, NSDraggingSource {
    private let provider: @MainActor () -> (CGImage, CGFloat)?
    private let icon = NSImageView()

    init(provider: @escaping @MainActor () -> (CGImage, CGFloat)?) {
        self.provider = provider
        super.init(frame: .zero)
        icon.image = NSImage(systemSymbolName: "hand.draw", accessibilityDescription: "Drag image")
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        toolTip = "Drag the image into any app"
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 26), heightAnchor.constraint(equalToConstant: 24),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseDragged(with event: NSEvent) {
        guard let (img, scale) = provider(), let url = try? Output.writeTemp(img, scale: scale) else { return }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let thumbW: CGFloat = 160
        let thumbH = thumbW * CGFloat(img.height) / CGFloat(max(img.width, 1))
        let thumb = NSImage(cgImage: img, size: NSSize(width: thumbW, height: thumbH))
        let p = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: p.x - thumbW / 2, y: p.y - thumbH / 2, width: thumbW, height: thumbH), contents: thumb)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
