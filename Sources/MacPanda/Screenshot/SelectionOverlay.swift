import AppKit
import QuartzCore

/// Borderless, non-activating panel that can still take key events (Esc / Return / Space)
/// without stealing activation from the app you're capturing.
final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

enum OverlayMode { case area, text, color }

enum OverlayResult {
    /// Cropped image (independent copy) and the selected rect in screen-local points.
    case image(CGImage, CGRect)
    case color(NSColor)
}

/// Shows the frozen screen, lets the user drag a region (or click a window / pick a pixel),
/// then hands back the result and frees the full-screen bitmap immediately.
@MainActor
final class SelectionOverlay {
    private static var active: SelectionOverlay?
    static var isActive: Bool { active != nil }
    static func cancelActive() { active?.finish(nil) }

    private let panel: OverlayPanel
    private let view: SelectionView
    private var capture: Capture?
    private let mode: OverlayMode
    private let completion: @MainActor (OverlayResult) -> Void

    static func present(_ capture: Capture, mode: OverlayMode = .area,
                        completion: @escaping @MainActor (OverlayResult) -> Void) {
        guard active == nil else { return }
        let overlay = SelectionOverlay(capture: capture, mode: mode, completion: completion)
        active = overlay
        overlay.show()
    }

    private init(capture: Capture, mode: OverlayMode, completion: @escaping @MainActor (OverlayResult) -> Void) {
        self.capture = capture
        self.mode = mode
        self.completion = completion
        let frame = capture.screen.frame
        panel = OverlayPanel(contentRect: frame,
                             styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = true
        panel.backgroundColor = .black
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        view = SelectionView(frame: NSRect(origin: .zero, size: frame.size), capture: capture, mode: mode,
                             windowRects: mode == .color ? [] : SelectionOverlay.windowRects(on: capture.screen))
        panel.contentView = view
        view.onFinish = { [weak self] rect in self?.finish(rect) }
    }

    private func show() {
        guard let capture else { return }
        panel.setFrame(capture.screen.frame, display: false)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
        view.syncToMouse()
        NSCursor.crosshair.set()
    }

    private func finish(_ rect: CGRect?) {
        guard let capture else { return }
        let result: OverlayResult?
        if let rect {
            switch mode {
            case .color:
                // Same truncation as the live label, so the copied color is the one shown.
                let p = CGPoint(x: floor(rect.minX * capture.scale),
                                y: floor((view.bounds.height - rect.minY) * capture.scale))
                result = ImageUtil.color(at: p, in: capture.image).map { .color($0) }
            case .area, .text:
                result = crop(rect, in: capture).map { .image($0, rect) }
            }
        } else {
            result = nil
        }

        // Tear down and drop every reference to the full-screen bitmap before continuing.
        panel.orderOut(nil)
        view.releaseImages()
        panel.contentView = nil
        self.capture = nil
        SelectionOverlay.active = nil
        if let result { completion(result) }
        DispatchQueue.main.async { Memory.relieve() }
    }

    /// View rect (points, bottom-left origin) → image pixels (top-left origin).
    private func pixelRect(_ rect: CGRect, in capture: Capture) -> CGRect {
        let s = capture.scale
        let h = view.bounds.height
        return CGRect(x: (rect.minX * s).rounded(), y: ((h - rect.maxY) * s).rounded(),
                      width: max(1, (rect.width * s).rounded()), height: max(1, (rect.height * s).rounded()))
    }

    private func crop(_ rect: CGRect, in capture: Capture) -> CGImage? {
        let full = CGRect(x: 0, y: 0, width: capture.image.width, height: capture.image.height)
        let clipped = pixelRect(rect, in: capture).intersection(full)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return nil }
        return ImageUtil.detachedCrop(capture.image, to: clipped)
    }

