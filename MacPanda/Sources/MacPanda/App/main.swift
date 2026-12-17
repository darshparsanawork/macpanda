import AppKit

// MacPanda — a free, native toolbox for macOS: Screenshot Tool, File Tools, and more to come.
// Menu-bar (accessory) app; the Dashboard window holds every tool's settings.

MainActor.assumeIsolated {
    let delegate = AppDelegate()
    let app = NSApplication.shared
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
