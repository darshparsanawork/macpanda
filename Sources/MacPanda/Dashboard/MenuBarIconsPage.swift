import AppKit

/// Dashboard → Menu Bar Icons: the layout editor (move icons between Shown / Hidden / Always hidden)
/// and how hidden icons come back.
extension DashboardPages {
    static func menuBarIcons() -> NSView {
        var views: [NSView] = [moduleHeader(.menuBarIcons)]
        guard Modules.isEnabled(.menuBarIcons) else {
            views.append(Kit.wrapping("Menu Bar Icons is off. Switch it on above: a small ‹ appears next to 🐼. Icons you put to its left hide until you click it, hover the menu bar or press a shortcut, so your menu bar stays clean and nothing disappears behind the notch.", size: 13, width: 640))
            return page(views)
        }
        guard AXIsProcessTrusted() else {
            let c = Card(title: "One permission needed")
            c.add(SettingRow("Accessibility", detail: "To see where your menu bar icons are and to open or move them. Hiding itself works without it.",
                             symbol: "lock.shield", control: Kit.button("Allow…", prominent: true) { Permissions.requestAccessibility() }))
            views.append(c)
            views.append(howCard())
            return page(views)
        }

        let m = MenuBarManager.shared
        let layout = m.layout()
        let notch = notchReport(layout)
        if let n = notch { views.append(n) }

        let mineID = ProcessInfo.processInfo.processIdentifier
        for section in MenuBarManager.Section.allCases {
            if section == .alwaysHidden && !Prefs.menuBarAlwaysHiddenSection { continue }
            let entries = layout.filter { $0.section == section }
            let subtitle: String
            switch section {
            case .shown: subtitle = MenuBarManager.usesNative ? "Always visible, right of ‹. On macOS 27, macOS's own icons always stay here." : "Always visible, right of ‹."
            case .hidden: subtitle = "Appear when you click ‹ (or hover / shortcut), then hide again."
            case .alwaysHidden: subtitle = "Never in the menu bar; open them from the Panda Bar or Search."
            }
            let card = Card(title: "\(section.title)  ·  \(entries.count)", subtitle: subtitle)
            if entries.isEmpty {
                card.add(Kit.label(section == .shown ? "Nothing here." : "Nothing hidden yet. Use the buttons on an icon above, or ⌘-drag icons left of ‹.",
                                   size: 12, color: .secondaryLabelColor))
            }
            for e in entries.reversed() {   // right to left, like the menu bar reads from 🐼
                var buttons: [NSView] = []
                let isMe = e.item.pid == mineID
                // macOS 27 always shows its own icons (remove them in System Settings › Menu Bar instead).
                let pinned = isMe || (MenuBarManager.usesNative && e.item.isSystem)
                if pinned && !isMe {
                    buttons.append(Kit.label("Kept by macOS", size: 11, color: .tertiaryLabelColor))
                }
                for target in MenuBarManager.Section.allCases where target != section && !pinned {
                    if target == .alwaysHidden && !Prefs.menuBarAlwaysHiddenSection { continue }
                    let title = target == .shown ? "Show" : target == .hidden ? "Hide" : "Always Hide"
                    let sym = target == .shown ? "eye" : target == .hidden ? "eye.slash" : "eye.trianglebadge.exclamationmark"
                    let b = Kit.button(title, symbol: sym) {
                        Task { @MainActor in
                            let r = await MenuBarMover.move(e.item, to: target)
                            if case .failed(let why) = r { Toast.show("Couldn't move \(e.item.displayName)", symbol: "exclamationmark.triangle", detail: why, duration: 3) }
                            Dashboard.show(.menuBarIcons)
                        }
                    }
                    b.controlSize = .small
                    buttons.append(b)
                }
                let open = Kit.button("", symbol: "arrow.up.forward.square") { MenuBarManager.shared.open(e.item) }
                open.controlSize = .small
                open.toolTip = "Open its menu"
                buttons.insert(open, at: 0)
                let icon = NSImageView(image: MenuBarSymbols.image(e.item) ?? NSImage())
                icon.translatesAutoresizingMaskIntoConstraints = false
                icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
                icon.heightAnchor.constraint(equalToConstant: 18).isActive = true
                let detail = e.item.isSystem ? "macOS" : [e.item.appName == e.item.displayName ? nil : e.item.appName,
                                                          MenuBarManager.usesNative && (Prefs.menuBarHiddenApps.contains(e.item.bundleID ?? "") || Prefs.menuBarAlwaysApps.contains(e.item.bundleID ?? "")) ? "all of this app's icons move together" : nil]
                    .compactMap { $0 }.joined(separator: " · ")
                card.add(Kit.hstack([icon, Kit.vstack([Kit.label(e.item.displayName, size: 12.5, weight: .medium),
                                                       Kit.label(detail.isEmpty ? " " : detail, size: 10.5, color: .secondaryLabelColor)], spacing: 1),
                                     Kit.spacer()] + buttons, spacing: 8))
            }
            views.append(card)
        }

        let actions = Card(title: "Quick setup")
        actions.add(SettingRow("Hide everything except Apple's", detail: "Moves every third-party icon behind ‹. Wi-Fi, battery, sound and the clock stay.",
                               symbol: "wand.and.stars", control: Kit.button("Tidy Up") {
            Task { @MainActor in
                let toHide = MenuBarManager.shared.layout().filter { $0.section == .shown && !$0.item.isSystem && $0.item.bundleID?.hasPrefix("com.apple.") != true
                    && $0.item.pid != ProcessInfo.processInfo.processIdentifier }
                var failed = 0
                for e in toHide { if case .failed = await MenuBarMover.move(e.item, to: .hidden) { failed += 1 } }
                Toast.show("Hid \(toHide.count - failed) icons", symbol: "eye.slash", detail: failed > 0 ? "\(failed) couldn't be moved" : nil, duration: 2.5)
                Dashboard.show(.menuBarIcons)
            }
        }))
        actions.add(SettingRow("Show everything", detail: "Moves ‹ to the far left, so no icon is hidden", symbol: "eye",
                               control: Kit.button("Show All") {
            Task { @MainActor in
                if case .failed(let why) = await MenuBarMover.showAll() { Toast.show("Couldn't show everything", symbol: "exclamationmark.triangle", detail: why, duration: 3) }
                Dashboard.show(.menuBarIcons)
            }
        }))
        actions.add(SettingRow("Refresh", detail: "Re-read the menu bar (after installing an app, say)", symbol: "arrow.clockwise",
                               control: Kit.button("Refresh") { Dashboard.show(.menuBarIcons) }))
        views.append(actions)

        // Behaviour
        let opts = Card(title: "Showing hidden icons")
        opts.add(SettingRow("Click ‹ shows them", detail: "Automatic: in the menu bar when they fit, else in the Panda Bar below it (notch, small screens)",
                            symbol: "cursorarrow.click",
                            control: Kit.popup(["Automatic", "In the menu bar", "In the Panda Bar"], selected: Prefs.menuBarRevealStyle) { Prefs.menuBarRevealStyle = $0 }))
        opts.add(SettingRow("Show when I hover the right side of the menu bar", detail: "After a short pause, so passing the pointer by does nothing",
                            symbol: "hand.point.up.left", control: Kit.toggle(Prefs.menuBarShowOnHover) { MenuBarManager.shared.setHover($0) }))
        opts.add(SettingRow("Hide them again", detail: "Automatically after a while (not while your pointer is in the menu bar or a menu is open), or only when you click ‹", symbol: "timer",
                            control: Kit.popup(["When I click ‹", "After 5 seconds", "After 10 seconds", "After 30 seconds"], selected: [0, 5, 10, 30].firstIndex(of: Prefs.menuBarRehideSeconds) ?? 0) {
                                Prefs.menuBarRehideSeconds = [0, 5, 10, 30][$0]
                            }))
        opts.add(SettingRow("Always-hidden section", detail: "A second divider (◌): icons left of it never show in the menu bar",
                            symbol: "eye.trianglebadge.exclamationmark",
                            control: Kit.toggle(Prefs.menuBarAlwaysHiddenSection) { Prefs.menuBarAlwaysHiddenSection = $0; MenuBarManager.shared.syncAlwaysDivider(); Dashboard.show(.menuBarIcons) }))
        opts.add(SettingRow("Show the ‹ while icons are hidden", detail: "Off: the menu bar shows only your icons; hover or the shortcut brings the rest", symbol: "chevron.compact.left",
                            control: Kit.toggle(Prefs.menuBarDividerVisible) { Prefs.menuBarDividerVisible = $0; MenuBarManager.shared.setCollapsed(MenuBarManager.shared.collapsed) }))
        for a in [Action.toggleHiddenIcons, .searchMenuBar] {
            var right: [NSView] = []
            if let p = AppDelegate.shared?.shortcutProblem(a) { right.append(Kit.label("⚠︎ \(p)", size: 11, color: .systemOrange)) }
            right.append(RecorderButton(action: a))
            opts.add(SettingRow(a.title, detail: a.subtitle, symbol: a.symbol, control: Kit.hstack(right, spacing: 8)))
        }
        views.append(opts)
        views.append(howCard())
        return page(views)
    }

