import AppKit
import ApplicationServices

/// Dashboard → Clipboard: open it, shortcut, smart search status, paste behaviour, history limits,
/// excluded apps, and the iPhone (Universal Clipboard) checklist.
extension DashboardPages {
    static func clipboard() -> NSView {
        var views: [NSView] = [moduleHeader(.clipboard)]
        guard Modules.isEnabled(.clipboard) else {
            views.append(Kit.wrapping("Clipboard is off. Switch it on above to keep a searchable history of what you copy (text, links, code, images, files), with pins and plain-words search.", size: 13, width: 640))
            return page(views)
        }
        let store = ClipStore.shared

        // Open + stats
        let top = Card()
        let sc = ShortcutStore.shortcut(for: .clipboardHistory)?.display ?? "no shortcut"
        top.add(Kit.hstack([
            Kit.symbol("doc.on.clipboard", size: 22, color: ModuleID.clipboard.tint),
            Kit.vstack([Kit.label("\(store.count) items · \(store.pinned().count) pinned", size: 15, weight: .semibold),
                        Kit.label("\(ByteCountFormatter.string(fromByteCount: Int64(store.diskUsage()), countStyle: .file)) on this Mac · never uploaded",
                                  size: 11.5, color: .secondaryLabelColor)], spacing: 2),
            Kit.spacer(),
            Kit.button("Open Clipboard  \(sc)", symbol: "magnifyingglass", prominent: true) { ClipboardPanel.shared.show() },
        ], spacing: 12))
        views.append(top)

        // Shortcut
        let keys = Card(title: "Shortcut")
        var right: [NSView] = []
        if let p = AppDelegate.shared?.shortcutProblem(.clipboardHistory) { right.append(Kit.label("⚠︎ \(p)", size: 11, color: .systemOrange)) }
        right.append(RecorderButton(action: .clipboardHistory))
        keys.add(SettingRow("Open clipboard history", detail: "Works in any app, on the display you're using", symbol: "keyboard",
                            control: Kit.hstack(right, spacing: 8)))
        var right2: [NSView] = []
        if let p = AppDelegate.shared?.shortcutProblem(.typeClipboard) { right2.append(Kit.label("⚠︎ \(p)", size: 11, color: .systemOrange)) }
        right2.append(RecorderButton(action: .typeClipboard))
        keys.add(SettingRow("Type the clipboard", detail: "For fields that block pasting: types what you copied as key presses", symbol: "keyboard.badge.ellipsis",
                            control: Kit.hstack(right2, spacing: 8)))
        views.append(keys)

        // Smart search
        let ai = Card(title: "Smart search", subtitle: "Type what you remember: \"python code from yesterday\", \"zoom link from slack\", \"that address\". Everything runs on this Mac.")
        ai.add(SettingRow("On-device AI", detail: ClipAI.shared.modelStatus, symbol: "sparkles",
                          control: Kit.toggle(Prefs.clipboardAI) { Prefs.clipboardAI = $0; if $0 { ClipAI.shared.backfill() } }))
        ai.add(SettingRow("Text inside images", detail: "Copied images and screenshots are read (OCR), so you can search for words in them",
                          symbol: "text.viewfinder", control: Kit.label("On", size: 12, weight: .medium, color: .systemGreen)))
        views.append(ai)

        // Pasting
        let paste = Card(title: "Pasting")
        let trusted = AXIsProcessTrusted()
        paste.add(SettingRow("⏎ pastes into the app you were in", detail: trusted
                                ? "Allowed. MacPanda sends ⌘V for you after you pick an item."
                                : "Needs Accessibility so MacPanda can press ⌘V for you. Without it, ⏎ copies and you press ⌘V.",
                             symbol: "arrow.down.doc",
                             control: Kit.hstack((trusted ? [] : [Kit.button("Allow…") { Permissions.requestAccessibility() }])
                                + [Kit.toggle(Prefs.clipboardPasteDirectly) { Prefs.clipboardPasteDirectly = $0 }], spacing: 8)))
        paste.add(SettingRow("Type where pasting is blocked", detail: "Password fields get the text typed, and if a page refuses ⌘V (many bank forms do), MacPanda types it instead. ⌥⏎ in the panel always types.",
                             symbol: "keyboard", control: Kit.toggle(Prefs.clipboardSmartTyping) { Prefs.clipboardSmartTyping = $0 }))
        paste.add(SettingRow("Lists, numbering and Markdown", detail: "Copied web text keeps its 1. 2. 3. and bullets even where only plain text can be pasted. ⌘T offers Markdown, plain, and formatted versions.",
                             symbol: "list.number", control: Kit.label("On", size: 12, weight: .medium, color: .systemGreen)))
        views.append(paste)

        // iPhone
        views.append(universalClipboardCard())

        // History limits
        let hist = Card(title: "History")
        let sizes = [200, 500, 1000, 2500, 5000]
        hist.add(SettingRow("Keep up to", detail: "Pinned items don't count and are never removed",
                            control: Kit.popup(sizes.map { "\($0) items" }, selected: sizes.firstIndex(of: Prefs.clipboardMaxItems) ?? 2) {
                                Prefs.clipboardMaxItems = sizes[$0]; ClipHistory.shared.pruneNow()
                            }))
        let days = [7, 30, 90, 365]
        hist.add(SettingRow("For", detail: "Older items are removed automatically; pinned items stay forever",
                            control: Kit.popup(days.map { $0 == 365 ? "1 year" : "\($0) days" }, selected: days.firstIndex(of: Prefs.clipboardMaxDays) ?? 1) {
                                Prefs.clipboardMaxDays = days[$0]; ClipHistory.shared.pruneNow()
                            }))
        hist.add(SettingRow("Clear history", detail: "Removes everything except pinned items", symbol: "trash",
                            control: Kit.button("Clear…") {
                                let a = NSAlert()
                                a.messageText = "Clear clipboard history?"
                                a.informativeText = "\(ClipStore.shared.count - ClipStore.shared.pinned().count) items will be deleted. Pinned items stay."
                                a.addButton(withTitle: "Clear"); a.addButton(withTitle: "Cancel")
                                if a.runModal() == .alertFirstButtonReturn { ClipStore.shared.clearUnpinned() }
                                NotificationCenter.default.post(name: Modules.didChange, object: nil)
                            }))
        views.append(hist)

        // Passwords
        let pw = Card(title: "Passwords & keys")
        pw.add(SettingRow("Save passwords", detail: "Passwords and codes copied from password managers (Passwords, 1Password, Bitwarden…) are kept in history like anything else, marked with 🔑",
                          symbol: "key", control: Kit.toggle(Prefs.clipboardSavePasswords) { Prefs.clipboardSavePasswords = $0 }))
        pw.add(SettingRow("Hide them on screen", detail: "Show passwords and API keys as •••• until you press Show. Handy while screen sharing",
                          symbol: "eye.slash", control: Kit.toggle(Prefs.clipboardHidePasswords) { Prefs.clipboardHidePasswords = $0 }))
        pw.add(Kit.wrapping("History is stored only on this Mac, in your user Library, readable by apps running as you. Delete any item with ⌘⌫, or clear history above.",
                            size: 11, color: .tertiaryLabelColor, width: 580))
        views.append(pw)

        // Excluded apps
        let ex = Card(title: "Never record from", subtitle: "Password managers already mark their copies as private; these apps are skipped entirely.")
        for id in Prefs.clipboardExcludedApps {
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            let name = url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
            ex.add(SettingRow(name, detail: url == nil ? "Not installed" : id, symbol: "nosign",
                              control: Kit.button("Remove") {
                                  Prefs.clipboardExcludedApps.removeAll { $0 == id }
                                  NotificationCenter.default.post(name: Modules.didChange, object: nil)
                              }))
        }
        ex.add(Kit.button("Add app…", symbol: "plus") {
            let p = NSOpenPanel()
            p.directoryURL = URL(fileURLWithPath: "/Applications")
            p.allowedContentTypes = [.application]
            p.allowsMultipleSelection = true
            if p.runModal() == .OK {
                let ids = p.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
                Prefs.clipboardExcludedApps = Array(Set(Prefs.clipboardExcludedApps + ids)).sorted()
                NotificationCenter.default.post(name: Modules.didChange, object: nil)
            }
        })
        views.append(ex)
        return page(views)
    }

