import AppKit
import ServiceManagement

/// Builders for each Dashboard page. Pages are rebuilt on every change, so they're plain functions.
@MainActor
enum DashboardPages {

    // MARK: Shared pieces

    private static func title(_ t: String, _ subtitle: String) -> NSView {
        Kit.vstack([Kit.label(t, size: 24, weight: .bold), Kit.wrapping(subtitle, size: 13, width: 620)], spacing: 6)
    }

    private static func moduleHeader(_ m: ModuleID) -> NSView {
        let badge = IconBadge(symbol: m.symbol, tint: m.tint, size: 48)
        let text = Kit.vstack([Kit.label(m.name, size: 22, weight: .bold), Kit.wrapping(m.tagline, size: 13, width: 420)], spacing: 4)
        let sw = Kit.toggle(Modules.isEnabled(m)) { on in Modules.setEnabled(m, on) }
        let swLabel = Kit.label(Modules.isEnabled(m) ? "On" : "Off", size: 12, weight: .medium, color: .secondaryLabelColor)
        return Kit.hstack([badge, text, Kit.spacer(), swLabel, sw], spacing: 14)
    }

    private static func page(_ views: [NSView]) -> NSView {
        let s = Kit.vstack(views, spacing: 18)
        for v in views where v is Card || v is NSBox {
            v.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true
        }
        return s
    }

    private static func fullWidth(_ v: NSView, in s: NSStackView) { v.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true }

    private static func tiles(_ actions: [Action]) -> NSView {
        let views = actions.map { a in
            Tile(symbol: a.symbol, title: a.shortTitle,
                 detail: ShortcutStore.shortcut(for: a)?.display ?? "", tint: a.module == .screenshot ? ModuleID.screenshot.tint : ModuleID.fileTools.tint) {
                Dashboard.close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { AppDelegate.perform(a) }
            } as NSView
        }
        let rows = stride(from: 0, to: views.count, by: 4).map { Kit.hstack(Array(views[$0..<min($0 + 4, views.count)]), spacing: 12) as NSView }
        return Kit.vstack(rows, spacing: 12)
    }

    private static func shortcutRows(_ actions: [Action], into card: Card) {
        for a in actions {
            let rec = RecorderButton(action: a)
            var right: [NSView] = []
            if let problem = AppDelegate.shared?.shortcutProblem(a) {
                right.append(Kit.label("⚠︎ \(problem)", size: 11, color: .systemOrange))
            }
            right.append(rec)
            card.add(SettingRow(a.title, detail: a.subtitle, symbol: a.symbol, control: Kit.hstack(right, spacing: 8)))
        }
    }

    private static func banner(_ text: String, symbol: String, tint: NSColor, button: String, action: @escaping @MainActor () -> Void) -> Card {
        let c = Card()
        let icon = Kit.symbol(symbol, size: 18, weight: .semibold, color: tint)
        c.add(Kit.hstack([icon, Kit.wrapping(text, size: 12.5, color: .labelColor, width: 380), Kit.spacer(),
                          Kit.button(button, prominent: true, action: action)], spacing: 12))
        return c
    }

    private static func systemShortcutBanner() -> Card? {
        let collides = Action.allCases.contains { Modules.isEnabled($0.module) && $0.collidesWithMacOS }
        guard collides, SystemScreenshotShortcuts.anyEnabled else { return nil }
        return banner("macOS still owns ⌘⇧3 / ⌘⇧4 / ⌘⇧5 for its own screenshots, so MacPanda's shortcuts on those keys won't fire.",
                      symbol: "exclamationmark.triangle.fill", tint: .systemOrange, button: "Hand them to MacPanda") {
            SystemScreenshotShortcuts.setEnabled(false)
            AppDelegate.shared?.registerHotKeys()
            Toast.show("⌘⇧3 / ⌘⇧4 now belong to MacPanda", symbol: "keyboard", duration: 2.5)
        }
    }

    private static func permissionBanner() -> Card? {
        let missing = Permissions.items().filter { $0.required && ($0.status == .missing || $0.status == .needsRelaunch) }
        guard !missing.isEmpty else { return nil }
        return banner("Finish setup: " + missing.map(\.title).joined(separator: ", ") + ".", symbol: "lock.shield",
                      tint: .systemOrange, button: "Open setup…") { Setup.show(at: .permissions) }
    }

