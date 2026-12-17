import AppKit

/// The annotation surface. Owns the image, annotation list, undo/redo, hit-testing,
/// cropping and inline text editing.
final class CanvasView: NSView, NSTextFieldDelegate {
    private(set) var base: CGImage
    let pixelScale: CGFloat
    private let cache = EffectCache()

    var annotations: [Annotation] = [] {
        didSet { needsDisplay = true }
    }

    var tool: Tool = Prefs.tool {
        didSet {
            if !tool.isOneShot { Prefs.tool = tool; previousTool = tool }
            if tool != .crop { cropRect = nil }
            commitTextEditing()
            window?.invalidateCursorRects(for: self)
            onStateChange?()
            needsDisplay = true
        }
    }
    private var previousTool: Tool = Prefs.tool

    private(set) var colorIndex = Prefs.colorIndex
    private(set) var widthIndex = Prefs.widthIndex
    private(set) var fill = Prefs.fill
    var backdrop: Backdrop = Prefs.backdrop {
        didSet { Prefs.backdrop = backdrop; recomputeGeometry(); onStateChange?() }
    }
    var selectedID: UUID? { didSet { needsDisplay = true } }

    var onStateChange: (@MainActor () -> Void)?
    var onEscape: (@MainActor () -> Void)?
    var onReturn: (@MainActor () -> Void)?
    var onBaseChange: (@MainActor () -> Void)?
    var onColorPicked: (@MainActor (NSColor) -> Void)?
    /// Pixel under the cursor (color + image-pixel position), for the toolbar readout.
    var onHover: (@MainActor (NSColor?, CGPoint?) -> Void)?
    var onZoomChange: (@MainActor () -> Void)?
    private var hoverColor: NSColor?
    private var trackingArea: NSTrackingArea?

    private struct Snapshot { let base: CGImage; let annotations: [Annotation] }
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private var draft: Annotation?

    private enum Mode {
        case idle
        case draw
        case move(last: CGPoint, moved: Bool)
        case resize(pointIndex: Int)
        case crop(start: CGPoint)
    }
    private var mode: Mode = .idle
    /// Pending crop rectangle (image pixels). Applied with ⏎ or a double-click.
    private(set) var cropRect: CGRect?

    // Inline text editing
    private var textContainer: NSView?
    private var textField: NSTextField?
    private var editingDraft: Annotation?
    private var editingExistingID: UUID?

    // Geometry: image pixels → view points
    private(set) var zoom: CGFloat = 1
    private(set) var imageFrame: CGRect = .zero

    var color: NSColor { Config.palette[colorIndex] }
    var strokeWidth: CGFloat { Config.strokeWidths[widthIndex] * pixelScale }
    var fontSize: CGFloat { Config.fontSizes[widthIndex] * pixelScale }

    init(image: CGImage, pixelScale: CGFloat, annotations: [Annotation] = []) {
        self.base = image
        self.pixelScale = max(pixelScale, 1)
        super.init(frame: .zero)
        self.annotations = annotations
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var selectedIndex: Int? {
        guard let id = selectedID else { return nil }
        return annotations.firstIndex { $0.id == id }
    }

    private var selected: Annotation? { selectedIndex.map { annotations[$0] } }
    private var imageBounds: CGRect { CGRect(x: 0, y: 0, width: base.width, height: base.height) }

    // MARK: Geometry

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        recomputeGeometry()
    }

    private var backdropPadding: CGFloat {
        backdrop.padding(for: CGSize(width: base.width, height: base.height), pixelScale: pixelScale)
    }

    private func recomputeGeometry() {
        let pad = backdropPadding
        let pw = CGFloat(base.width) + pad * 2, ph = CGFloat(base.height) + pad * 2
        let avail = bounds.insetBy(dx: 20, dy: 20)
        guard avail.width > 0, avail.height > 0 else { return }
        // Never upscale past 1:1 (one image pixel per device pixel).
        zoom = max(0.02, min(1 / pixelScale, avail.width / pw, avail.height / ph))
        let w = CGFloat(base.width) * zoom, h = CGFloat(base.height) * zoom
        imageFrame = CGRect(x: ((bounds.width - w) / 2).rounded(), y: ((bounds.height - h) / 2).rounded(),
                            width: w, height: h)
        layoutTextField()
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
        onZoomChange?()
    }

