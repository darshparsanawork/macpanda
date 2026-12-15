import AppKit
import UniformTypeIdentifiers
import Vision

/// Clipboard, file and OCR output.
enum Output {
    /// PNG tagged with the right DPI (144 on Retina) so it pastes at the correct visual size.
    static func pngData(_ img: CGImage, scale: CGFloat) -> Data? {
        encode(img, scale: scale, format: .png)
    }

    /// ImageIO encoder: streams straight from the CGImage (no intermediate NSBitmapImageRep copy).
    static func encode(_ img: CGImage, scale: CGFloat, format: ImageFormat) -> Data? {
        let data = NSMutableData()
        let type = (format == .png ? UTType.png : UTType.jpeg).identifier as CFString
        guard let dest = CGImageDestinationCreateWithData(data, type, 1, nil) else { return nil }
        var props: [CFString: Any] = [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale]
        if format == .jpeg { props[kCGImageDestinationLossyCompressionQuality] = Prefs.jpegQuality }
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// Puts PNG on the clipboard right away (what browsers, Slack, Figma, Notion… read).
    /// TIFF for older Cocoa apps is produced lazily from the PNG only if an app asks for it,
    /// so copying never holds an uncompressed bitmap in memory.
    static func copyToClipboard(_ img: CGImage, scale: CGFloat) {
        guard let png = pngData(img, scale: scale) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        let provider = LazyTIFFProvider(png: png)
        item.setDataProvider(provider, forTypes: [.tiff])
        LazyTIFFProvider.current = provider
        pb.writeObjects([item])
    }

    static func defaultFileName(date: Date = Date(), ext: String = Prefs.format.ext) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "MacPanda \(f.string(from: date)).\(ext)"
    }

    /// Saves into `folder` with a unique, timestamped name in the preferred format. Returns the file URL.
    @discardableResult
    static func save(_ img: CGImage, scale: CGFloat, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ext = Prefs.format.ext
        let name = defaultFileName(ext: ext)
        var url = folder.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent(name.replacingOccurrences(of: ".\(ext)", with: " (\(n)).\(ext)"))
            n += 1
        }
        try write(img, scale: scale, to: url)
        return url
    }

    /// Format follows the file extension (.jpg/.jpeg → JPEG, anything else → PNG).
    static func write(_ img: CGImage, scale: CGFloat, to url: URL) throws {
        let ext = url.pathExtension.lowercased()
        let format: ImageFormat = (ext == "jpg" || ext == "jpeg") ? .jpeg : .png
        guard let data = encode(img, scale: scale, format: format) else {
            throw NSError(domain: "MacPanda", code: 1, userInfo: [NSLocalizedDescriptionKey: "Image encoding failed."])
        }
        try data.write(to: url, options: .atomic)
    }

    /// Temp file for drag-and-drop. Old ones are cleaned up on launch.
    static func writeTemp(_ img: CGImage, scale: CGFloat) throws -> URL {
        let dir = tempDir
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(defaultFileName(ext: "png"))
        try write(img, scale: scale, to: url)
        return url
    }

    static var tempDir: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("MacPanda", isDirectory: true)
    }

    static func cleanTemp() {
        try? FileManager.default.removeItem(at: tempDir)
    }

    /// OCR (see OCR.swift), result delivered on the main actor.
    static func recognizeText(in img: CGImage, completion: @escaping @MainActor (OCR.Result) -> Void) {
        Task.detached(priority: .userInitiated) {
            let r = await OCR.recognize(img)
            await MainActor.run { completion(r) }
        }
    }
}

/// Converts the clipboard PNG to TIFF only when a paste target requests it.
final class LazyTIFFProvider: NSObject, NSPasteboardItemDataProvider {
    nonisolated(unsafe) static var current: LazyTIFFProvider?
    private let png: Data

    init(png: Data) { self.png = png }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .tiff, let rep = NSBitmapImageRep(data: png),
              let tiff = rep.tiffRepresentation(using: .lzw, factor: 0) else { return }
        item.setData(tiff, forType: .tiff)
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
        if LazyTIFFProvider.current === self { LazyTIFFProvider.current = nil }
    }
}

// MARK: - Memory

enum Memory {
    /// The number Activity Monitor shows in its "Memory" column.
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    /// Returns freed malloc pages to the OS immediately (instead of on memory pressure).
    static func relieve() {
        malloc_zone_pressure_relief(nil, 0)
    }
}

// MARK: - Toast

/// Small HUD that confirms an action ("Copied to clipboard") and fades away.
@MainActor
enum Toast {
    private static var panel: NSPanel?
    private static var onClick: (@MainActor () -> Void)?
    private static var generation = 0

