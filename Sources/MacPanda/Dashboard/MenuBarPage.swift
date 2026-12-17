import AppKit

/// Dashboard → Menu Bar: which widgets the 🐼 panel shows and in what order, which tiles each tool
/// shows, and the optional separate icons (Clipboard, AI Usage).
extension DashboardPages {
    static func menuBar() -> NSView {
        var views: [NSView] = [
            Kit.vstack([Kit.label("Menu Bar", size: 26, weight: .bold),
                        Kit.wrapping("Click 🐼 for your widgets. Arrange them here; right-click 🐼 for the classic menu.", size: 13, width: 600)], spacing: 4),
        ]

        // Widgets: order + visibility
        let w = Card(title: "Widgets in the 🐼 panel", subtitle: "Top to bottom. Widgets of tools you've switched off are skipped.")
        let order = Prefs.menuBarWidgetOrder
        let visible = Set(Prefs.menuBarWidgets)
        for (i, widget) in order.enumerated() {
            let up = Kit.button("", symbol: "chevron.up") { move(widget, -1) }
            let down = Kit.button("", symbol: "chevron.down") { move(widget, 1) }
            up.isEnabled = i > 0; down.isEnabled = i < order.count - 1
            let on = Modules.isEnabled(widget.module)
            let detail = on ? widget.detail : "\(widget.module.name) is switched off"
            w.add(SettingRow(widget.module.name, detail: detail, symbol: widget.module.symbol,
                             control: Kit.hstack([up, down, Kit.toggle(visible.contains(widget)) { v in
                                 Prefs.setWidget(widget, visible: v)
                                 NotificationCenter.default.post(name: Modules.didChange, object: nil)
                             }], spacing: 6)))
        }
        views.append(w)

        // Tiles
        let tiles = Card(title: "Tiles", subtitle: "Which actions the Screenshot and File Tools widgets show.")
        var pins = Prefs.menuBarPins
        for a in Action.allCases where a.module == .screenshot || a.module == .fileTools {
            tiles.add(SettingRow(a.title, detail: a.module.name, symbol: a.symbol, control: Kit.toggle(pins.contains(a.rawValue)) { on in
                pins = Prefs.menuBarPins
                if on { if !pins.contains(a.rawValue) { pins.append(a.rawValue) } } else { pins.removeAll { $0 == a.rawValue } }
                Prefs.menuBarPins = pins
            }))
        }
        views.append(tiles)

        // Extra icons
        let extra = Card(title: "Separate icons", subtitle: "Extra icons next to 🐼 for one-click access. Hold ⌘ and drag any icon to move it.")
        extra.add(SettingRow("AI Usage", detail: "Shows your highest live limit (e.g. 42%); click for all accounts", symbol: "sparkles",
                             control: Kit.hstack([Kit.popup(["Icon + %", "Icon only"], selected: Prefs.extraIconAIShowsPercent ? 0 : 1) {
                                 Prefs.extraIconAIShowsPercent = $0 == 0; ExtraStatusItems.shared.sync()
                             }, Kit.toggle(Prefs.extraIconAI) { Prefs.extraIconAI = $0; ExtraStatusItems.shared.sync() }], spacing: 8)))
        extra.add(SettingRow("Clipboard", detail: "Opens the clipboard window", symbol: "doc.on.clipboard",
                             control: Kit.toggle(Prefs.extraIconClipboard) { Prefs.extraIconClipboard = $0; ExtraStatusItems.shared.sync() }))
        views.append(extra)
        return page(views)
    }

    private static func move(_ w: MenuWidget, _ delta: Int) {
        var order = Prefs.menuBarWidgetOrder
        guard let i = order.firstIndex(of: w) else { return }
        let j = min(max(0, i + delta), order.count - 1)
        order.swapAt(i, j)
        Prefs.menuBarWidgetOrder = order
        NotificationCenter.default.post(name: Modules.didChange, object: nil)
    }
}
