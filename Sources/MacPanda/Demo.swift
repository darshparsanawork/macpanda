import AppKit
import ImageIO
import UniformTypeIdentifiers

/// `MacPanda --demo <dir>`: renders the README's how-to animations, frame by frame, from the real UI.
/// Everything uses throwaway demo data (a separate clipboard database, made-up accounts and usage),
/// windows stay off-screen, and nothing is saved to your settings.
///
/// Each animation is a folder of PNG frames plus `frames.txt` ("file<TAB>milliseconds<TAB>caption");
/// `scripts/make-gifs.py` turns them into the GIFs in docs/images.
@MainActor
enum Demo {
    static var isRunning = false
    private static var outDir = URL(fileURLWithPath: "/tmp/macpanda-demo")

    static func requested() -> URL? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--demo") else { return nil }
        return URL(fileURLWithPath: i + 1 < args.count ? args[i + 1] : "/tmp/macpanda-demo", isDirectory: true)
    }

    // MARK: Recording

    @MainActor final class Recorder {
        let dir: URL
        private var n = 0
        private var lines: [String] = []
        init(_ name: String) {
            dir = Demo.outDir.appendingPathComponent(name, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        /// Renders `view` (with its window chrome when it's a window's content view).
        func frame(_ view: NSView?, _ ms: Int, _ caption: String = "", chrome: Bool = true) {
            guard let view else { return }
            pump(0.03)
            let v = chrome ? (view.superview ?? view) : view
            v.layoutSubtreeIfNeeded()
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            n += 1
            let file = String(format: "%04d.png", n)
            if let data = rep.representation(using: .png, properties: [:]) { try? data.write(to: dir.appendingPathComponent(file)) }
            lines.append("\(file)\t\(ms)\t\(caption)")
        }
        func finish() {
            try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("frames.txt"), atomically: true, encoding: .utf8)
            print("DEMO  \(dir.lastPathComponent): \(n) frames")
        }
    }

    static func pump(_ s: Double = 0.05) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    /// Hosts a free-standing view in an off-screen window so controls draw like they do on screen.
    @discardableResult
    static func host(_ v: NSView, size: NSSize? = nil) -> NSWindow {
        let s = size ?? v.fittingSize
        let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: s), styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = .windowBackgroundColor
        w.contentView = v
        w.orderBack(nil)
        pump(0.1)
        return w
    }

    // MARK: Run

    static func run(outputDirectory: URL) {
        isRunning = true
        SelfTest.isRunning = true           // reuse "keep windows off-screen" everywhere
        // Settings changed while recording (tabs, widget order, backdrop…) are put back afterwards.
        let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        let savedDefaults = UserDefaults.standard.persistentDomain(forName: domain)
        outDir = outputDirectory
        NSApp.appearance = NSAppearance(named: .darkAqua)
        try? FileManager.default.removeItem(at: outDir)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        ClipStore.overridePath = outDir.appendingPathComponent("demo-clips.sqlite")
        Prefs.clipboardAI = false           // rules only: instant and repeatable
        for m in ModuleID.allCases where m.isAvailable { Modules.setEnabled(m, true) }
        seedClipboard()
        seedAIUsage()

        clipboard()
        menuBar()
        aiConnect()
        aiUsage()
        editor()
        links()
        files()
        setup()
        tour()

        ClipStore.overridePath = nil
        if let savedDefaults { UserDefaults.standard.setPersistentDomain(savedDefaults, forName: domain) }
        else { UserDefaults.standard.removePersistentDomain(forName: domain) }
        UserDefaults.standard.synchronize()
        print("DEMO  done → \(outDir.path)")
        exit(0)
    }

    // MARK: Demo data

    private static func seedClipboard() {
        let now = Date()
        func add(_ text: String, _ app: String, minutesAgo: Double, title: String? = nil, source: String? = nil, password: Bool = false) -> Int64? {
            let c = ClipClassifier.classify(text)
            var clip = Clip.make(kind: c.kind, text: text, title: title ?? c.title, app: app, bundle: nil, source: source,
                                 hash: "demo:" + text, bytes: text.utf8.count)
            clip.language = c.language
            clip.sensitive = password || c.sensitive
            clip.created = now.addingTimeInterval(-minutesAgo * 60)
            clip.firstCopied = clip.created
            return ClipStore.shared.upsert(clip)
        }
        let address = add("221B Baker Street, London NW1 6XE", "Notes", minutesAgo: 60 * 24 * 5)
        let standup = add("https://zoom.us/j/9876543210?pwd=Qx7", "Slack", minutesAgo: 60 * 26)
        _ = add("SELECT name, total FROM orders\nWHERE status = 'paid'\nORDER BY total DESC;", "TablePlus", minutesAgo: 60 * 50)
        _ = add("def parse_invoice(path):\n    data = json.load(open(path))\n    return data['total']", "Code", minutesAgo: 60 * 22)
        _ = add("support@acme.example", "Mail", minutesAgo: 60 * 4)
        _ = add("brew install --cask macpanda", "Terminal", minutesAgo: 60 * 3)
        _ = add("{\"id\": 42, \"status\": \"paid\", \"amount\": 1299}", "Code", minutesAgo: 140)
        _ = add("#4F46E5", "Figma", minutesAgo: 75)
        _ = add("Tr0ub4dor&3-xQ9!", "Passwords", minutesAgo: 35, title: "Password · Passwords", password: true)
        _ = add("Thanks for the update! Let's ship it on Friday.", "Slack", minutesAgo: 18)
        _ = add("https://github.com/darshparsanawork/macpanda", "Safari", minutesAgo: 2, source: "https://github.com/darshparsanawork/macpanda")
        if let address { ClipStore.shared.setPinned(address, true); ClipStore.shared.rename(address, "Office address") }
        if let standup { ClipStore.shared.setPinned(standup, true); ClipStore.shared.rename(standup, "Daily standup (Zoom)") }

        // One screenshot-like image, through the normal capture path (a private pasteboard).
        let img = SelfTest.syntheticScreen(width: 1440, height: 900)
        let rep = NSBitmapImageRep(cgImage: img)
        if let png = rep.representation(using: .png, properties: [:]) {
            let pb = NSPasteboard(name: .init("com.macpanda.demo"))
            pb.clearContents()
            pb.setData(png, forType: .png)
            ClipHistory.shared.capture(pb, app: nil)
            pb.releaseGlobally()
            pump(1.0)   // PNG + thumbnail are written in the background
        }
    }

    private static func seedAIUsage() {
        let cal = Calendar.current
        func day(_ ago: Int, opus: Int, sonnet: Int, haiku: Int = 0, cost: Double) -> AIUsage.Day {
            let d = cal.date(byAdding: .day, value: -ago, to: Date())!
            var x = AIUsage.Day(date: AIUsagePage.dayString(d))
            x.byModel["Opus 5.5"] = AIUsage.Tokens(input: opus / 20, output: opus / 10, cacheWrite: opus / 5, cacheRead: opus - opus / 20 - opus / 10 - opus / 5)
            x.byModel["Sonnet 5.5"] = AIUsage.Tokens(input: sonnet / 20, output: sonnet / 10, cacheWrite: sonnet / 5, cacheRead: sonnet - sonnet / 20 - sonnet / 10 - sonnet / 5)
            if haiku > 0 { x.byModel["Haiku 5.5"] = AIUsage.Tokens(input: haiku / 4, output: haiku / 4, cacheWrite: 0, cacheRead: haiku / 2) }
            x.cost = cost
            x.sessions = 3
            return x
        }
        let wave = [3.1, 4.2, 2.0, 0.4, 0.2, 5.6, 6.3, 4.8, 3.9, 7.1, 2.2, 0.6, 5.0, 4.4]
        let personal = (0..<30).reversed().map { i in
            let w = wave[i % wave.count]
            return day(i, opus: Int(w * 3_100_000), sonnet: Int(w * 1_400_000), haiku: i % 3 == 0 ? 260_000 : 0, cost: w * 6.4)
        }
        let work = (0..<30).reversed().map { i in
            let w = wave[(i + 5) % wave.count]
            return day(i, opus: Int(w * 900_000), sonnet: Int(w * 2_600_000), cost: w * 3.1)
        }
        let p = AIUsage.Account(id: "cc-demo1", kind: .claudeCode, name: "Personal · Max", configDir: "/demo/.claude")
        let w = AIUsage.Account(id: "cc-demo2", kind: .claudeCode, name: "Work · Pro", configDir: "/demo/.claude-work")
        let now = Date()
        AIUsage.shared.loadDemo(
            accounts: [p, w],
            info: ["/demo/.claude": .init(email: "you@example.com", org: "Personal", label: "Personal · Max"),
                   "/demo/.claude-work": .init(email: "you@work.example", org: "Acme Inc.", label: "Work · Pro")],
            live: [p.id: .init(fiveHour: .init(percent: 64, resetsAt: now.addingTimeInterval(80 * 60)),
                               sevenDay: .init(percent: 38, resetsAt: now.addingTimeInterval(3.2 * 86400)), updated: now.addingTimeInterval(-120), model: "Opus 5.5"),
                   w.id: .init(fiveHour: .init(percent: 91, resetsAt: now.addingTimeInterval(25 * 60)),
                               sevenDay: .init(percent: 72, resetsAt: now.addingTimeInterval(1.5 * 86400)), updated: now.addingTimeInterval(-600), model: "Sonnet 5.5")],
            history: [p.id: personal, w.id: work])
    }

    // MARK: Animations

    private static func clipboard() {
        let r = Recorder("clipboard")
        let panel = ClipboardPanel.shared
        panel.show()
        pump(0.3)
        let v = { panel.viewForTesting }
        r.frame(v(), 1600, "⌥⌘V opens everything you copied", chrome: false)
        panel.demoMove(1); r.frame(v(), 550, "↑↓ to browse · ⏎ pastes into your app", chrome: false)
        panel.demoMove(1); r.frame(v(), 550, "↑↓ to browse · ⏎ pastes into your app", chrome: false)
        panel.demoMove(1); r.frame(v(), 900, "↑↓ to browse · ⏎ pastes into your app", chrome: false)
        panel.demoTab(.code); r.frame(v(), 1300, "Tabs: Pinned · Text · Links · Code · Images · Files", chrome: false)
        panel.demoTab(.images); r.frame(v(), 1300, "Tabs: Pinned · Text · Links · Code · Images · Files", chrome: false)
        panel.demoTab(.all)
        func type(_ q: String, hold: Int, _ caption: String) {
            var s = ""
            for ch in q { s.append(ch); panel.demoType(s); r.frame(v(), 55, caption, chrome: false) }
            r.frame(v(), hold, caption, chrome: false)
        }
        type("python code from yesterday", hold: 2200, "Search in plain words")
        type("zoom link", hold: 1800, "Search in plain words")
        type("sql from tableplus", hold: 1800, "It knows the app each copy came from")
        type("password", hold: 1800, "Passwords are kept too, marked with a key")
        panel.demoType("")
        panel.demoSelect { $0.text.hasPrefix("SELECT") }
        r.frame(v(), 1000, "Pin what you reuse", chrome: false)
        panel.demoAction(.pin)
        r.frame(v(), 2000, "⌘P pins it to the top · ⌘R names it", chrome: false)
        panel.close()
        r.finish()
    }

    private static func menuBar() {
        let r = Recorder("menubar")
        let saved = Prefs.menuBarWidgetOrder
        func snap(_ ms: Int, _ caption: String) {
            let v = MenuBarPanel.shared.viewForTesting()
            let w = host(v, size: v.frame.size)
            r.frame(v, ms, caption, chrome: false)
            w.orderOut(nil)
        }
        snap(2400, "Click the panda in the menu bar for your widgets")
        Prefs.menuBarWidgetOrder = [.aiUsage, .clipboard, .screenshot, .fileTools, .linkCleaner, .battery]
        snap(2200, "Put AI usage first…")
        for wdg in [MenuWidget.fileTools, .linkCleaner, .battery] { Prefs.setWidget(wdg, visible: false) }
        snap(2400, "…and show only what you use")
        for wdg in MenuWidget.allCases { Prefs.setWidget(wdg, visible: true) }
        Prefs.menuBarWidgetOrder = saved
        Dashboard.show(.menuBar)
        pump(0.3)
        r.frame(Dashboard.windowForTesting?.contentView, 2600, "Dashboard → Menu Bar: order and visibility")
        Dashboard.close()
        r.finish()
    }

    private static func aiConnect() {
        let r = Recorder("ai-connect")
        for (s, ms, cap) in [(ClaudeConnect.State.intro(needsInstall: false), 2200, "Click Sign in with Claude"),
                             (.waiting(url: "https://claude.ai"), 2200, "Approve on claude.ai in your browser"),
                             (.done(name: "you@example.com"), 2400, "Connected: limits and usage appear")] {
            let v = ClaudeConnect.view(for: s)
            let w = host(v, size: NSSize(width: 500, height: 420))
            r.frame(v, ms, cap, chrome: false)
            w.orderOut(nil)
        }
        r.finish()
    }

    private static func aiUsage() {
        let r = Recorder("ai-usage")
        AIUsagePage.rangeDays = 14
        Dashboard.show(.aiUsage)
        pump(0.3)
        guard let content = Dashboard.windowForTesting?.contentView else { return }
        func bars(_ v: NSView) -> [UsageBar] { v.subviews.flatMap { ($0 as? UsageBar).map { [$0] } ?? bars($0) } }
        for step in 0...12 {
            let f = Double(step) / 12
            for b in bars(content) { b.fill = 1 - pow(1 - f, 3) }
            r.frame(content, step == 12 ? 2600 : 45, "5-hour and weekly limits for every account")
        }
        for days in [7, 30] {
            AIUsagePage.rangeDays = days
            Dashboard.show(.aiUsage)
            pump(0.2)
            r.frame(Dashboard.windowForTesting?.contentView, 1600, "Tokens per day and per model")
        }
        AIUsagePage.rangeDays = 14
        Dashboard.close()
        r.finish()
    }

    private static func editor() {
        let r = Recorder("screenshot-editor")
        let base = SelfTest.syntheticScreen(width: 2880, height: 1800)
        guard let crop = ImageUtil.detachedCrop(base, to: CGRect(x: 200, y: 200, width: 1600, height: 1000)),
              let ed = EditorController.show(image: crop, scale: 2, on: NSScreen.main) else { return }
        pump(0.3)
        let canvas = ed.canvas
        let all = SelfTest.sampleAnnotations(canvas)
        let content = { ed.window?.contentView }
        r.frame(content(), 1400, "⌘⇧3: select an area → editor")
        let steps: [(Tool, String)] = [(.arrow, "Arrow"), (.rect, "Rectangle"), (.text, "Text"), (.step, "Step numbers"),
                                       (.highlighter, "Highlighter"), (.pixelate, "Pixelate private info")]
        var placed: [Annotation] = []
        for (tool, name) in steps {
            canvas.tool = tool
            placed += all.filter { $0.tool == tool }
            canvas.annotations = placed
            canvas.needsDisplay = true
            r.frame(content(), 900, name)
        }
        canvas.backdrop = .ocean
        canvas.needsDisplay = true
        r.frame(content(), 2200, "Backdrop · then Copy, Save or Pin")
        ed.window?.close()
        r.finish()
    }

    private static func links() {
        let r = Recorder("link-cleaner")
        let examples = [
            "https://shop.example.com/dashboard?gclid=Cj0KCQ&gad_source=1&srsltid=AfmBOo&tab=billing",
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s&si=AbCdEfGh&pp=ygUF",
            "https://www.amazon.in/Apple-MacBook/dp/B0CX23V2ZK/ref=sr_1_3?crid=2M&keywords=macbook&th=1",
            "https://app.example.com/verify?token=eyJhbGci&email=a%40b.com&utm_source=email&utm_campaign=welcome",
        ]
        for url in examples {
            let clean = LinkRules.clean(url)?.cleaned ?? url
            for (cleaned, ms) in [(false, 1500), (true, 2000)] {
                let card = linkCard(copied: url, pasted: cleaned ? clean : nil)
                let w = host(card, size: NSSize(width: 760, height: max(150, card.fittingSize.height)))
                r.frame(card, ms, cleaned ? "Paste: clean link, the parts that matter kept" : "Copy a link", chrome: false)
                w.orderOut(nil)
            }
        }
        r.finish()
    }

    private static func linkCard(copied: String, pasted: String?) -> NSView {
        func mono(_ s: String, _ color: NSColor) -> NSTextField {
            let l = NSTextField(wrappingLabelWithString: s)
            l.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            l.textColor = color
            l.preferredMaxLayoutWidth = 680
            return l
        }
        let rows: [NSView] = [
            Kit.hstack([IconBadge(symbol: "link", tint: ModuleID.linkCleaner.tint, size: 26), Kit.label("You copy", size: 12, weight: .semibold, color: .secondaryLabelColor)], spacing: 8),
            mono(copied, .labelColor),
            Kit.hstack([IconBadge(symbol: "sparkles", tint: pasted == nil ? .tertiaryLabelColor : .systemGreen, size: 26),
                        Kit.label("You paste", size: 12, weight: .semibold, color: .secondaryLabelColor)], spacing: 8),
            mono(pasted ?? "…", pasted == nil ? .tertiaryLabelColor : .systemGreen),
        ]
        let stack = Kit.vstack(rows, spacing: 8)
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 26, bottom: 22, right: 26)
        return stack
    }

    private static func files() {
        let r = Recorder("file-tools")
        let dir = outDir.appendingPathComponent("files", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let img = SelfTest.syntheticScreen(width: 3000, height: 2000)
        func write(_ name: String, _ type: UTType) -> URL {
            let u = dir.appendingPathComponent(name)
            if let d = CGImageDestinationCreateWithURL(u as CFURL, type.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
            }
            return u
        }
        let heic = write("IMG_4821.heic", .heic)
        let png = write("Aadhaar scan.png", .png)
        let csv = dir.appendingPathComponent("sales-2026.csv")
        try? ("id,name,amount\n" + (1...2000).map { "\($0),Customer \($0),\($0 * 7)" }.joined(separator: "\n")).write(to: csv, atomically: true, encoding: .utf8)
        for (urls, cap) in [([heic], "HEIC → PNG (or one click from Finder)"),
                            ([png], "Compress under a size limit (e.g. 500 KB for GST)"),
                            ([csv], "Split a CSV by size or rows, header in every part")] {
            let p = FileToolsPanel.testPanel(urls)
            pump(0.4)
            r.frame(p.windowForTesting?.contentView, 2300, cap)
            p.windowForTesting?.close()
        }
        r.finish()
    }

    private static func setup() {
        let r = Recorder("setup")
        for step in Setup.Step.allCases where step != .battery || ModuleID.battery.isAvailable {
            Setup.show(at: step)
            pump(0.3)
            r.frame(Setup.windowForTesting?.contentView, 1700, "Setup: \(step.title)")
        }
        Setup.windowForTesting?.close()
        r.finish()
    }

    private static func tour() {
        let r = Recorder("dashboard-tour")
        for p in [Dashboard.Page.home, .screenshot, .clipboard, .fileTools, .linkCleaner, .aiUsage, .battery, .menuBar, .general] {
            Dashboard.show(p)
            pump(0.3)
            r.frame(Dashboard.windowForTesting?.contentView, 1500, "")
        }
        Dashboard.close()
        r.finish()
    }
}