    // MARK: Home

    static func home(navigate: @escaping @MainActor (Dashboard.Page) -> Void) -> NSView {
        var views: [NSView] = [title("Welcome to MacPanda", "Your Mac toolbox. Switch tools on, map your shortcuts, and get to work. Everything runs on your Mac; nothing is uploaded.")]
        if let b = permissionBanner() { views.append(b) }
        if let b = systemShortcutBanner() { views.append(b) }

        let cards = ModuleID.allCases.filter(\.isAvailable).map { m -> NSView in
            let c = Card()
            c.translatesAutoresizingMaskIntoConstraints = false
            c.widthAnchor.constraint(equalToConstant: 316).isActive = true
            let sw = Kit.toggle(Modules.isEnabled(m)) { on in Modules.setEnabled(m, on) }
            c.add(Kit.hstack([IconBadge(symbol: m.symbol, tint: m.tint, size: 40), Kit.spacer(), sw]))
            c.add(Kit.label(m.name, size: 15, weight: .semibold))
            c.add(Kit.wrapping(m.tagline, size: 12, width: 280))
            c.add(Kit.button(m == .battery ? "Details" : "Settings", symbol: "slider.horizontal.3") { navigate(m.page) })
            return c
        }
        views.append(Kit.label("Tools", size: 15, weight: .semibold))
        for row in stride(from: 0, to: cards.count, by: 2) {
            views.append(Kit.hstack(Array(cards[row..<min(row + 2, cards.count)]), spacing: 16, align: .top))
        }

        var quick: [Action] = []
        if Modules.isEnabled(.screenshot) { quick += [.area, .fullscreen, .text, .colorPicker] }
        if Modules.isEnabled(.fileTools) { quick += [.fileToolsWindow, .fileToolsForSelection] }
        if !quick.isEmpty {
            views.append(Kit.label("Quick actions", size: 15, weight: .semibold))
            views.append(tiles(quick))
        }
        views.append(Kit.label(String(format: "MacPanda %@ · using %.1f MB of memory right now", Config.version, Memory.footprintMB()),
                               size: 11.5, color: .tertiaryLabelColor))
        return page(views)
    }

    // MARK: Screenshot Tool

    static func screenshot() -> NSView {
        var views: [NSView] = [moduleHeader(.screenshot)]
        guard Modules.isEnabled(.screenshot) else {
            views.append(Kit.wrapping("The Screenshot Tool is off. Its shortcuts are released and it uses no resources. Switch it on above.", size: 13))
            return page(views)
        }
        if let b = permissionBanner() { views.append(b) }
        if let b = systemShortcutBanner() { views.append(b) }
        views.append(tiles([.area, .fullscreen, .text, .colorPicker]))

        let shortcuts = Card(title: "Shortcuts", subtitle: "Click a shortcut and press the new keys. ⌫ clears, esc cancels.")
        shortcutRows(ModuleID.screenshot.actions, into: shortcuts)
        shortcuts.add(Kit.button("Restore defaults (⌘⇧3 area · ⌘⇧4 full · ⌘⇧2 OCR · ⌘⇧1 color)") {
            for a in ModuleID.screenshot.actions { ShortcutStore.set(a.defaultShortcut, for: a) }
        })
        views.append(shortcuts)

        let mac = Card(title: "macOS screenshot shortcuts",
                       subtitle: "macOS reserves ⌘⇧3, ⌘⇧4 and ⌘⇧5 for its own screenshot tool. Hand them to MacPanda to use them here. You can give them back any time.")
        let on = SystemScreenshotShortcuts.anyEnabled
        mac.add(SettingRow(on ? "Owned by macOS" : "Owned by MacPanda",
                           detail: on ? "MacPanda shortcuts on these keys won't fire" : "macOS's screenshot app still opens from Spotlight",
                           symbol: on ? "applelogo" : "checkmark.circle",
                           control: Kit.button(on ? "Hand to MacPanda" : "Give back to macOS") {
                               SystemScreenshotShortcuts.setEnabled(on ? false : true)
                               AppDelegate.shared?.registerHotKeys()
                           }))
        views.append(mac)

        let after = Card(title: "After capturing an area")
        after.add(SettingRow("Action", control: Kit.popup(AfterCapture.allCases.map(\.title),
                                                           selected: AfterCapture.allCases.firstIndex(of: Prefs.afterCapture) ?? 0) {
            Prefs.afterCapture = AfterCapture.allCases[$0]
        }))
        after.add(SettingRow("Close the editor after Copy or Save", control: Kit.toggle(Prefs.closeAfterExport) { Prefs.closeAfterExport = $0 }))
        after.add(SettingRow("Shutter sound", control: Kit.toggle(Prefs.playSound) { Prefs.playSound = $0 }))
        views.append(after)

        let saving = Card(title: "Saving")
        let folder = Kit.label(Prefs.saveFolder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), color: .secondaryLabelColor)
        saving.add(SettingRow("Save to", control: Kit.hstack([folder, Kit.button("Change…") {
            let p = NSOpenPanel()
            p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
            p.directoryURL = Prefs.saveFolder
            if p.runModal() == .OK, let u = p.url { Prefs.saveFolder = u; NotificationCenter.default.post(name: Modules.didChange, object: nil) }
        }, Kit.button("Show") { NSWorkspace.shared.open(Prefs.saveFolder) }])))
        saving.add(SettingRow("Format", control: Kit.popup(["PNG (lossless)", "JPEG (smaller)"], selected: Prefs.format == .png ? 0 : 1) {
            Prefs.format = $0 == 0 ? .png : .jpeg
        }))
        views.append(saving)

