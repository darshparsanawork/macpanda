import AppKit
import UniformTypeIdentifiers

/// The Screenshot Tool module: every capture flow (area, full screen, OCR, color, repeat, delayed).
@MainActor
final class ScreenshotTool {
    static let shared = ScreenshotTool()
    private var busy = false

    func run(_ action: Action) {
        guard Modules.isEnabled(.screenshot) else { return }
        guard !busy, !SelectionOverlay.isActive else { return }
        guard ensurePermission() else { return }
        switch action {
        case .area: capture(mode: .area)
        case .text: capture(mode: .text)
        case .colorPicker: capture(mode: .color)
        case .fullscreen: captureFullScreen()
        case .repeatArea: repeatLastArea()
        case .delayedArea: delayedArea()
        default: break
        }
    }

    /// Freezes every display (the one under the pointer first) and lets the user select on any of them.
    private func capture(mode: OverlayMode) {
        busy = true
        let t0 = DispatchTime.now().uptimeNanoseconds
        Task { @MainActor in
            defer { busy = false }
            do {
                let caps = try await ScreenCapturer.shared.captureAll()
                Log.event("captured \(caps.count) display(s) [\(caps.map { "\($0.image.width)x\($0.image.height)" }.joined(separator: ", "))] in \(Log.ms(since: t0))")
                SelectionOverlay.present(caps, mode: mode) { [weak self] result in
                    switch result {
                    case let .image(img, rect, screen, scale):
                        if mode == .text {
                            Toast.show("Reading text…", symbol: "text.viewfinder", duration: 6)
                            Output.recognizeText(in: img) { OCR.deliver($0) }
                        } else {
                            Prefs.lastArea = (screen.displayID, rect)
                            self?.deliver(img, scale: scale, screen: screen)
                        }
                    case let .color(c):
                        let hex = ImageUtil.hex(c)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(hex, forType: .string)
                        Toast.show("Copied \(hex)", symbol: "eyedropper", swatch: c,
                                   detail: Self.colorDetail(c))
                    }
                }
                Log.event("overlay visible \(Log.ms(since: t0)) after hotkey")
            } catch {
                captureFailed(error)
            }
        }
    }

    private static func colorDetail(_ c: NSColor) -> String {
        guard let s = c.usingColorSpace(.sRGB) else { return "" }
        let r = Int((s.redComponent * 255).rounded()), g = Int((s.greenComponent * 255).rounded()), b = Int((s.blueComponent * 255).rounded())
        return "rgb(\(r), \(g), \(b))"
    }

    private func captureFullScreen() {
        busy = true
        let screen = NSScreen.underMouse
        let t0 = DispatchTime.now().uptimeNanoseconds
        Task { @MainActor in
            defer { busy = false }
            do {
                let cap = try await ScreenCapturer.shared.capture(screen: screen)
                Log.event("captured full screen \(cap.image.width)x\(cap.image.height) in \(Log.ms(since: t0))")
                deliver(cap.image, scale: cap.scale, screen: cap.screen)
                Log.event("full-screen editor shown \(Log.ms(since: t0)) after hotkey")
            } catch {
                captureFailed(error)
            }
        }
    }

    private func repeatLastArea() {
        guard let last = Prefs.lastArea,
              let screen = NSScreen.screens.first(where: { $0.displayID == last.displayID }) else {
            capture(mode: .area)
            return
        }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let cap = try await ScreenCapturer.shared.capture(screen: screen)
                let s = cap.scale, h = screen.frame.height, r = last.rect
                let px = CGRect(x: (r.minX * s).rounded(), y: ((h - r.maxY) * s).rounded(),
                                width: (r.width * s).rounded(), height: (r.height * s).rounded())
                    .intersection(CGRect(x: 0, y: 0, width: cap.image.width, height: cap.image.height))
                guard let img = ImageUtil.detachedCrop(cap.image, to: px) else { return }
                deliver(img, scale: s, screen: screen)
            } catch {
                captureFailed(error)
            }
        }
    }

    private func delayedArea() {
        busy = true
        Task { @MainActor in
            for n in stride(from: 3, through: 1, by: -1) {
                Toast.show("Capturing in \(n)…", symbol: "timer", duration: 0.9)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            busy = false
            capture(mode: .area)
        }
    }

    /// Applies the "After capture" preference.
    private func deliver(_ img: CGImage, scale: CGFloat, screen: NSScreen) {
        playShutter()
        switch Prefs.afterCapture {
        case .editor:
            EditorController.show(image: img, scale: scale, on: screen)
        case .copy:
            Output.copyToClipboard(img, scale: scale)
            Toast.show("Copied to clipboard", symbol: "doc.on.clipboard")
            LastCapture.store(img, scale: scale, annotations: [])
        case .save, .copyAndSave:
            if Prefs.afterCapture == .copyAndSave { Output.copyToClipboard(img, scale: scale) }
            do {
                let url = try Output.save(img, scale: scale, in: Prefs.saveFolder)
                Toast.show(Prefs.afterCapture == .copyAndSave ? "Copied & saved" : "Saved to \(url.deletingLastPathComponent().lastPathComponent)",
                           symbol: "checkmark.circle.fill",
                           onClick: { NSWorkspace.shared.activateFileViewerSelecting([url]) })
            } catch {
                Toast.show("Couldn't save: \(error.localizedDescription)", symbol: "xmark.octagon")
            }
            LastCapture.store(img, scale: scale, annotations: [])
        }
    }

    private func playShutter() {
        guard Prefs.playSound else { return }
        let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        (NSSound(contentsOfFile: path, byReference: true) ?? NSSound(named: "Tink"))?.play()
    }

    private func captureFailed(_ error: Error) {
        if !CGPreflightScreenCaptureAccess() {
            showPermissionHelp()
        } else {
            Toast.show("Capture failed: \(error.localizedDescription)", symbol: "xmark.octagon", duration: 3)
        }
    }

    func ensurePermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        CGRequestScreenCaptureAccess()   // registers the app in System Settings (and prompts the first time)
        showPermissionHelp()
        return false
    }

    func showPermissionHelp() {
        if CGPreflightScreenCaptureAccess() {
            Toast.show("Screen Recording is allowed", symbol: "checkmark.shield")
            return
        }
        CGRequestScreenCaptureAccess()
        let a = NSAlert()
        a.messageText = "Allow Screen Recording"
        a.informativeText = """
        The Screenshot Tool needs Screen Recording permission. macOS calls a screenshot a very short recording. Nothing is ever recorded or uploaded; everything stays on your Mac.

        1. Open System Settings → Privacy & Security → Screen & System Audio Recording
        2. Turn on \(Config.appName)
        3. Click "Relaunch" (macOS applies the permission after the app restarts)
        """
        a.addButton(withTitle: "Open System Settings")
        a.addButton(withTitle: "Relaunch")
        a.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        switch a.runModal() {
        case .alertFirstButtonReturn:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        case .alertSecondButtonReturn:
            AppDelegate.relaunch()
        default:
            break
        }
    }

    func reopenLast() {
        guard let img = LastCapture.load() else { return }
        EditorController.show(image: img, scale: LastCapture.scale, on: nil, annotations: LastCapture.annotations)
    }

    func openImage() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic, .gif, .bmp]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openImage(url)
    }

    func openImage(_ url: URL) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }
        // Treat ≥144 DPI images as Retina so annotation sizes look right.
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let dpi = (props?[kCGImagePropertyDPIWidth] as? Double) ?? 72
        EditorController.show(image: img, scale: dpi >= 144 ? 2 : 1, on: nil)
    }
}