    /// On-screen app windows (front-to-back) in this screen's view coordinates, for click-to-capture.
    private static func windowRects(on screen: NSScreen) -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return [] }
        let mainHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let myPID = Int(ProcessInfo.processInfo.processIdentifier)
        let screenBounds = CGRect(origin: .zero, size: screen.frame.size)
        var out: [CGRect] = []
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int) != myPID,
                  ((info[kCGWindowAlpha as String] as? Double) ?? 1) > 0.01,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let q = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  q.width >= 40, q.height >= 40 else { continue }
            // Quartz global (top-left origin) → Cocoa global (bottom-left) → this screen's local coords.
            let cocoa = CGRect(x: q.minX, y: mainHeight - q.maxY, width: q.width, height: q.height)
            let local = cocoa.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
            let clipped = local.intersection(screenBounds)
            if !clipped.isNull, clipped.width >= 20, clipped.height >= 20 { out.append(clipped) }
        }
        return out
    }
}

/// Layer-backed so that moving the mouse never redraws the (huge) frozen screenshot:
/// the image is a static GPU texture; only tiny layers move.
final class SelectionView: NSView {
    var onFinish: (@MainActor (CGRect?) -> Void)?

    private var capture: Capture?
    private let mode: OverlayMode
    private let windowRects: [CGRect]
    private let scale: CGFloat
    private let showLoupe = Prefs.showLoupe

    private let imageLayer = CALayer()
    private let dimLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let hLine = CALayer()
    private let vLine = CALayer()
    private let loupe = CALayer()
    private let loupeCenter = CALayer()
    private let labelBG = CALayer()
    private let label = CATextLayer()
    private let hintBG = CALayer()
    private let hint = CATextLayer()

    private var cursor: CGPoint = .zero
    private var lastCursor: CGPoint = .zero
    private var start: CGPoint?
    private var selection: CGRect?
    private var hoverWindow: CGRect?
    private var dragging = false
    private var spaceHeld = false
    private var trackingArea: NSTrackingArea?

    private let loupePixels = 15
    private let loupeSize: CGFloat = 120