        let ocr = Card(title: "Text recognition (OCR)", subtitle: "Runs fully on-device with Apple's Vision engine, 26 languages.")
        var structuredDetail = "Keeps paragraphs and reading order (macOS 26+)"
        if #unavailable(macOS 26.0) { structuredDetail = "Needs macOS 26; using the accurate line reader" }
        ocr.add(SettingRow("Smart document reading", detail: structuredDetail, control: Kit.toggle(Prefs.ocrStructured) { Prefs.ocrStructured = $0 }))
        ocr.add(SettingRow("Read QR codes & barcodes", detail: "A selected QR code copies its link/text", control: Kit.toggle(Prefs.ocrCodes) { Prefs.ocrCodes = $0 }))
        views.append(ocr)

        let overlay = Card(title: "Capture overlay")
        overlay.add(SettingRow("Pixel magnifier", control: Kit.toggle(Prefs.showLoupe) { Prefs.showLoupe = $0 }))
        overlay.add(SettingRow("Hints", control: Kit.toggle(Prefs.showHint) { Prefs.showHint = $0 }))
        views.append(overlay)

        views.append(editorKeysCard())
        return page(views)
    }

    private static func editorKeysCard() -> Card {
        let c = Card(title: "Editor keys")
        let tools = Tool.allCases
        var lines: [String] = []
        for i in stride(from: 0, to: tools.count, by: 3) {
            lines.append(tools[i..<min(i + 3, tools.count)]
                .map { "\(String($0.shortcut).uppercased())  \($0.title.components(separatedBy: " (").first ?? $0.title)"
                    .padding(toLength: 26, withPad: " ", startingAt: 0) }
                .joined())
        }
        lines.append("")
        lines.append("F fill · 1–8 colors · [ ] size · ⇧ constrain · ⌫ delete · arrows nudge · Tab copy color")
        lines.append("⌘C / ⏎ copy · ⌘S save · ⇧⌘S save as · ⇧⌘C copy text · ⌘P pin · ⌘Z undo · esc close")
        let l = NSTextField(wrappingLabelWithString: lines.joined(separator: "\n"))
        l.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        l.textColor = .secondaryLabelColor
        c.add(l)
        return c
    }

    // MARK: File Tools

    static func fileTools() -> NSView {
        var views: [NSView] = [moduleHeader(.fileTools)]
        guard Modules.isEnabled(.fileTools) else {
            views.append(Kit.wrapping("File Tools is off. Switch it on above to convert and split files from Finder.", size: 13))
            return page(views)
        }

        let how = Card(title: "How to use")
        let steps = [
            ("1.circle.fill", "In Finder, select one or more files or folders."),
            ("2.circle.fill", "Right-click → Quick Actions (or Services) → Convert & Split with MacPanda."),
            ("3.circle.fill", "Pick what to do (photos start on Convert to PNG). Results appear next to the originals, already selected in Finder."),
            ("bolt.circle.fill", "Faster: right-click → Convert to PNG with MacPanda, or Compress with MacPanda. One click, no window."),
        ]
        for (sym, text) in steps {
            how.add(Kit.hstack([Kit.symbol(sym, size: 16, color: ModuleID.fileTools.tint), Kit.wrapping(text, size: 12.5, color: .labelColor, width: 540)], spacing: 10))
        }
        how.add(Kit.hstack([
            Kit.button("Open File Tools", symbol: "tray.and.arrow.down", prominent: true) { FileTools.shared.open([]) },
            Kit.button("Refresh Finder menu", symbol: "arrow.clockwise") {
                NSUpdateDynamicServices()
                Toast.show("Finder menu refreshed", symbol: "checkmark.circle.fill")
            },
        ]))
        views.append(how)

        let shortcuts = Card(title: "Shortcuts", subtitle: "Optional. Use the Finder selection without right-clicking.")
        shortcutRows(ModuleID.fileTools.actions, into: shortcuts)
        views.append(shortcuts)

        let defaults = Card(title: "Defaults", subtitle: "Every option can also be changed in the File Tools window before running.")
        let outputs = ["Next to the original", "Choose a folder…"]
        let outPopup = Kit.popup(outputs + (Prefs.fileOutputFolder.map { [$0.lastPathComponent] } ?? []),
                                 selected: Prefs.fileOutputFolder == nil ? 0 : 2) { i in
            if i == 0 { Prefs.fileOutputFolder = nil }
            if i == 1 {
                let p = NSOpenPanel()
                p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
                if p.runModal() == .OK, let u = p.url { Prefs.fileOutputFolder = u }
            }
            NotificationCenter.default.post(name: Modules.didChange, object: nil)
        }
        defaults.add(SettingRow("Save results", control: outPopup))
        defaults.add(SettingRow("Split size", detail: "CSV, ZIP and file splitting", control: Kit.hstack([Kit.number(Prefs.splitSizeMB) { Prefs.splitSizeMB = $0 }, Kit.label("MB", color: .secondaryLabelColor)])))
        defaults.add(SettingRow("Rows per CSV part", control: Kit.number(Double(Prefs.splitRows), width: 90) { Prefs.splitRows = Int($0) }))
        defaults.add(SettingRow("Pages per PDF part", control: Kit.number(Double(Prefs.splitPages)) { Prefs.splitPages = Int($0) }))
        defaults.add(SettingRow("MP3 quality", control: Kit.popup(["Highest (~245 kbps)", "Standard (~190 kbps)", "Small (~130 kbps)"], selected: Prefs.mp3Quality) { Prefs.mp3Quality = $0 }))
        let presets = CompressPreset.all
        defaults.add(SettingRow("Compress to size", detail: "Used by \"Compress with MacPanda\" in Finder",
                                control: Kit.popup(presets.map(\.label) + (presets.contains { $0.kb == Prefs.compressTargetKB } ? [] : ["\(Prefs.compressTargetKB) KB"]),
                                                   selected: presets.firstIndex { $0.kb == Prefs.compressTargetKB } ?? presets.count) { i in
                                                       if i < presets.count { Prefs.compressTargetKB = presets[i].kb }
                                                   }))
        defaults.add(SettingRow("Compressed images as", control: Kit.popup(["JPEG (smallest)", "Keep original format"],
                                                                         selected: Prefs.compressKeepFormat ? 1 : 0) { Prefs.compressKeepFormat = $0 == 1 }))
        defaults.add(SettingRow("After a run", detail: "Close the window and show the results selected in Finder",
                                control: Kit.toggle(Prefs.fileCloseAfterRun) { Prefs.fileCloseAfterRun = $0 }))
        defaults.add(SettingRow("Resize images to", control: Kit.hstack([Kit.number(Double(Prefs.imageMaxSize)) { Prefs.imageMaxSize = Int($0) }, Kit.label("px", color: .secondaryLabelColor)])))
        views.append(defaults)

        let media = Card(title: "Media engine", subtitle: "MP4, HEVC, M4A, images and PDFs use Apple's built-in engines. MP3, GIF and WAV-from-video use ffmpeg (free, open source).")
        if let path = FFmpeg.path {
            media.add(SettingRow("ffmpeg installed", detail: path, symbol: "checkmark.circle.fill", control: NSView()))
        } else {
            let b = Kit.button(FileTools.shared.installingFFmpeg ? "Installing…" : "Install ffmpeg", symbol: "arrow.down.circle", prominent: true) {
                FileTools.shared.installFFmpeg()
            }
            b.isEnabled = !FileTools.shared.installingFFmpeg
            media.add(SettingRow("ffmpeg not installed", detail: FFmpeg.brewPath == nil ? "Needs Homebrew (brew.sh)" : "One click, via Homebrew",
                                 symbol: "exclamationmark.circle", control: b))
        }
        views.append(media)

        let can = Card(title: "What File Tools can do")
        for g in FileAction.Group.allCases {
            let items = FileAction.all.filter { $0.group == g }.map(\.title).joined(separator: " · ")
            can.add(Kit.vstack([Kit.label(g.rawValue, size: 12, weight: .semibold), Kit.wrapping(items, size: 12, width: 590)], spacing: 3))
        }
        views.append(can)
        return page(views)
    }

    // MARK: Link Cleaner

    static func linkCleaner() -> NSView {
        var views: [NSView] = [moduleHeader(.linkCleaner)]
        guard Modules.isEnabled(.linkCleaner) else {
            views.append(Kit.wrapping("Link Cleaner is off. Switch it on above and every link you copy comes back without tracking tags: utm_source, gclid, fbclid, YouTube's si, Amazon's ref… while timestamps, search terms and login links keep working.", size: 13, width: 640))
            views.append(linkExamplesCard())
            return page(views)
        }

        let stats = Card()
        stats.add(Kit.hstack([
            Kit.symbol("sparkles", size: 22, color: ModuleID.linkCleaner.tint),
            Kit.label("\(Prefs.linkCleanerCount)", size: 26, weight: .bold),
            Kit.label("links cleaned", color: .secondaryLabelColor),
            Kit.spacer(),
            Kit.label("\(Prefs.linkCleanerRemoved)", size: 26, weight: .bold),
            Kit.label("trackers removed", color: .secondaryLabelColor),
        ], spacing: 8))
        views.append(stats)

        // Try it
        let tryCard = Card(title: "Try it", subtitle: "Paste any link to see what Link Cleaner would do. Nothing is copied.")
        let result = Kit.wrapping("", size: 12, color: .labelColor, width: 600)
        result.isSelectable = true
        let field = Kit.text("", placeholder: "https://example.com/page?utm_source=newsletter&gclid=…", width: 600) { s in
            guard let r = LinkRules.clean(s) else { result.stringValue = s.isEmpty ? "" : "Not a single web link: left alone."; return }
            if r.protected { result.stringValue = "🔒 Signed link: left exactly as copied so it keeps working." + (r.unwrappedFrom != nil ? "\n→ \(r.cleaned)" : "") }
            else if !r.changed { result.stringValue = "✓ Already clean." }
            else { result.stringValue = "→ \(r.cleaned)\nRemoved: \(r.removed.joined(separator: ", "))" }
        }
        tryCard.add(field)
        tryCard.add(result)
        views.append(tryCard)

        let opts = Card(title: "Options")
        opts.add(SettingRow("Show a notice when a link is cleaned", detail: "Click the notice to undo and get the original link back",
                            control: Kit.toggle(Prefs.linkCleanerToast) { Prefs.linkCleanerToast = $0 }))
        opts.add(SettingRow("Never change links on", detail: "Comma-separated domains, e.g. mycompany.com, intranet.local",
                            control: Kit.text(Prefs.linkCleanerSkipDomains.joined(separator: ", "), placeholder: "example.com", width: 240) {
                                Prefs.linkCleanerSkipDomains = $0.split(separator: ",").map(String.init)
                            }))
        views.append(opts)
        views.append(linkExamplesCard())
        return page(views)
    }

    private static func linkExamplesCard() -> Card {
        let c = Card(title: "What it removes, and what it keeps")
        let rows: [(String, String, String)] = [
            ("xmark.circle", "Removed everywhere", "utm_*, gclid, gbraid, fbclid, msclkid, ttclid, igsh, mc_cid, _hsenc, mkt_tok, srsltid and ~60 more"),
            ("play.rectangle", "YouTube", "Keeps v, t (timestamp), list, index · removes si, pp, feature"),
            ("magnifyingglass", "Google Search", "Keeps the query (q) and filters · removes ei, ved, oq, gs_lp, sxsrf…"),
            ("cart", "Amazon", "Product links shrink to amazon…/dp/ASIN, keeping the size/colour you picked"),
            ("arrow.uturn.right", "Redirect wrappers", "google.com/url, l.facebook.com, out.reddit.com, YouTube & LinkedIn redirects → the real page"),
            ("lock.shield", "Never touched", "Signed links (downloads, verification emails) and every parameter it doesn't know, so login, reset and invite links keep working"),
        ]
        for (sym, t, d) in rows { c.add(SettingRow(t, detail: d, symbol: sym, control: NSView())) }
        return c
    }

    // MARK: Battery

    static func battery() -> NSView {
        var views: [NSView] = [moduleHeader(.battery)]
        guard Modules.isEnabled(.battery), let b = Battery.read() else {
            views.append(Kit.wrapping("The Battery tool is off. Switch it on above to see charge, health and your charge limit here and in the menu bar.", size: 13))
            return page(views)
        }
        let now = Card(title: "Right now")
        let big = Kit.label("\(b.percent)%", size: 40, weight: .bold)
        let state = Kit.wrapping(b.stateText, size: 13, color: .labelColor, width: 420)
        now.add(Kit.hstack([Kit.symbol(b.symbol, size: 34, color: ModuleID.battery.tint), big, state], spacing: 14))
        if let w = b.adapterWatts, b.onAdapter {
            now.add(SettingRow("Power adapter", detail: b.adapterName, symbol: "powerplug", control: Kit.label("\(w) W", weight: .medium)))
        }
        views.append(now)

        let health = Card(title: "Health")
        if let h = b.healthPercent {
            health.add(SettingRow("Maximum capacity", detail: "Compared with when it was new\(b.maxMAh.map { " · \($0) of \(b.designMAh ?? 0) mAh" } ?? "")",
                                  symbol: "heart", control: Kit.label("\(h)%", weight: .semibold)))
        }
        if let c = b.cycles { health.add(SettingRow("Charge cycles", symbol: "arrow.triangle.2.circlepath", control: Kit.label("\(c)", weight: .semibold))) }
        if let t = b.temperatureC { health.add(SettingRow("Temperature", symbol: "thermometer.medium", control: Kit.label(String(format: "%.1f °C", t), weight: .semibold))) }
        views.append(health)

        views.append(chargeLimitCard(b))
        return page(views)
    }

    /// Charge-limit presets, what each one does on this Mac, and the optional helper.
    private static func chargeLimitCard(_ b: BatteryStatus) -> Card {
        let card = Card(title: "Charge limit",
                        subtitle: "A MacBook that's mostly plugged in lasts longer kept at 50–80% instead of 100%. At the limit your Mac stops charging and runs from the adapter.")
        let presets = ChargeLimit.presets
        let chosen = ChargeLimit.chosen
        let seg = ClosureSegmented(labels: presets.map { $0 == 100 ? "Off" : "\($0)%" },
                                   selected: presets.firstIndex(of: chosen) ?? presets.count - 1) { i in
            setChargeLimit(presets[i])
        }
        card.add(seg)
        seg.widthAnchor.constraint(equalTo: card.stack.widthAnchor, constant: -36).isActive = true

        // What's happening now, in plain words.
        let effective = ChargeLimit.effective
        let now: String
        if let e = effective, e < 100 {
            now = e >= 80 ? "macOS stops charging at \(e)% (built into macOS, no helper needed)." : ChargeLimit.Helper.describe(limit: e)
        } else if let l = b.chargeLimit, l < 100 {
            now = "No limit set. macOS's Optimized Charging is holding at \(l)% for now and will still charge to 100% when it expects you to unplug."
        } else {
            now = "No limit: the battery charges to 100%."
        }
        card.add(SettingRow("Now", detail: now, symbol: "info.circle", control: NSView()))

        // Helper (only needed below 80%).
        let cap = ChargeLimit.Helper.capability
        if ChargeLimit.Helper.isInstalled {
            let st = ChargeLimit.HelperStatus.read()
            var detail = "Mode: \(cap) · running"
            if let st {
                detail = "Mode: \(st.backend)" + (st.adapterCut ? " · on battery (adapter paused)" : st.chargingInhibited ? " · charging paused" : " · normal")
                if let u = st.updated { detail += " · checked \(RelativeDateTimeFormatter().localizedString(for: u, relativeTo: Date()))" }
            }
            card.add(SettingRow("Battery Helper installed", detail: detail, symbol: "checkmark.seal.fill",
                                control: Kit.button("Remove…") {
                                    if case let .failure(e) = ChargeLimit.Helper.uninstall() { Toast.show("Not removed", symbol: "xmark.octagon", detail: e.localizedDescription) }
                                    if ChargeLimit.chosen < 80 { _ = ChargeLimit.apply(80) }
                                    NotificationCenter.default.post(name: ChargeLimit.didChange, object: nil)
                                }))
        } else if cap != "none" {
            card.add(SettingRow("Limits below 80% need the Battery Helper",
                                detail: "A small background helper, installed once with your admin password. Removable any time; it restores normal charging when removed.",
                                symbol: "lock.shield", control: Kit.button("Install…") { installHelperThen(nil) }))
        } else {
            card.add(SettingRow("Limits below 80% aren't available on this Mac", detail: "Its battery controller doesn't expose the needed switch.",
                                symbol: "exclamationmark.circle", control: NSView()))
        }
        return card
    }

    static func setChargeLimit(_ n: Int) {
        switch ChargeLimit.apply(n) {
        case let .done(msg): Toast.show(n >= 100 ? "Charge limit off" : "Charge limit \(n)%", symbol: "battery.75percent", detail: msg, duration: 3.5)
        case .needsHelper: installHelperThen(n)
        case let .failed(msg): Toast.show("Couldn't set the limit", symbol: "xmark.octagon", detail: msg, duration: 4)
        }
        NotificationCenter.default.post(name: Modules.didChange, object: nil)
    }

    /// Explains, installs (admin prompt) and then applies `limit` if given.
    static func installHelperThen(_ limit: Int?) {
        let a = NSAlert()
        a.messageText = limit.map { "Hold the battery at \($0)%?" } ?? "Install the Battery Helper?"
        a.informativeText = "Below 80% needs MacPanda's Battery Helper, a small background service. macOS will ask for your administrator password once.\n\n"
            + ChargeLimit.Helper.describe(limit: limit ?? 50)
            + "\n\nYou can remove it any time from this page; removing it restores normal charging."
        a.addButton(withTitle: "Install")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { NotificationCenter.default.post(name: Modules.didChange, object: nil); return }
        switch ChargeLimit.Helper.install() {
        case .success:
            Toast.show("Battery Helper installed", symbol: "checkmark.seal.fill")
            if let limit { setChargeLimit(limit) }
        case let .failure(e):
            Toast.show("Battery Helper not installed", symbol: "xmark.octagon", detail: e.localizedDescription, duration: 4)
        }
        NotificationCenter.default.post(name: Modules.didChange, object: nil)
    }

    // MARK: General

    static func general() -> NSView {
        var views: [NSView] = [title("General", "App-wide settings.")]
        let c = Card()
        c.add(SettingRow("Launch MacPanda at login", control: Kit.toggle(SMAppService.mainApp.status == .enabled) { on in
            do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { NSSound.beep() }
        }))
        let perm = CGPreflightScreenCaptureAccess()
        c.add(SettingRow("Screen Recording permission", detail: "Needed by the Screenshot Tool", control: perm
            ? Kit.label("✓ Allowed", color: .systemGreen) as NSView
            : Kit.button("Grant…") { ScreenshotTool.shared.showPermissionHelp() }))
        c.add(SettingRow("Setup assistant", detail: "Tools, permissions, shortcuts and battery, step by step",
                         control: Kit.button("Open…") { Setup.show(at: .welcome) }))
        c.add(SettingRow("Updates", detail: "New versions are published on GitHub", control: Kit.button("Check on GitHub") {
            NSWorkspace.shared.open(Config.repoURL.appendingPathComponent("releases"))
        }))
        views.append(c)

        let bar = Card(title: "Menu bar panel", subtitle: "Choose what appears when you click the 🐼 in the menu bar.")
        var pins = Prefs.menuBarPins
        for a in Action.allCases where Modules.isEnabled(a.module) {
            bar.add(SettingRow(a.title, detail: a.module.name, symbol: a.symbol, control: Kit.toggle(pins.contains(a.rawValue)) { on in
                pins = Prefs.menuBarPins
                if on { if !pins.contains(a.rawValue) { pins.append(a.rawValue) } } else { pins.removeAll { $0 == a.rawValue } }
                Prefs.menuBarPins = pins
            }))
        }
        bar.add(SettingRow("Link Cleaner switch", detail: "Turn link cleaning on/off from the panel", symbol: "link",
                           control: Kit.toggle(pins.contains("linkCleaner")) { on in
                               var p = Prefs.menuBarPins
                               if on { if !p.contains("linkCleaner") { p.append("linkCleaner") } } else { p.removeAll { $0 == "linkCleaner" } }
                               Prefs.menuBarPins = p
                           }))
        if Modules.isEnabled(.battery) {
            bar.add(SettingRow("Battery status", detail: "Charge, state and limit", symbol: "battery.75percent",
                               control: Kit.toggle(pins.contains("battery")) { on in
                                   var p = Prefs.menuBarPins
                                   if on { if !p.contains("battery") { p.append("battery") } } else { p.removeAll { $0 == "battery" } }
                                   Prefs.menuBarPins = p
                               }))
        }
        views.append(bar)

        let danger = Card(title: "Reset")
        danger.add(SettingRow("Reset all settings and shortcuts", control: Kit.button("Reset…") {
            let a = NSAlert()
            a.messageText = "Reset all MacPanda settings?"
            a.informativeText = "Shortcuts, tool switches and preferences go back to defaults. Your files are not touched."
            a.addButton(withTitle: "Reset")
            a.addButton(withTitle: "Cancel")
            if a.runModal() == .alertFirstButtonReturn, let id = Bundle.main.bundleIdentifier {
                UserDefaults.standard.removePersistentDomain(forName: id)
                Prefs.hasOnboarded = true
                ShortcutStore.resetAll()
            }
        }))
        danger.add(SettingRow("Uninstall", detail: "Run in Terminal: curl -fsSL \(Config.repoURL.absoluteString.replacingOccurrences(of: "github.com", with: "raw.githubusercontent.com"))/main/uninstall.sh | bash",
                              control: NSView()))
        views.append(danger)
        return page(views)
    }

    // MARK: About

    static func about() -> NSView {
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 96).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 96).isActive = true
        let c = Card()
        c.add(SettingRow("Memory in use", detail: "Updated when you open this page", control: Kit.label(String(format: "%.1f MB", Memory.footprintMB()), weight: .semibold)))
        c.add(SettingRow("Source code & downloads", control: Kit.button("GitHub") { NSWorkspace.shared.open(Config.repoURL) }))
        c.add(SettingRow("License", control: Kit.label("MIT, free forever", color: .secondaryLabelColor)))
        return page([icon, Kit.label("MacPanda", size: 26, weight: .bold),
                     Kit.label("Version \(Config.version)", color: .secondaryLabelColor),
                     Kit.wrapping("A free, native toolbox for macOS. No network access, no tracking, no accounts.", size: 13), c])
    }
}

/// Rounded, tinted square with a white SF Symbol (module icon).
final class IconBadge: NSView {
    private let symbol: String
    private let tint: NSColor
    init(symbol: String, tint: NSColor, size: CGFloat) {
        self.symbol = symbol
        self.tint = tint
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds
        let path = NSBezierPath(roundedRect: r, xRadius: r.width * 0.24, yRadius: r.width * 0.24)
        NSGradient(starting: tint.blended(withFraction: 0.25, of: .white) ?? tint, ending: tint)?.draw(in: path, angle: -90)
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: r.width * 0.46, weight: .semibold).applying(.init(paletteColors: [.white]))) {
            let s = img.size
            img.draw(in: NSRect(x: (r.width - s.width) / 2, y: (r.height - s.height) / 2, width: s.width, height: s.height))
        }
    }
}
