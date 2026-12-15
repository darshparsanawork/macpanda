import AppKit
import ScreenCaptureKit

/// A frozen, full-resolution image of one display.
struct Capture {
    let image: CGImage
    let screen: NSScreen
    /// Image pixels per screen point (2.0 on Retina).
    let scale: CGFloat
}

enum CaptureError: LocalizedError {
    case displayNotFound
    var errorDescription: String? { "Could not find the display to capture." }
}

/// Grabs the screen with ScreenCaptureKit's single-frame API (no stream, no recording).
@MainActor
final class ScreenCapturer {
    static let shared = ScreenCapturer()

    /// Cached shareable content: fetching it is the slowest part of a capture (~30-80 ms),
    /// so we keep a warm copy and refresh it in the background after every shot.
    private var cached: SCShareableContent?
    private var refreshing = false

    func prewarm() {
        Task {
            await refresh()
            // The first grab of a session is ~3× slower (pipeline spin-up): do a tiny one now.
            if #available(macOS 15.2, *) {
                _ = try? await SCScreenshotManager.captureImage(in: CGRect(x: 0, y: 0, width: 2, height: 2))
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.cached = nil
                await self?.refresh()
            }
        }
    }

    private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        cached = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    private func content(fresh: Bool) async throws -> SCShareableContent {
        if !fresh, let c = cached { return c }
        let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        cached = c
        return c
    }

    /// Every connected display, captured in parallel. The display under the pointer comes first.
    /// If a secondary display fails (e.g. it's asleep), the others are still returned.
    func captureAll() async throws -> [Capture] {
        let primary = NSScreen.underMouse
        let others = NSScreen.screens.filter { $0.displayID != primary.displayID }
        let first = try await capture(screen: primary)
        guard !others.isEmpty else { return [first] }
        var rest: [Capture] = []
        await withTaskGroup(of: Capture?.self) { group in
            for s in others { group.addTask { try? await self.capture(screen: s) } }
            for await c in group { if let c { rest.append(c) } }
        }
        return [first] + rest
    }

    func capture(screen: NSScreen) async throws -> Capture {
        // Fast path (~16 ms on Apple silicon): grab the display's rect directly. Only valid when
        // none of our own windows are on screen, since this path can't exclude them.
        if #available(macOS 15.2, *), !AppWindows.hasVisibleWindows {
            let rect = CGDisplayBounds(screen.displayID)   // global display coords, top-left origin
            let image = try await SCScreenshotManager.captureImage(in: rect)
            let scale = max(1, (CGFloat(image.width) / screen.frame.width).rounded())
            return Capture(image: image, screen: screen, scale: scale)
        }
        // Filtered path: fresh content so our editors / pins / toasts are excluded from the shot.
        var content = try await self.content(fresh: AppWindows.hasVisibleWindows)
        var display = content.displays.first(where: { $0.displayID == screen.displayID })
        if display == nil {
            content = try await self.content(fresh: true)
            display = content.displays.first(where: { $0.displayID == screen.displayID })
        }
        guard let display else { throw CaptureError.displayNotFound }

        let myPID = ProcessInfo.processInfo.processIdentifier
        let mine = content.applications.filter { $0.processID == myPID }
        let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])

        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.width = Int((filter.contentRect.width * scale).rounded())
        config.height = Int((filter.contentRect.height * scale).rounded())
        config.showsCursor = false
        config.captureResolution = .best

        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        Task { await refresh() }
        return Capture(image: image, screen: screen, scale: scale)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }

    static var underMouse: NSScreen {
        let p = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens[0]
    }
}

/// Tracks windows we own that should never appear in screenshots.
@MainActor
enum AppWindows {
    /// Any window of ours (editor, pin, settings, toast) on screen, ignoring the menu-bar item.
    static var hasVisibleWindows: Bool {
        NSApp.windows.contains { w in
            w.isVisible && w.alphaValue > 0.01 && !String(describing: type(of: w)).contains("StatusBar")
        }
    }
}
