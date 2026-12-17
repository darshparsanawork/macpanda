import AppKit

/// Thread-safe overall progress for jobs that run several files side by side.
final class ProgressTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var parts: [Double]
    init(count: Int) { parts = Array(repeating: 0, count: max(count, 1)) }
    /// Records item `i` at `fraction` and returns (files finished, overall 0…1).
    func update(_ i: Int, _ fraction: Double) -> (Int, Double) {
        lock.lock(); defer { lock.unlock() }
        if i >= 0 && i < parts.count { parts[i] = max(parts[i], min(max(fraction, 0), 1)) }
        return (parts.filter { $0 >= 1 }.count, parts.reduce(0, +) / Double(parts.count))
    }
}

/// The small progress card for one-click actions from Finder: what's running, how far, Cancel;
/// then the result ("✓ 5 files · 3.2 s · 1.2 GB → 180 MB") with Show in Finder. Several jobs stack.
@MainActor
final class JobHUD {
    private static var live: [JobHUD] = []

    var onCancel: (() -> Void)?
    private let panel: NSPanel
    private let icon = NSImageView()
    private let spinner = NSProgressIndicator()
    private let title = Kit.label("", size: 13, weight: .semibold)
    private let detail = Kit.label("", size: 11.5, color: .secondaryLabelColor)
    private let bar = ThinBar()
    private var button: NSButton!
    private let total: Int
    private var outputs: [URL] = []
    private var finished = false
    private let started = Date()
    private var undoButton: NSButton!
    /// Why the batch is being slowed down (battery, heat, memory), shown under the progress.
    var gentleReason: String?

    static func show(title: String, total: Int) -> JobHUD {
        let h = JobHUD(title: title, total: total)
        live.append(h)
        h.place()
        h.panel.orderFrontRegardless()
        Motion.popIn(h.panel, rise: 14, duration: 0.22)
        return h
    }

    private init(title t: String, total: Int) {
        self.total = total
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 78),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let fx = NSVisualEffectView()
        fx.material = .hudWindow
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 14
        fx.layer?.masksToBounds = true
        panel.contentView = fx

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        icon.isHidden = true
        icon.symbolConfiguration = .init(pointSize: 18, weight: .semibold)
        title.stringValue = t
        title.textColor = .white
        detail.stringValue = total > 1 ? "Starting \(total) files…" : "Working…"
        detail.textColor = NSColor.white.withAlphaComponent(0.7)
        button = Kit.button("", symbol: "xmark.circle.fill") { [weak self] in self?.buttonPressed() }
        button.isBordered = false
        button.contentTintColor = NSColor.white.withAlphaComponent(0.7)
        button.toolTip = "Cancel"
        undoButton = Kit.button("Undo", symbol: "arrow.uturn.backward") { [weak self] in self?.undo() }
        undoButton.isHidden = true
        undoButton.controlSize = .small