    /// The iPhone/iPad sync checklist (Apple's Universal Clipboard).
    static func universalClipboardCard() -> Card {
        let s = UniversalClipboard.status()
        let c = Card(title: "iPhone & iPad sync",
                     subtitle: "Apple's Universal Clipboard sends what you copy (or pick here) to your nearby iPhone or iPad, ready to paste there. It keeps the latest item for a short while.")
        func row(_ title: String, _ ok: Bool?, _ detail: String, _ fix: (String, URL)?) {
            let badge = ok == nil ? Kit.symbol("questionmark.circle", size: 15, color: .secondaryLabelColor)
                : Kit.symbol(ok! ? "checkmark.circle.fill" : "exclamationmark.circle.fill", size: 15, color: ok! ? .systemGreen : .systemOrange)
            let control: NSView = (ok == false && fix != nil) ? Kit.button(fix!.0) { NSWorkspace.shared.open(fix!.1) } : NSView()
            c.add(Kit.hstack([badge, SettingRow(title, detail: detail, control: control)], spacing: 10))
        }
        row("Handoff on this Mac", s.handoff, "System Settings → General → AirDrop & Handoff", ("Turn on…", UniversalClipboard.handoffSettings))
        row("Signed in to iCloud", s.iCloud, "Use the same Apple Account on your iPhone", ("Sign in…", UniversalClipboard.appleAccountSettings))
        row("Wi-Fi on", s.wifi, "Both devices need Wi-Fi and Bluetooth on (no need for the same network)", ("Wi-Fi…", UniversalClipboard.wifiSettings))
        row("On your iPhone", nil, "Settings → General → AirPlay & Continuity → Handoff on; keep it nearby and unlocked", nil)
        return c
    }
}