    private static func howCard() -> NSView {
        let c = Card(title: "Arranging by hand")
        c.add(Kit.wrapping("Hold ⌘ and drag any icon in the menu bar. Icons left of ‹ are hidden; right of it, shown. macOS remembers the order. Right-click ‹ for options; ⌥-click it for the Panda Bar.", size: 12, width: 620))
        return c
    }

    /// Icons the notch (or a narrow screen) is covering right now.
    private static func notchReport(_ layout: [(item: MenuBarItem, section: MenuBarManager.Section)]) -> NSView? {
        guard let s = NSScreen.screens.first(where: { $0.auxiliaryTopRightArea != nil }),
              let left = s.auxiliaryTopLeftArea, let right = s.auxiliaryTopRightArea else { return nil }
        // AX frames are top-left based; the notch spans [left.maxX, right.minX] in the screen's x.
        let covered = layout.filter { e in
            e.section == .shown && e.item.frame.minY < s.frame.height && e.item.frame.midX > s.frame.minX + left.maxX - 4 && e.item.frame.midX < s.frame.minX + right.minX + 4
        }
        guard !covered.isEmpty else { return nil }
        let c = Card(title: "\(covered.count) icon\(covered.count == 1 ? " is" : "s are") behind the notch",
                     subtitle: covered.map(\.item.displayName).joined(separator: ", ") + ". Hide a few icons you rarely use and they come back.")
        return c
    }
}
