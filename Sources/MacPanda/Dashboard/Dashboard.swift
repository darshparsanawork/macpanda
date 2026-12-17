import AppKit
import ServiceManagement

/// The MacPanda Dashboard: a sidebar of tools and one settings page per tool.
/// The whole view tree is created on open and released on close (zero cost when hidden).
@MainActor
final class Dashboard: NSWindowController, NSWindowDelegate {
    enum Page: String, CaseIterable {
        case home, screenshot, clipboard, fileTools = "filetools", videos, menuBarIcons = "icons", linkCleaner = "links", aiUsage = "ai", battery
        case menuBar = "menubar", general, about

        /// The tool this page belongs to (nil for app pages).
        var module: ModuleID? { ModuleID.allCases.first { $0.page == self } }

        var title: String {
            if let m = module { return m.name }
            switch self {
            case .home: return "Home"
            case .menuBar: return "Menu Bar"
            case .general: return "General"
            default: return "About"
            }
        }

        var symbol: String {
            if let m = module { return m.symbol }
            switch self {
            case .home: return "square.grid.2x2"
            case .menuBar: return "menubar.rectangle"
            case .general: return "gearshape"
            default: return "info.circle"
            }
        }
    }

    private static var shared: Dashboard?

    static func show(_ page: Page = .home) {
        if shared == nil { shared = Dashboard() }
        shared?.select(page)
        if SelfTest.isRunning {
            shared?.window?.setFrameOrigin(NSPoint(x: -30000, y: -30000))
            shared?.window?.orderBack(nil)
            return
        }
        shared?.window?.presentOnActiveScreen()
        Log.event("dashboard window \(shared?.window?.windowNumber ?? 0) page \(page.rawValue)")
    }

    static func close() { shared?.window?.close() }
    static var windowForTesting: NSWindow? { shared?.window }

