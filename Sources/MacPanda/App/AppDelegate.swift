import AppKit
import ServiceManagement
import UniformTypeIdentifiers

/// The app's hub: launch sequence, global shortcuts, the 🐼 menu-bar item (left click → panel,
/// right click → classic menu), the `macpanda://` URL scheme, Finder Services and display changes.
/// Each tool lives in its own folder (Screenshot/, FileTools/, LinkCleaner/, Battery/) and is
/// reached through `perform(_:)`.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private(set) static weak var shared: AppDelegate?
    private var statusItem: NSStatusItem!
    private let services = ServiceProvider()
    /// Actions whose shortcut couldn't be registered (taken by another app).
    private(set) var failedShortcuts: Set<Action> = []

    static func perform(_ action: Action) {
        switch action.module {
        case .screenshot: ScreenshotTool.shared.run(action)
        case .fileTools: FileTools.shared.run(action)
        case .battery: Dashboard.show(.battery)
        case .linkCleaner: Dashboard.show(.linkCleaner)
        case .videos: DownloadsWindow.shared.show()
        case .menuBarIcons: action == .searchMenuBar ? PandaBar.show(search: true) : MenuBarManager.shared.toggle()
        case .clipboard: action == .typeClipboard ? ClipHistory.shared.typeClipboard() : ClipboardPanel.shared.toggle()
        case .aiUsage: Dashboard.show(.aiUsage)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        Output.cleanTemp()
        buildMainMenu()
        if let dir = Demo.requested() {
            DispatchQueue.main.async { Demo.run(outputDirectory: dir) }
            return
        }
        if let dir = SelfTest.requested() {
            DispatchQueue.main.async { SelfTest.run(outputDirectory: dir) }
            return
        }
        // Only one MacPanda: a second copy (e.g. the login agent starting while you already
        // opened it) quits quietly with a "success" status so launchd doesn't restart it.
        if LoginItem.handOffToAgent() { exit(0) }
        LoginItem.waitForHandOff()
        if LoginItem.anotherInstanceRunning() {
            Log.event("another MacPanda is running; this copy exits")
            exit(0)
        }
        buildStatusItem()
        NSApp.servicesProvider = services
        NSUpdateDynamicServices()
        registerHotKeys()
        NotificationCenter.default.addObserver(forName: ShortcutStore.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppDelegate.shared?.registerHotKeys() }
        }
        // Start at login / restart after a crash (launch agent), separate menu-bar icons, AI usage bridge.
        LoginItem.sync()
        ExtraStatusItems.shared.sync()
        StatusBridge.syncHelper()
        NotificationCenter.default.addObserver(forName: AIUsage.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ExtraStatusItems.shared.updateAI() }
        }
        NotificationCenter.default.addObserver(forName: Modules.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ExtraStatusItems.shared.sync() }
        }
        if Modules.isEnabled(.aiUsage) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { AIUsage.shared.refreshHistory() }
        }

        // Menu Bar Icons: the ‹ divider sits left of 🐼 (created after it).
        MenuBarManager.shared.sync()
        NotificationCenter.default.addObserver(forName: Modules.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MenuBarManager.shared.sync() }
        }

        // Clipboard history + Link Cleaner share one clipboard watcher that follows their switches.
        PasteboardMonitor.shared.sync()
        NotificationCenter.default.addObserver(forName: Modules.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PasteboardMonitor.shared.sync() }
        }
        if Modules.isEnabled(.clipboard) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
                ClipHistory.shared.pruneNow()
                ClipAI.shared.backfill()   // label anything copied while AI was off
            }
        }
        // Displays plugged in / unplugged / rearranged: pull every MacPanda window back onto a visible display.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                for w in NSApp.windows where w.isVisible && !(w is OverlayPanel) && !String(describing: type(of: w)).contains("Popover") {
                    w.keepOnScreen()
                }
                Log.event("displays changed: \(NSScreen.screens.count) connected")
            }
        }

        if CGPreflightScreenCaptureAccess() { ScreenCapturer.shared.prewarm() }
        if !Setup.resumeIfNeeded() && !Prefs.hasOnboarded {
            Prefs.hasOnboarded = true
            DispatchQueue.main.async { Setup.show(at: .welcome) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Memory.relieve() }
    }

    /// Opening the app again (Spotlight, Launchpad, Finder) while it runs shows the Dashboard.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Dashboard.show(.home)
        return false
    }

    /// macpanda:// commands (Raycast, Alfred, Shortcuts, scripts) and files opened with the app.
    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        if !files.isEmpty { FileTools.shared.open(files) }
        for url in urls where url.scheme == "macpanda" {
            let cmd = (url.host ?? "").lowercased()
            let path = url.path.lowercased()
            Log.event("url command: \(cmd)\(path)")
            switch cmd {
            case "area", "capture": Self.perform(.area)
            case "fullscreen", "full": Self.perform(.fullscreen)
            case "text", "ocr": Self.perform(.text)
            case "color", "picker": Self.perform(.colorPicker)
            case "repeat": Self.perform(.repeatArea)
            case "delayed": Self.perform(.delayedArea)
            case "last", "reopen": ScreenshotTool.shared.reopenLast()
            case "files":
                // From the Finder extension: files/run?do=mp3&path=… runs now; files/choose opens the panel.
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let urls = items.filter { $0.name == "path" }.compactMap { $0.value.map { URL(fileURLWithPath: $0) } }
                let action = items.first { $0.name == "do" }?.value
                if path == "/run", let action { FileTools.shared.quickRun(action, urls) }
                else { FileTools.shared.open(urls, action: action) }
            case "finder": Self.perform(.fileToolsForSelection)
            case "panel", "menubar": showMenuBarPanel()
            case "clipboard": ClipboardPanel.shared.show(query: URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value ?? "")
            case "ai":
                // macpanda://ai/live → turn on live limits for every Claude Code sign-in
                if path == "/live" {
                    for a in AIUsage.shared.visibleAccounts where a.kind == .claudeCode {
                        if let d = a.configDir, let e = StatusBridge.install(configDir: d) { Log.event("live limits failed for \(d): \(e)") }
                    }
                }
                Dashboard.show(.aiUsage)
            case "setup", "onboarding": Setup.show(at: Setup.Step(rawValue: Int(path.dropFirst()) ?? 0) ?? .welcome)
            case "png", "compress":
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                FileTools.shared.quickRun(cmd, items.filter { $0.name == "path" }.compactMap { $0.value.map { URL(fileURLWithPath: $0) } })
            case "dashboard", "settings":
                let page = Dashboard.Page(rawValue: String(path.dropFirst())) ?? .home
                Dashboard.show(page)
            case "videos", "download":
                // macpanda://videos (Downloads window) · macpanda://download?url=https://…
                if let u = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value {
                    _ = VideoDownloader.shared.offer(u)
                } else { DownloadsWindow.shared.show() }
            case "debug":
                if path == "/menubar" { MenuBarProbe.write() }
                if path == "/snap" {
                    // macpanda://debug/snap?page=icons → /tmp/macpanda-snap.png (MacPanda's own Dashboard window)
                    let page = Dashboard.Page(rawValue: URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "page" }?.value ?? "") ?? .home
                    Dashboard.show(page)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        guard let v = Dashboard.windowForTesting?.contentView?.superview ?? Dashboard.windowForTesting?.contentView,
                              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                        v.cacheDisplay(in: v.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/tmp/macpanda-snap.png"))
                    }
                }
            case "bar":
                // macpanda://bar/start|stop|hide|show|toggle (menu bar manager)
                let m = MenuBarManager.shared
                switch path {
                case "/on": Modules.setEnabled(.menuBarIcons, true); m.sync()
                case "/off": Modules.setEnabled(.menuBarIcons, false); m.sync()
                case "/bar": PandaBar.toggle()
                case "/search": PandaBar.show(search: true)
                case "/open":
                    let key = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "key" }?.value ?? ""
                    if let item = MenuBarItems.all().first(where: { $0.key == key }) {
                        m.open(item)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                            try? "open \(key): menuOpen=\(MenuBarManager.someMenuIsOpen()) restricted=\(m.isRestricted) collapsed=\(m.collapsed)".write(toFile: "/tmp/macpanda-click.txt", atomically: true, encoding: .utf8)
                        }
                    }
                case "/showall":
                    Task { @MainActor in
                        let r = await MenuBarMover.showAll()
                        try? "\(r)".write(toFile: "/tmp/macpanda-move.txt", atomically: true, encoding: .utf8)
                        MenuBarProbe.write()
                    }
                case "/move":
                    // macpanda://bar/move?key=…&to=hidden|shown|always (testing and scripts)
                    let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                    let key = q.first { $0.name == "key" }?.value ?? ""
                    let to: MenuBarManager.Section = ["shown": .shown, "always": .alwaysHidden][q.first { $0.name == "to" }?.value ?? ""] ?? .hidden
                    if let item = MenuBarItems.all().first(where: { $0.key == key }) {
                        Task { @MainActor in
                            let r = await MenuBarMover.move(item, to: to)
                            Log.event("menu bar move \(key) → \(to): \(r)")
                            try? "\(r)".write(toFile: "/tmp/macpanda-move.txt", atomically: true, encoding: .utf8)
                            MenuBarProbe.write()
                        }
                    }
                case "/hide": m.setCollapsed(true)
                case "/show": m.setCollapsed(false)
                default: m.toggle()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { MenuBarProbe.write() }
            case "close", "cancel":
                SelectionOverlay.cancelActive(); EditorController.closeAll(); Dashboard.close(); FileToolsPanel.closeAll()
                MenuBarPanel.shared.close(); Setup.windowForTesting?.close(); LinkPopup.closeAll()
            default: NSSound.beep()
            }
        }
    }

    // MARK: Hotkeys

    func registerHotKeys() {
        let hk = HotKeyCenter.shared
        hk.unregisterAll()
        failedShortcuts = []
        for action in Action.allCases where Modules.isEnabled(action.module) {
            guard let sc = ShortcutStore.shortcut(for: action) else { continue }
            if !hk.register(sc, handler: {
                Log.event("hotkey \(sc.display) → \(action.rawValue)")
                AppDelegate.perform(action)
            }) {
                failedShortcuts.insert(action)
            }
        }
        let ok = Action.allCases.filter { Modules.isEnabled($0.module) }.compactMap { a in
            ShortcutStore.shortcut(for: a).map { "\($0.display) \(a.rawValue)\(failedShortcuts.contains(a) ? " (TAKEN)" : "")" }
        }
        Log.event("hotkeys registered: \(ok.joined(separator: ", ")); macOS screenshot keys \(SystemScreenshotShortcuts.anyEnabled ? "ON" : "off") [\(SystemScreenshotShortcuts.debugDescription)]")
        NotificationCenter.default.post(name: Modules.didChange, object: nil)
    }

    /// Human-readable problem with an action's shortcut, if any.
    func shortcutProblem(_ a: Action) -> String? {
        if failedShortcuts.contains(a) { return "Taken by another app" }
        if a.collidesWithMacOS && SystemScreenshotShortcuts.anyEnabled { return "macOS uses this — turn off its screenshot keys" }
        return nil
    }

    // MARK: Status bar

    var statusItemWindowFrame: CGRect? { statusItem?.button?.window?.frame }

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = Self.menuBarIcon()
            button.toolTip = "\(Config.appName) — click for tools, right-click for menu"
            button.target = self
            button.action = #selector(statusClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        classicMenu.delegate = self
    }

    private let classicMenu = NSMenu()

    /// Left click: the tools panel. Right-click (or ⌃-click): the classic menu.
    @objc private func statusClicked(_ sender: NSStatusBarButton) {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            MenuBarPanel.shared.close()
            statusItem.menu = classicMenu
            sender.performClick(nil)
            statusItem.menu = nil
        } else {
            MenuBarPanel.shared.toggle(from: sender)
        }
    }

    /// Opens the panel programmatically (URL scheme, self-test).
    func showMenuBarPanel() {
        if let b = statusItem?.button { MenuBarPanel.shared.toggle(from: b) }
    }

    /// Panda face template icon drawn in code (crisp at any scale, follows menu bar tint).
    static func menuBarIcon() -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
            NSColor.black.set()
            NSBezierPath(ovalIn: NSRect(x: 1.5, y: 11.5, width: 5.5, height: 5.5)).fill()      // ears
            NSBezierPath(ovalIn: NSRect(x: 11, y: 11.5, width: 5.5, height: 5.5)).fill()
            let face = NSBezierPath(ovalIn: NSRect(x: 2.5, y: 1.5, width: 13, height: 12.5))
            face.lineWidth = 1.6
            face.stroke()
            NSBezierPath(ovalIn: NSRect(x: 5, y: 6.5, width: 3, height: 3.6)).fill()            // eye patches
            NSBezierPath(ovalIn: NSRect(x: 10, y: 6.5, width: 3, height: 3.6)).fill()
            NSBezierPath(ovalIn: NSRect(x: 8, y: 3.6, width: 2, height: 1.4)).fill()            // nose
            return true
        }
        img.isTemplate = true
        return img
    }

    /// Rebuilt every time it opens so shortcuts and toggles always show current state.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for module in ModuleID.allCases where Modules.isEnabled(module) {
            let header = NSMenuItem(title: module.name, action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for action in module.actions {
                let i = item(action.title, #selector(menuAction(_:)), symbol: action.symbol)
                i.representedObject = action.rawValue
                if let sc = ShortcutStore.shortcut(for: action) {
                    i.keyEquivalent = sc.key.count == 1 ? sc.key.lowercased() : ""
                    i.keyEquivalentModifierMask = sc.cocoaModifiers
                }
                menu.addItem(i)
            }
            if module == .screenshot {
                let last = item("Reopen Last Screenshot", #selector(reopenLast), symbol: "arrow.uturn.backward")
                last.isEnabled = LastCapture.exists
                menu.addItem(last)
                menu.addItem(item("Open Image in Editor…", #selector(openImage), symbol: "photo"))
            }
            menu.addItem(.separator())
        }
        menu.addItem(item("Open Dashboard…", #selector(openDashboard), key: ",", symbol: "square.grid.2x2"))
        if !CGPreflightScreenCaptureAccess() && Modules.isEnabled(.screenshot) {
            menu.addItem(item("Grant Screen Recording Permission…", #selector(showPermissionHelp), symbol: "exclamationmark.shield"))
        }
        let mem = NSMenuItem(title: String(format: "Memory: %.1f MB", Memory.footprintMB()), action: nil, keyEquivalent: "")
        mem.isEnabled = false
        menu.addItem(mem)
        menu.addItem(item("Quit \(Config.appName)", #selector(NSApplication.terminate(_:)), key: "q", target: NSApp))
    }

    private func item(_ title: String, _ action: Selector, key: String = "", symbol: String? = nil,
                      target: AnyObject? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = target ?? self
        if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return i
    }

    @objc private func menuAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let action = Action(rawValue: raw) else { return }
        // Let the menu close before freezing the screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { Self.perform(action) }
    }

    @objc private func openDashboard() { Dashboard.show(.home) }
    @objc private func reopenLast() { ScreenshotTool.shared.reopenLast() }
    @objc private func openImage() { ScreenshotTool.shared.openImage() }
    @objc func showPermissionHelp() { ScreenshotTool.shared.showPermissionHelp() }

    static func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.6; /usr/bin/open \"$0\"", path]
        try? task.run()
        NSApp.terminate(nil)
    }

    // MARK: Main menu (invisible for a menu-bar app, but powers ⌘-shortcuts in windows)

    private func buildMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Dashboard…", action: #selector(openDashboard), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: "Hide \(Config.appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let file = NSMenu(title: "File")
        file.addItem(withTitle: "Save", action: #selector(EditorController.saveScreenshot(_:)), keyEquivalent: "s")
        let saveAs = file.addItem(withTitle: "Save As…", action: #selector(EditorController.saveScreenshotAs(_:)), keyEquivalent: "s")
        saveAs.keyEquivalentModifierMask = [.command, .shift]
        let ocr = file.addItem(withTitle: "Copy Text (OCR)", action: #selector(EditorController.copyText(_:)), keyEquivalent: "c")
        ocr.keyEquivalentModifierMask = [.command, .shift]
        file.addItem(withTitle: "Pin on Top", action: #selector(EditorController.pinScreenshot(_:)), keyEquivalent: "p")
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = file
        main.addItem(fileItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let clear = edit.addItem(withTitle: "Clear All Annotations", action: #selector(EditorController.clearAnnotations(_:)),
                                 keyEquivalent: "\u{8}")
        clear.keyEquivalentModifierMask = [.command]
        editItem.submenu = edit
        main.addItem(editItem)

        NSApp.mainMenu = main
    }
}

/// Older Services entry points (kept so existing Automator/Shortcuts setups keep working; no longer
/// declared in Info.plist — Finder's right-click menu now comes from the MacPanda Finder extension).
final class ServiceProvider: NSObject {
    private func files(_ pboard: NSPasteboard) -> [URL] {
        (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    @objc func openFileTools(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = files(pboard)
        MainActor.assumeIsolated {
            Log.event("finder service: \(urls.count) item(s)")
            FileTools.shared.open(urls)
        }
    }

    /// One click, no window: "Convert to PNG with MacPanda".
    @objc func quickPNG(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = files(pboard)
        MainActor.assumeIsolated { FileTools.shared.quickRun("png", urls) }
    }

    /// One click, no window: "Compress with MacPanda" (uses the last chosen size limit).
    @objc func quickCompress(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = files(pboard)
        MainActor.assumeIsolated { FileTools.shared.quickRun("compress", urls) }
    }
}