    static func show(_ message: String, symbol: String, swatch: NSColor? = nil, detail: String? = nil,
                     duration: Double? = nil, onClick: (@MainActor () -> Void)? = nil) {
        panel?.orderOut(nil)
        panel = nil
        generation += 1
        let myGeneration = generation
        Toast.onClick = onClick

        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        var views: [NSView] = []
        if let swatch {
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.backgroundColor = swatch.cgColor
            dot.layer?.cornerRadius = 7
            dot.layer?.borderWidth = 1
            dot.layer?.borderColor = NSColor.white.withAlphaComponent(0.6).cgColor
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.widthAnchor.constraint(equalToConstant: 14).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 14).isActive = true
            views.append(dot)
        } else {
            let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
            icon.contentTintColor = .white
            icon.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
            views.append(icon)
        }
        if let detail, !detail.isEmpty {
            let d = NSTextField(wrappingLabelWithString: detail)
            d.font = .systemFont(ofSize: 11.5)
            d.textColor = NSColor.white.withAlphaComponent(0.75)
            d.maximumNumberOfLines = 3
            d.preferredMaxLayoutWidth = 420
            let col = NSStackView(views: [label, d])
            col.orientation = .vertical
            col.alignment = .leading
            col.spacing = 3
            views.append(col)
        } else {
            views.append(label)
        }
        let stack = NSStackView(views: views)
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 16)

        let fx = NSVisualEffectView()
        fx.material = .hudWindow
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 12
        fx.layer?.masksToBounds = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: fx.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: fx.trailingAnchor),
            stack.topAnchor.constraint(equalTo: fx.topAnchor),
            stack.bottomAnchor.constraint(equalTo: fx.bottomAnchor),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
        ])
        let size = stack.fittingSize

        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .statusBar
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.ignoresMouseEvents = onClick == nil
        p.contentView = fx
        if onClick != nil {
            fx.addGestureRecognizer(NSClickGestureRecognizer(target: ToastClickTarget.shared,
                                                             action: #selector(ToastClickTarget.clicked)))
        }

        let screen = NSScreen.underMouse.visibleFrame
        p.setFrameOrigin(NSPoint(x: screen.midX - size.width / 2, y: screen.minY + 90))
        p.alphaValue = 0
        p.orderFrontRegardless()
        panel = p

        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; p.animator().alphaValue = 1 }
        let seconds = duration ?? (onClick == nil ? 1.4 : 2.6)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard myGeneration == generation else { return }
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0.3
            p.animator().alphaValue = 0
            NSAnimationContext.endGrouping()
            try? await Task.sleep(nanoseconds: 320_000_000)
            if myGeneration == generation {
                p.orderOut(nil)
                panel = nil
            }
        }
    }

    fileprivate static func handleClick() {
        onClick?()
        panel?.orderOut(nil)
    }
}

private final class ToastClickTarget: NSObject {
    static let shared = ToastClickTarget()
    @MainActor @objc func clicked() { Toast.handleClick() }
}

// MARK: - Pin

/// Floating always-on-top copy of a screenshot. Drag to move, scroll to fade, Esc / double-click to close.
final class PinPanel: NSPanel {
    private static var pins: Set<PinPanel> = []
    private var image: CGImage?
    private var scale: CGFloat = 2

    override var canBecomeKey: Bool { true }

    static func pin(_ img: CGImage, scale: CGFloat, near frame: NSRect?) {
        var size = NSSize(width: CGFloat(img.width) / scale, height: CGFloat(img.height) / scale)
        // Pin on the display the editor was on (or under the pointer), sized to that display.
        let visible = (frame.map { NSScreen.best(for: $0) } ?? NSScreen.underMouse).visibleFrame
        let fit = min(1, visible.width * 0.6 / size.width, visible.height * 0.6 / size.height)
        size = NSSize(width: size.width * fit, height: size.height * fit)
        let origin = frame.map { NSPoint(x: $0.midX - size.width / 2, y: $0.midY - size.height / 2) }
            ?? NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)

        let p = PinPanel(contentRect: NSRect(origin: origin, size: size),
                         styleMask: [.borderless, .nonactivatingPanel, .resizable],
                         backing: .buffered, defer: false)
        p.image = img
        p.scale = scale
        p.configure(size: size)
        pins.insert(p)
        p.makeKeyAndOrderFront(nil)
    }

    private func configure(size: NSSize) {
        guard let image else { return }
        level = .floating
        isMovableByWindowBackground = true
        hasShadow = true
        isOpaque = false
        backgroundColor = .clear
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentAspectRatio = size

        let view = NSImageView(image: NSImage(cgImage: image, size: size))
        view.imageScaling = .scaleProportionallyUpOrDown
        view.wantsLayer = true
        view.layer?.cornerRadius = 6
        view.layer?.masksToBounds = true
        view.layer?.borderWidth = 1
        view.layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        contentView = view

        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copyImage), keyEquivalent: "c").target = self
        menu.addItem(withTitle: "Save", action: #selector(saveImage), keyEquivalent: "s").target = self
        menu.addItem(withTitle: "Edit", action: #selector(editImage), keyEquivalent: "e").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Close", action: #selector(closePin), keyEquivalent: "w").target = self
        view.menu = menu
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { closePin() } else { super.mouseDown(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        alphaValue = min(1, max(0.2, alphaValue + event.scrollingDeltaY * 0.01))
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { closePin() } else { super.keyDown(with: event) }
    }

    @objc func copy(_ sender: Any?) { copyImage() }

    @objc private func copyImage() {
        guard let image else { return }
        Output.copyToClipboard(image, scale: scale)
        Toast.show("Copied to clipboard", symbol: "doc.on.clipboard")
    }

    @objc private func saveImage() {
        guard let image else { return }
        if let url = try? Output.save(image, scale: scale, in: Prefs.saveFolder) {
            Toast.show("Saved to \(url.deletingLastPathComponent().lastPathComponent)", symbol: "checkmark.circle.fill",
                       onClick: { NSWorkspace.shared.activateFileViewerSelecting([url]) })
        }
    }

    @objc private func editImage() {
        guard let image else { return }
        EditorController.show(image: image, scale: scale, on: screen)
        closePin()
    }

    @objc private func closePin() {
        orderOut(nil)
        contentView = nil
        image = nil
        PinPanel.pins.remove(self)
    }
}