    private var page: Page = .home
    private let sidebar = NSStackView()
    private var sidebarItems: [Page: SidebarItem] = [:]
    private let scroll = NSScrollView()
    private let pageDoc = FlippedView()
    private var observers: [NSObjectProtocol] = []

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "MacPanda"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 820, height: 520)
        window.collectionBehavior = [.moveToActiveSpace]
        super.init(window: window)
        window.delegate = self
        build()
        window.center()
        for name in [Modules.didChange, FileTools.ffmpegDidChange, ChargeLimit.didChange, LinkCleaner.didClean, AIUsage.didChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reload() }
            })
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        observers.forEach(NotificationCenter.default.removeObserver)
        Self.shared = nil
        DispatchQueue.main.async { Memory.relieve() }
    }

    func windowDidBecomeKey(_ notification: Notification) { reload() }   // pick up permission changes etc.

    // MARK: Layout

    private func build() {
        guard let window else { return }
        let root = NSView()

        let side = NSVisualEffectView()
        side.material = .sidebar
        side.blendingMode = .behindWindow
        side.translatesAutoresizingMaskIntoConstraints = false

        let logo = NSImageView(image: NSApp.applicationIconImage)
        logo.translatesAutoresizingMaskIntoConstraints = false
        logo.widthAnchor.constraint(equalToConstant: 30).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 30).isActive = true
        let brand = Kit.hstack([logo, Kit.label("MacPanda", size: 16, weight: .bold)], spacing: 8)

        sidebar.orientation = .vertical
        sidebar.alignment = .leading
        sidebar.spacing = 2
        sidebar.addArrangedSubview(brand)
        sidebar.setCustomSpacing(18, after: brand)
        addSection("OVERVIEW")
        add(.home)
        addSection("TOOLS")
        for m in ModuleID.allCases where m.isAvailable { add(m.page) }
        let soon = Kit.label("More tools coming", size: 11, color: .tertiaryLabelColor)
        let soonRow = Kit.hstack([NSView(frame: NSRect(x: 0, y: 0, width: 6, height: 1)), soon, Kit.spacer()])
        sidebar.addArrangedSubview(soonRow)
        soonRow.widthAnchor.constraint(equalTo: sidebar.widthAnchor).isActive = true
        sidebar.setCustomSpacing(18, after: soonRow)
        addSection("APP")
        add(.menuBar)
        add(.general)
        add(.about)
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        side.addSubview(sidebar)

        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        pageDoc.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = pageDoc

        root.addSubview(side)
        root.addSubview(scroll)
        NSLayoutConstraint.activate([
            side.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            side.topAnchor.constraint(equalTo: root.topAnchor),
            side.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            side.widthAnchor.constraint(equalToConstant: 214),
            sidebar.topAnchor.constraint(equalTo: side.topAnchor, constant: 52),
            sidebar.leadingAnchor.constraint(equalTo: side.leadingAnchor, constant: 14),
            sidebar.trailingAnchor.constraint(equalTo: side.trailingAnchor, constant: -14),
            scroll.leadingAnchor.constraint(equalTo: side.trailingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            pageDoc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
        for item in sidebarItems.values { item.widthAnchor.constraint(equalTo: sidebar.widthAnchor).isActive = true }
        window.contentView = root
    }

    private func addSection(_ s: String) {
        let l = Kit.label(s, size: 10.5, weight: .semibold, color: .tertiaryLabelColor)
        let wrap = Kit.hstack([NSView(frame: NSRect(x: 0, y: 0, width: 4, height: 1)), l, Kit.spacer()])
        sidebar.addArrangedSubview(wrap)
        wrap.widthAnchor.constraint(equalTo: sidebar.widthAnchor).isActive = true
        sidebar.setCustomSpacing(4, after: wrap)
    }

    private func add(_ p: Page) {
        let item = SidebarItem(page: p) { [weak self] in self?.select(p) }
        sidebarItems[p] = item
        sidebar.addArrangedSubview(item)
        if p == .home { sidebar.setCustomSpacing(16, after: item) }
    }

    func select(_ p: Page) {
        page = p
        for (k, v) in sidebarItems { v.isSelectedItem = k == p }
        reload()
        if let content = pageDoc.subviews.first { Motion.reveal(content, offset: 10) }
        scroll.contentView.scroll(to: .zero)
    }

    private func reload() {
        pageDoc.subviews.forEach { $0.removeFromSuperview() }
        for m in ModuleID.allCases { sidebarItems[m.page]?.dimmed = !Modules.isEnabled(m) }
        let content: NSView
        switch page {
        case .home: content = DashboardPages.home(navigate: { [weak self] in self?.select($0) })
        case .screenshot: content = DashboardPages.screenshot()
        case .fileTools: content = DashboardPages.fileTools()
        case .linkCleaner: content = DashboardPages.linkCleaner()
        case .videos: content = DashboardPages.videos()
        case .menuBarIcons: content = DashboardPages.menuBarIcons()
        case .battery: content = DashboardPages.battery()
        case .clipboard: content = DashboardPages.clipboard()
        case .aiUsage: content = AIUsagePage.build()
        case .menuBar: content = DashboardPages.menuBar()
        case .general: content = DashboardPages.general()
        case .about: content = DashboardPages.about()
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        pageDoc.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: pageDoc.leadingAnchor, constant: 32),
            content.trailingAnchor.constraint(lessThanOrEqualTo: pageDoc.trailingAnchor, constant: -32),
            content.widthAnchor.constraint(equalToConstant: 640),
            content.topAnchor.constraint(equalTo: pageDoc.topAnchor, constant: 44),
            content.bottomAnchor.constraint(equalTo: pageDoc.bottomAnchor, constant: -32),
        ])
    }
}

/// Sidebar navigation row.
final class SidebarItem: NSControl {
    private let page: Dashboard.Page
    private let onPick: @MainActor () -> Void
    var isSelectedItem = false { didSet { needsDisplay = true } }
    var dimmed = false { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }

    init(page: Dashboard.Page, onPick: @escaping @MainActor () -> Void) {
        self.page = page
        self.onPick = onPick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 30).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        setAccessibilityRole(.button)
        setAccessibilityLabel(page.title)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if isSelectedItem || hovering {
            (isSelectedItem ? NSColor.controlAccentColor.withAlphaComponent(0.22) : NSColor.labelColor.withAlphaComponent(0.06)).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        }
        let color: NSColor = isSelectedItem ? .controlAccentColor : (dimmed ? .tertiaryLabelColor : .secondaryLabelColor)
        if let img = NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium).applying(.init(paletteColors: [color]))) {
            let s = img.size
            img.draw(in: NSRect(x: 10 + (20 - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height))
        }
        let text = page.title + (dimmed ? "  · off" : "")
        NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: isSelectedItem ? .semibold : .regular),
            .foregroundColor: dimmed ? NSColor.tertiaryLabelColor : NSColor.labelColor,
        ]).draw(at: NSPoint(x: 38, y: (bounds.height - 16) / 2))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPick() }
    }
    override func accessibilityPerformPress() -> Bool { onPick(); return true }
}