    init(frame: NSRect, capture: Capture, mode: OverlayMode, windowRects: [CGRect]) {
        self.capture = capture
        self.mode = mode
        self.windowRects = windowRects
        self.scale = capture.scale
        super.init(frame: frame)
        layer = CALayer()          // layer-hosting view: we own the layer tree
        wantsLayer = true
        setupLayers(capture.image)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func releaseImages() {
        imageLayer.contents = nil
        loupe.contents = nil
        capture = nil
    }

    // MARK: Layers

    private func setupLayers(_ image: CGImage) {
        guard let root = layer else { return }
        let s = scale
        root.backgroundColor = NSColor.black.cgColor

        imageLayer.frame = bounds
        imageLayer.contents = image
        imageLayer.contentsGravity = .resize
        imageLayer.magnificationFilter = .nearest
        root.addSublayer(imageLayer)

        dimLayer.frame = bounds
        dimLayer.fillRule = .evenOdd
        dimLayer.fillColor = NSColor.black.withAlphaComponent(mode == .color ? 0 : 0.38).cgColor
        root.addSublayer(dimLayer)

        borderLayer.frame = bounds
        borderLayer.fillColor = nil
        borderLayer.lineWidth = 1
        root.addSublayer(borderLayer)

        for line in [hLine, vLine] {
            line.backgroundColor = NSColor.white.withAlphaComponent(0.55).cgColor
            root.addSublayer(line)
        }

        loupe.bounds = CGRect(x: 0, y: 0, width: loupeSize, height: loupeSize)
        loupe.magnificationFilter = .nearest
        loupe.contentsGravity = .resize
        loupe.cornerRadius = loupeSize / 2
        loupe.masksToBounds = true
        loupe.borderWidth = 2
        loupe.borderColor = NSColor.white.cgColor
        loupe.backgroundColor = NSColor.black.cgColor
        let cell = loupeSize / CGFloat(loupePixels)
        loupeCenter.frame = CGRect(x: (loupeSize - cell) / 2, y: (loupeSize - cell) / 2, width: cell, height: cell)
        loupeCenter.borderWidth = 1
        loupeCenter.borderColor = NSColor.systemRed.cgColor
        loupe.addSublayer(loupeCenter)
        loupe.isHidden = !showLoupe && mode != .color
        root.addSublayer(loupe)

        for (bg, text) in [(labelBG, label), (hintBG, hint)] {
            bg.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
            bg.cornerRadius = 5
            text.contentsScale = s
            text.alignmentMode = .center
            bg.addSublayer(text)
            root.addSublayer(bg)
        }
        root.sublayers?.forEach { $0.contentsScale = s }

        switch mode {
        case .area: setHint("Drag to select  ·  Click a window  ·  Space+drag to move  ·  ⏎ Full screen  ·  esc Cancel")
        case .text: setHint("Select the text to copy  ·  esc Cancel")
        case .color: setHint("Click to copy the color  ·  esc Cancel")
        }
        hintBG.isHidden = !Prefs.showHint
    }

    private func attributed(_ s: String, size: CGFloat = 11, color: NSColor = .white) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
            .foregroundColor: color,
        ])
    }

    private func setHint(_ s: String) {
        let a = attributed(s, size: 12)
        let size = a.size()
        hint.string = a
        hint.frame = CGRect(x: 10, y: 6, width: ceil(size.width), height: ceil(size.height))
        hintBG.frame = CGRect(x: (bounds.width - size.width - 20) / 2,
                              y: bounds.height - size.height - 12 - 60,
                              width: ceil(size.width) + 20, height: ceil(size.height) + 12)
    }

    // MARK: Updates

    func syncToMouse() {
        guard let window else { return }
        let p = NSEvent.mouseLocation
        cursor = CGPoint(x: p.x - window.frame.minX, y: p.y - window.frame.minY)
        hoverWindow = windowRects.first { $0.contains(cursor) }
        update()
    }

    private func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
    private func snap(_ p: CGPoint) -> CGPoint { CGPoint(x: snap(p.x), y: snap(p.y)) }

    private func update() {
        guard let image = capture?.image else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let s = scale
        let hole = selection ?? (dragging ? nil : hoverWindow)

        let dim = CGMutablePath()
        dim.addRect(bounds)
        if let hole { dim.addRect(hole) }
        dimLayer.path = dim

        if let hole {
            borderLayer.path = CGPath(rect: hole.insetBy(dx: -0.5, dy: -0.5), transform: nil)
            let isWindow = selection == nil
            borderLayer.strokeColor = (isWindow ? NSColor.systemBlue : NSColor.white).cgColor
            borderLayer.lineWidth = isWindow ? 2 : 1
        } else {
            borderLayer.path = nil
        }

        let px = 1 / s
        hLine.frame = CGRect(x: 0, y: snap(cursor.y), width: bounds.width, height: px)
        vLine.frame = CGRect(x: snap(cursor.x), y: 0, width: px, height: bounds.height)

        // Loupe: a nearest-neighbour zoom of the pixels around the cursor.
        let ix = Int(cursor.x * s), iy = Int((bounds.height - cursor.y) * s)
        var lx = cursor.x + 24, ly = cursor.y - 24 - loupeSize
        if lx + loupeSize > bounds.width { lx = cursor.x - 24 - loupeSize }
        if ly < 0 { ly = cursor.y + 24 }
        if !loupe.isHidden {
            let half = loupePixels / 2
            loupe.contents = image.cropping(to: CGRect(x: ix - half, y: iy - half, width: loupePixels, height: loupePixels))
            loupe.frame = CGRect(x: lx, y: ly, width: loupeSize, height: loupeSize)
        } else {
            lx = cursor.x + 16; ly = cursor.y - 16 - 24
        }

        // Label: selection size in real pixels, cursor position, or color.
        let text: String
        var bg = NSColor.black.withAlphaComponent(0.78)
        var fg = NSColor.white
        if mode == .color {
            let c = ImageUtil.color(at: CGPoint(x: ix, y: iy), in: image) ?? .black
            text = "\(ImageUtil.hex(c))  \(ix), \(iy)"
            bg = c
            fg = Renderer.contrasting(c)
        } else if let r = selection {
            text = "\(Int((r.width * s).rounded())) × \(Int((r.height * s).rounded()))"
        } else if let w = hoverWindow, !dragging {
            text = "\(Int((w.width * s).rounded())) × \(Int((w.height * s).rounded()))"
        } else {
            text = "\(ix), \(iy)"
        }
        let a = attributed(text, color: fg)
        let ts = a.size()
        label.string = a
        label.frame = CGRect(x: 6, y: 3, width: ceil(ts.width), height: ceil(ts.height))
        labelBG.backgroundColor = bg.cgColor
        let lw = ceil(ts.width) + 12, lh = ceil(ts.height) + 6
        let lsz = loupe.isHidden ? 0 : loupeSize
        var labelOrigin = CGPoint(x: lx + (lsz - lw) / 2, y: ly - lh - 6)
        if labelOrigin.y < 0 { labelOrigin.y = ly + lsz + 6 }
        labelBG.frame = CGRect(origin: labelOrigin, size: CGSize(width: lw, height: lh))

        if Prefs.showHint { hintBG.isHidden = dragging || selection != nil }
    }

    // MARK: Mouse & keys

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let t = NSTrackingArea(rect: bounds,
                               options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingArea = t
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    override func mouseMoved(with event: NSEvent) {
        cursor = convert(event.locationInWindow, from: nil)
        hoverWindow = windowRects.first { $0.contains(cursor) }
        NSCursor.crosshair.set()
        update()
    }

    override func mouseDown(with event: NSEvent) {
        cursor = convert(event.locationInWindow, from: nil)
        lastCursor = cursor
        start = snap(cursor)
        dragging = false
        selection = nil
        update()
    }

    override func mouseDragged(with event: NSEvent) {
        cursor = convert(event.locationInWindow, from: nil)
        defer { lastCursor = cursor }
        guard mode != .color, var start else { return }
        if !dragging, hypot(cursor.x - start.x, cursor.y - start.y) > 3 { dragging = true }
        if dragging {
            if spaceHeld {   // Space held: move the whole selection instead of resizing it
                start = CGPoint(x: start.x + cursor.x - lastCursor.x, y: start.y + cursor.y - lastCursor.y)
                self.start = start
            }
            var end = snap(CGPoint(x: min(max(cursor.x, 0), bounds.width),
                                   y: min(max(cursor.y, 0), bounds.height)))
            if event.modifierFlags.contains(.shift) {           // ⇧ = square
                let side = max(abs(end.x - start.x), abs(end.y - start.y))
                end = CGPoint(x: start.x + (end.x >= start.x ? side : -side),
                              y: start.y + (end.y >= start.y ? side : -side))
            }
            let s = snap(start)
            selection = CGRect(x: min(s.x, end.x), y: min(s.y, end.y),
                               width: abs(end.x - s.x), height: abs(end.y - s.y))
                .intersection(bounds)
        }
        update()
    }

    override func mouseUp(with event: NSEvent) {
        defer { start = nil; dragging = false }
        if mode == .color {
            onFinish?(CGRect(origin: cursor, size: .zero))
            return
        }
        if dragging, let sel = selection, sel.width >= 2, sel.height >= 2 {
            onFinish?(sel)
        } else if !dragging, let w = hoverWindow {
            onFinish?(w)
        } else if !dragging {
            onFinish?(bounds)
        } else {
            selection = nil
            update()
        }
    }

    override func rightMouseDown(with event: NSEvent) { onFinish?(nil) }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onFinish?(nil)                                // esc
        case 36, 76: if mode != .color { onFinish?(bounds) }   // return → full screen
        case 49: spaceHeld = true                              // space
        default: super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceHeld = false } else { super.keyUp(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { onFinish?(nil) }
}