        let lead = NSView()
        for v in [spinner, icon] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            lead.addSubview(v)
            v.centerXAnchor.constraint(equalTo: lead.centerXAnchor).isActive = true
            v.centerYAnchor.constraint(equalTo: lead.centerYAnchor).isActive = true
        }
        lead.translatesAutoresizingMaskIntoConstraints = false
        lead.widthAnchor.constraint(equalToConstant: 24).isActive = true
        lead.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let text = Kit.vstack([title, detail, bar], spacing: 4)
        let row = Kit.hstack([lead, text, undoButton, button], spacing: 10)
        row.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: fx.leadingAnchor), row.trailingAnchor.constraint(equalTo: fx.trailingAnchor),
            row.topAnchor.constraint(equalTo: fx.topAnchor), row.bottomAnchor.constraint(equalTo: fx.bottomAnchor),
            bar.widthAnchor.constraint(equalToConstant: 280),
            title.widthAnchor.constraint(lessThanOrEqualToConstant: 280), detail.widthAnchor.constraint(lessThanOrEqualToConstant: 280),
        ])
    }

    /// Bottom centre of the screen under the pointer, stacked above earlier cards.
    private func place() {
        if SelfTest.isRunning { panel.setFrameOrigin(NSPoint(x: -30000, y: -30000)); return }
        let screen = NSScreen.underMouse.visibleFrame
        let index = Self.live.firstIndex { $0 === self } ?? 0
        panel.setFrameOrigin(NSPoint(x: screen.midX - 190, y: screen.minY + 90 + CGFloat(index) * 88))
    }

    var viewForDemo: NSView? { panel.contentView }

    func update(done: Int, fraction: Double) {
        guard !finished else { return }
        bar.value = fraction
        var parts = [total > 1 ? "\(done) of \(total) done" : "\(Int(fraction * 100))%"]
        if let eta = Self.eta(started: started, fraction: fraction) { parts.append(eta) }
        if let g = gentleReason { parts.append(g) }
        detail.stringValue = parts.joined(separator: " · ")
    }

    func finish(ok: Bool, message: String, detail d: String?, outputs: [URL], longJob: Bool = false) {
        finished = true
        self.outputs = outputs
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        icon.isHidden = false
        icon.image = NSImage(systemSymbolName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", accessibilityDescription: nil)
        icon.contentTintColor = ok ? .systemGreen : .systemOrange
        bar.isHidden = true
        title.stringValue = message
        detail.stringValue = d ?? (ok ? "Selected in Finder" : "")
        if ok && !outputs.isEmpty {
            button.image = NSImage(systemSymbolName: "folder", accessibilityDescription: "Show in Finder")
            button.toolTip = "Show in Finder"
            undoButton.isHidden = SelfTest.isRunning
        }
        // A long job stays until you look at it (and plays a soft sound); short ones fade out.
        if longJob && ok { NSSound(named: "Glass")?.play(); return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: ok ? 6_000_000_000 : 8_000_000_000)
            self.dismiss()
        }
    }

    private func buttonPressed() {
        if finished {
            if !outputs.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(Array(outputs.prefix(200))) }
            dismiss()
        } else {
            onCancel?()
        }
    }

    /// Moves what was just made to the Trash (the originals are never touched).
    private func undo() {
        let made = outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
        NSWorkspace.shared.recycle(made) { _, _ in }
        title.stringValue = "Undone · \(made.count) file\(made.count == 1 ? "" : "s") moved to the Trash"
        detail.stringValue = "Originals untouched"
        undoButton.isHidden = true
        outputs = []
        button.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")
        Task { @MainActor in try? await Task.sleep(nanoseconds: 2_500_000_000); self.dismiss() }
    }

    /// "about 40 s left" once there's enough progress to tell.
    static func eta(started: Date, fraction: Double) -> String? {
        let elapsed = Date().timeIntervalSince(started)
        guard fraction > 0.05, fraction < 0.99, elapsed > 2 else { return nil }
        let left = elapsed / fraction * (1 - fraction)
        if left < 5 { return "a few seconds left" }
        if left < 90 { return "about \(Int(left.rounded())) s left" }
        return "about \(Int((left / 60).rounded())) min left"
    }

    private func dismiss() {
        guard Self.live.contains(where: { $0 === self }) else { return }
        Motion.fadeOut(panel, duration: 0.25) { [weak self] in
            guard let self else { return }
            self.panel.orderOut(nil)
            Self.live.removeAll { $0 === self }
            Self.live.forEach { $0.place() }
        }
    }

    /// "✓ 5 files · 3.2 s · 1.2 GB → 180 MB"
    static func summary(files: Int, seconds: Double, before: Int64, after: Int64) -> String {
        let fmt = { (b: Int64) in ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
        var s = "Done · \(files) file\(files == 1 ? "" : "s") · \(String(format: seconds < 10 ? "%.1f" : "%.0f", seconds)) s"
        if after > 0 && before > 0 && after < before { s += " · \(fmt(before)) → \(fmt(after))" }
        return s
    }
}

/// A slim rounded progress bar (draws the same on screen and in snapshots).
final class ThinBar: NSView {
    var value: Double = 0 { didSet { needsDisplay = true } }
    var tint: NSColor = .controlAccentColor
    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 5).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.withAlphaComponent(0.15).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 2.5, yRadius: 2.5).fill()
        var f = bounds
        f.size.width = max(value > 0 ? 5 : 0, bounds.width * min(max(value, 0), 1))
        tint.setFill()
        NSBezierPath(roundedRect: f, xRadius: 2.5, yRadius: 2.5).fill()
    }
}