    /// Zoom relative to 1:1 points (what Shottr shows as "Zoom").
    var zoomPercent: Int { Int((zoom * pixelScale * 100).rounded()) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingArea = t
    }

    override func mouseMoved(with event: NSEvent) {
        let p = toImage(convert(event.locationInWindow, from: nil))
        if imageBounds.contains(p) {
            hoverColor = ImageUtil.color(at: p, in: base)
            onHover?(hoverColor, CGPoint(x: floor(p.x), y: floor(p.y)))
        } else {
            hoverColor = nil
            onHover?(nil, nil)
        }
    }

    override func mouseExited(with event: NSEvent) { hoverColor = nil; onHover?(nil, nil) }

    private static let checkerboard: NSColor = {
        let img = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
            NSColor(calibratedWhite: 0.16, alpha: 1).setFill(); r.fill()
            NSColor(calibratedWhite: 0.20, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: 8, height: 8).fill()
            NSRect(x: 8, y: 8, width: 8, height: 8).fill()
            return true
        }
        return NSColor(patternImage: img)
    }()

    func toImage(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - imageFrame.minX) / zoom, y: (p.y - imageFrame.minY) / zoom)
    }

    func toView(_ p: CGPoint) -> CGPoint {
        CGPoint(x: imageFrame.minX + p.x * zoom, y: imageFrame.minY + p.y * zoom)
    }

    func toView(_ r: CGRect) -> CGRect {
        CGRect(origin: toView(r.origin), size: CGSize(width: r.width * zoom, height: r.height * zoom))
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        Self.checkerboard.setFill()
        dirtyRect.fill()

        let cornerRadius: CGFloat
        if backdrop != .none {
            let pad = backdropPadding * zoom
            Renderer.drawBackdrop(backdrop, in: imageFrame.insetBy(dx: -pad, dy: -pad), ctx: ctx)
            cornerRadius = 10 * pixelScale * zoom
        } else {
            cornerRadius = 0
        }
        let imagePath = CGPath(roundedRect: imageFrame, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

        // Drop shadow under the screenshot.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 14,
                      color: NSColor.black.withAlphaComponent(0.5).cgColor)
        ctx.addPath(imagePath)
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(imagePath)
        ctx.clip()
        ctx.translateBy(x: imageFrame.minX, y: imageFrame.minY)
        ctx.scaleBy(x: zoom, y: zoom)
        ctx.interpolationQuality = zoom >= 1 / pixelScale ? .none : .high
        var list = annotations
        if let id = editingExistingID { list.removeAll { $0.id == id } }
        if let d = draft { list.append(d) }
        Renderer.render(list, env: .init(base: base, pixelScale: pixelScale, deviceScale: zoom, cache: cache), in: ctx)
        ctx.restoreGState()

        drawCropChrome(ctx)
        drawSelectionChrome(ctx)
    }

    private func drawCropChrome(_ ctx: CGContext) {
        guard let c = cropRect else { return }
        let r = toView(c)
        ctx.saveGState()
        let dim = CGMutablePath()
        dim.addRect(imageFrame)
        dim.addRect(r)
        ctx.addPath(dim)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
        ctx.fillPath(using: .evenOdd)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(r)
        // rule-of-thirds guides
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(0.5)
        for i in 1...2 {
            let x = r.minX + r.width * CGFloat(i) / 3, y = r.minY + r.height * CGFloat(i) / 3
            ctx.move(to: CGPoint(x: x, y: r.minY)); ctx.addLine(to: CGPoint(x: x, y: r.maxY))
            ctx.move(to: CGPoint(x: r.minX, y: y)); ctx.addLine(to: CGPoint(x: r.maxX, y: y))
        }
        ctx.strokePath()
        let label = NSAttributedString(string: "\(Int(c.width)) × \(Int(c.height))  ·  ⏎ to crop, esc to cancel", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.white,
        ])
        let ls = label.size()
        let box = CGRect(x: r.minX, y: max(imageFrame.minY, r.minY - ls.height - 10), width: ls.width + 12, height: ls.height + 6)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.75).cgColor)
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 4, cornerHeight: 4, transform: nil))
        ctx.fillPath()
        label.draw(at: CGPoint(x: box.minX + 6, y: box.minY + 3))
        ctx.restoreGState()
    }

    private func drawSelectionChrome(_ ctx: CGContext) {
        guard textField == nil, cropRect == nil, let a = selected else { return }
        let accent = NSColor.controlAccentColor.cgColor
        ctx.saveGState()
        if [.rect, .ellipse, .text, .step, .pen, .highlighter, .magnifier].contains(a.tool) || a.tool.isAreaEffect {
            let r = toView(a.bounds).insetBy(dx: -4, dy: -4)
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.stroke(r)
            ctx.setLineDash(phase: 0, lengths: [])
        }
        for h in handlePoints(a) {
            let r = CGRect(x: h.x - 5, y: h.y - 5, width: 10, height: 10)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: r)
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(2)
            ctx.strokeEllipse(in: r)
        }
        ctx.restoreGState()
    }

    private func handlePoints(_ a: Annotation) -> [CGPoint] {
        a.tool.isTwoPoint ? [toView(a.start), toView(a.end)] : []
    }

    /// Returns the index into `points` of the grabbed handle.
    private func handleHit(_ viewPoint: CGPoint) -> Int? {
        guard let a = selected else { return nil }
        for (i, h) in handlePoints(a).enumerated() where hypot(h.x - viewPoint.x, h.y - viewPoint.y) <= 8 {
            return i == 0 ? 0 : a.points.count - 1
        }
        return nil
    }

    private func topHit(_ p: CGPoint, strict: Bool) -> Annotation? {
        let tol = 6 / zoom
        return annotations.reversed().first { $0.hit(p, tolerance: tol, strict: strict) }
    }

    // MARK: Cursor

    override func resetCursorRects() {
        let cursor: NSCursor
        switch tool {
        case .select: cursor = .arrow
        case .text: cursor = .iBeam
        case .colorPicker: cursor = .pointingHand
        default: cursor = .crosshair
        }
        addCursorRect(imageFrame, cursor: cursor)
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        commitTextEditing()
        window?.makeFirstResponder(self)
        let vp = convert(event.locationInWindow, from: nil)
        let p = toImage(vp)

        if tool == .colorPicker {
            if let c = ImageUtil.color(at: p, in: base) { onColorPicked?(c) }
            tool = previousTool
            return
        }

        if tool == .crop {
            if event.clickCount == 2, cropRect != nil { applyCrop(); return }
            cropRect = nil
            mode = .crop(start: clampToImage(p))
            return
        }

        if let idx = handleHit(vp) {
            pushUndo()
            mode = .resize(pointIndex: idx)
            return
        }

        if event.clickCount == 2, let hit = topHit(p, strict: false), hit.tool == .text {
            beginEditing(hit, isNew: false)
            return
        }

        if tool == .text {
            if let hit = topHit(p, strict: true), hit.tool == .text {
                beginEditing(hit, isNew: false)
            } else {
                beginEditing(newAnnotation(.text, at: [p]), isNew: true)
            }
            return
        }

        if !tool.isFreehand, let hit = topHit(p, strict: tool != .select) {
            selectedID = hit.id
            pushUndo()
            mode = .move(last: p, moved: false)
            return
        }

        if tool == .select {
            selectedID = nil
            mode = .idle
            return
        }

        if tool == .step {
            pushUndo()
            var a = newAnnotation(.step, at: [p])
            a.number = (annotations.filter { $0.tool == .step }.map(\.number).max() ?? 0) + 1
            annotations.append(a)
            selectedID = a.id
            mode = .idle
            return
        }

        selectedID = nil
        draft = newAnnotation(tool, at: tool.isFreehand ? [p] : [p, p])
        mode = .draw
    }

    private func newAnnotation(_ t: Tool, at points: [CGPoint]) -> Annotation {
        var a = Annotation(tool: t, points: points, color: color, width: strokeWidth, fontSize: fontSize)
        a.filled = t.supportsFill && fill
        return a
    }

    private func clampToImage(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), CGFloat(base.width)), y: min(max(p.y, 0), CGFloat(base.height)))
    }

    override func mouseDragged(with event: NSEvent) {
        var p = toImage(convert(event.locationInWindow, from: nil))
        let shift = event.modifierFlags.contains(.shift)

        switch mode {
        case .draw:
            guard var d = draft else { return }
            if d.tool.isFreehand {
                if let last = d.points.last, hypot(p.x - last.x, p.y - last.y) >= 1 / zoom { d.points.append(p) }
            } else {
                if shift { p = constrain(from: d.start, to: p, tool: d.tool) }
                d.points[1] = p
            }
            draft = d
            needsDisplay = true

        case let .crop(start):
            var e = clampToImage(p)
            if shift { e = clampToImage(constrain(from: start, to: e, tool: .rect)) }
            cropRect = CGRect(x: min(start.x, e.x), y: min(start.y, e.y),
                              width: abs(e.x - start.x), height: abs(e.y - start.y)).integral
            needsDisplay = true

        case let .move(last, _):
            guard let i = selectedIndex else { return }
            annotations[i].translate(dx: p.x - last.x, dy: p.y - last.y)
            mode = .move(last: p, moved: true)

        case let .resize(idx):
            guard let i = selectedIndex, idx < annotations[i].points.count else { return }
            if shift {
                let other = idx == 0 ? annotations[i].end : annotations[i].start
                p = constrain(from: other, to: p, tool: annotations[i].tool)
            }
            annotations[i].points[idx] = p

        case .idle:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch mode {
        case .draw:
            if let d = draft, isMeaningful(d) {
                pushUndo()
                annotations.append(d)
                if d.tool.isTwoPoint { selectedID = d.id }
            }
            draft = nil
            needsDisplay = true
        case .crop:
            if let c = cropRect, c.width < 4 || c.height < 4 { cropRect = nil; needsDisplay = true }
        case let .move(_, moved):
            if !moved { _ = undoStack.popLast() }
        case .resize, .idle:
            break
        }
        mode = .idle
    }

    private func isMeaningful(_ a: Annotation) -> Bool {
        if a.tool.isFreehand { return !a.points.isEmpty }
        return hypot(a.end.x - a.start.x, a.end.y - a.start.y) * zoom >= 4
    }

    /// ⇧ while drawing: 45° angles for lines, squares/circles for boxes.
    private func constrain(from a: CGPoint, to p: CGPoint, tool: Tool) -> CGPoint {
        let dx = p.x - a.x, dy = p.y - a.y
        switch tool {
        case .arrow, .line, .measure, .magnifier:
            let step = CGFloat.pi / 4
            let angle = (atan2(dy, dx) / step).rounded() * step
            let len = hypot(dx, dy)
            return CGPoint(x: a.x + cos(angle) * len, y: a.y + sin(angle) * len)
        default:
            let side = max(abs(dx), abs(dy))
            return CGPoint(x: a.x + (dx >= 0 ? side : -side), y: a.y + (dy >= 0 ? side : -side))
        }
    }

    // MARK: Crop

    func setCropForTesting(_ r: CGRect) { cropRect = r }

    func applyCrop() {
        guard let c = cropRect?.intersection(imageBounds), c.width >= 2, c.height >= 2,
              let newBase = ImageUtil.detachedCrop(base, to: c) else { return }
        pushUndo()
        base = newBase
        annotations = annotations.map { var a = $0; a.translate(dx: -c.minX, dy: -c.minY); return a }
        cache.removeAll()
        cropRect = nil
        selectedID = nil
        tool = previousTool
        recomputeGeometry()
        onBaseChange?()
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) || flags.contains(.control) {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 51, 117: deleteSelected(); return                      // ⌫ / ⌦
        case 53:                                                     // esc
            if cropRect != nil || tool.isOneShot { cropRect = nil; tool = previousTool; return }
            if selectedID != nil { selectedID = nil } else { onEscape?() }
            return
        case 48:                                                     // ⇥ copies the color under the cursor
            if let c = hoverColor { onColorPicked?(c) } else { NSSound.beep() }
            return
        case 36, 76:                                                 // ⏎
            if cropRect != nil { applyCrop() } else { onReturn?() }
            return
        case 123: nudge(-1, 0, big: flags.contains(.shift)); return
        case 124: nudge(1, 0, big: flags.contains(.shift)); return
        case 125: nudge(0, 1, big: flags.contains(.shift)); return
        case 126: nudge(0, -1, big: flags.contains(.shift)); return
        default: break
        }
        if let ch = event.charactersIgnoringModifiers?.lowercased().first {
            if ch == "f" { setFill(!fill); return }
            if let t = Tool.allCases.first(where: { $0.shortcut == ch }) { tool = t; return }
            if let d = ch.wholeNumberValue, d >= 1, d <= Config.palette.count { setColor(index: d - 1); return }
            if ch == "[" { setWidth(index: max(0, widthIndex - 1)); return }
            if ch == "]" { setWidth(index: min(Config.strokeWidths.count - 1, widthIndex + 1)); return }
        }
        super.keyDown(with: event)
    }

    private func nudge(_ dx: CGFloat, _ dy: CGFloat, big: Bool) {
        guard let i = selectedIndex else { return }
        let step = (big ? 10 : 1) * pixelScale
        pushUndo()
        annotations[i].translate(dx: dx * step, dy: dy * step)
    }

    // MARK: Editing API (toolbar + menu)

    func setColor(index: Int) {
        colorIndex = index
        Prefs.colorIndex = index
        if let i = selectedIndex, textField == nil {
            pushUndo()
            annotations[i].color = color
        }
        if var d = editingDraft {
            d.color = color
            editingDraft = d
            styleTextField()
        }
        onStateChange?()
    }

    func setWidth(index: Int) {
        widthIndex = index
        Prefs.widthIndex = index
        if let i = selectedIndex, textField == nil {
            pushUndo()
            annotations[i].width = strokeWidth
            annotations[i].fontSize = fontSize
        }
        if var d = editingDraft {
            d.fontSize = fontSize
            editingDraft = d
            styleTextField()
            layoutTextField()
        }
        onStateChange?()
    }

    func setFill(_ on: Bool) {
        fill = on
        Prefs.fill = on
        if let i = selectedIndex, annotations[i].tool.supportsFill, textField == nil {
            pushUndo()
            annotations[i].filled = on
        }
        if var d = editingDraft {
            d.filled = on
            editingDraft = d
            styleTextField()
        }
        onStateChange?()
    }

    func deleteSelected() {
        guard let i = selectedIndex else { NSSound.beep(); return }
        pushUndo()
        annotations.remove(at: i)
        selectedID = nil
    }

    func clearAll() {
        guard !annotations.isEmpty else { return }
        pushUndo()
        annotations.removeAll()
        selectedID = nil
    }

    private func pushUndo() {
        undoStack.append(Snapshot(base: base, annotations: annotations))
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    private func restore(_ s: Snapshot) {
        let baseChanged = s.base !== base
        base = s.base
        annotations = s.annotations
        if selectedIndex == nil { selectedID = nil }
        if baseChanged {
            cache.removeAll()
            recomputeGeometry()
            onBaseChange?()
        }
    }

    @objc func undo(_ sender: Any?) {
        commitTextEditing()
        guard let prev = undoStack.popLast() else { NSSound.beep(); return }
        redoStack.append(Snapshot(base: base, annotations: annotations))
        restore(prev)
    }

    @objc func redo(_ sender: Any?) {
        commitTextEditing()
        guard let next = redoStack.popLast() else { NSSound.beep(); return }
        undoStack.append(Snapshot(base: base, annotations: annotations))
        restore(next)
    }

    @objc func delete(_ sender: Any?) { deleteSelected() }

    /// Flattened, full-resolution result (with backdrop if one is chosen).
    func renderFinal() -> CGImage? {
        commitTextEditing()
        cache.prune(keeping: Set(annotations.map(\.id)))
        return Renderer.export(base: base, annotations: annotations, pixelScale: pixelScale,
                               cache: cache, backdrop: backdrop)
    }

    // MARK: Text editing

    private func beginEditing(_ a: Annotation, isNew: Bool) {
        editingDraft = a
        editingExistingID = isNew ? nil : a.id
        selectedID = isNew ? nil : a.id

        let container = NSView()
        container.wantsLayer = true
        let field = NSTextField(string: a.text)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.placeholderString = "Type…"
        field.delegate = self
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        container.addSubview(field)
        addSubview(container)
        textContainer = container
        textField = field
        styleTextField()
        layoutTextField()
        window?.makeFirstResponder(field)
        needsDisplay = true
    }

    private func styleTextField() {
        guard let a = editingDraft, let field = textField, let container = textContainer else { return }
        container.layer?.backgroundColor = a.filled ? a.color.cgColor : NSColor.black.withAlphaComponent(0.25).cgColor
        container.layer?.cornerRadius = a.fontSize * 0.3 * zoom
        container.layer?.borderWidth = a.filled ? 0 : 1
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.6).cgColor
        field.textColor = a.filled ? Renderer.contrasting(a.color) : a.color
        field.font = NSFont.systemFont(ofSize: a.fontSize * zoom, weight: .bold)
    }

    private func layoutTextField() {
        guard let a = editingDraft, let field = textField, let container = textContainer else { return }
        styleTextField()
        let text = field.stringValue.isEmpty ? "Type…" : field.stringValue
        let size = Renderer.textBoxSize(text: text, fontSize: a.fontSize)
        let pad = Renderer.textPadding(a.fontSize)
        let origin = toView(a.start)
        container.frame = CGRect(x: origin.x, y: origin.y,
                                 width: size.width * zoom + 16, height: size.height * zoom)
        field.frame = CGRect(x: pad.width * zoom - 2, y: pad.height * zoom - 1,
                             width: (size.width - pad.width * 2) * zoom + 16,
                             height: (size.height - pad.height * 2) * zoom + 2)
    }

    func controlTextDidChange(_ obj: Notification) { layoutTextField() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:))
            || commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            commitTextEditing()
            window?.makeFirstResponder(self)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) { commitTextEditing() }

    func commitTextEditing() {
        guard let field = textField, var a = editingDraft else { return }
        // Clear state first: removing the field re-enters controlTextDidEndEditing.
        textField = nil
        editingDraft = nil
        let existing = editingExistingID
        editingExistingID = nil
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        textContainer?.removeFromSuperview()
        textContainer = nil

        if let id = existing, let i = annotations.firstIndex(where: { $0.id == id }) {
            if text.isEmpty {
                pushUndo()
                annotations.remove(at: i)
                selectedID = nil
            } else {
                pushUndo()
                annotations[i].text = text
                annotations[i].color = a.color
                annotations[i].fontSize = a.fontSize
                annotations[i].filled = a.filled
                selectedID = id
            }
        } else if !text.isEmpty {
            a.text = text
            pushUndo()
            annotations.append(a)
            selectedID = a.id
        }
        needsDisplay = true
    }
}
