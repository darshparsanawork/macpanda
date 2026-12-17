import AppKit

/// Small, consistent animations. Every one is skipped when "Reduce motion" is on
/// (System Settings → Accessibility → Display) and during the self-test.
@MainActor
enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || SelfTest.isRunning || Demo.isRunning }

    static let ease = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)   // quick start, soft landing

    /// A window appears: fades in while rising a few points.
    static func popIn(_ w: NSWindow?, rise: CGFloat = 10, duration: Double = 0.18) {
        guard let w, !reduced else { w?.alphaValue = 1; return }
        let final = w.frame
        w.alphaValue = 0
        w.setFrame(final.offsetBy(dx: 0, dy: -rise), display: false)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = ease
            w.animator().alphaValue = 1
            w.animator().setFrame(final, display: true)
        }
    }

    /// A window disappears: fades out, then `done` (usually orderOut).
    static func fadeOut(_ w: NSWindow?, duration: Double = 0.12, done: @escaping @MainActor () -> Void) {
        guard let w, !reduced, w.isVisible else { done(); w?.alphaValue = 1; return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            w.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated { done(); w.alphaValue = 1 }
        })
    }

    /// New content appears: fades in and slides up slightly (Dashboard pages, window steps).
    static func reveal(_ v: NSView, offset: CGFloat = 8, duration: Double = 0.22) {
        guard !reduced else { return }
        v.wantsLayer = true
        guard let layer = v.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0; fade.toValue = 1
        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.fromValue = v.isFlipped ? -offset : offset   // layer space: "from below"
        slide.toValue = 0
        let g = CAAnimationGroup()
        g.animations = [fade, slide]
        g.duration = duration
        g.timingFunction = ease
        layer.add(g, forKey: "reveal")
    }

    /// A brief highlight pulse (e.g. an item just pinned).
    static func pulse(_ v: NSView, color: NSColor) {
        guard !reduced else { return }
        v.wantsLayer = true
        let a = CABasicAnimation(keyPath: "backgroundColor")
        a.fromValue = color.withAlphaComponent(0.35).cgColor
        a.toValue = NSColor.clear.cgColor
        a.duration = 0.6
        a.timingFunction = ease
        v.layer?.add(a, forKey: "pulse")
    }

    /// Drives a 0→1 progress over `duration` with an ease-out curve (for things drawn in draw(_:)).
    static func progress(duration: Double = 0.7, _ step: @escaping @MainActor (Double) -> Void) {
        guard !reduced else { step(1); return }
        let start = Date()
        step(0)
        Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { t in
            MainActor.assumeIsolated {
                let x = min(1, Date().timeIntervalSince(start) / duration)
                step(1 - pow(1 - x, 3))
                if x >= 1 { t.invalidate() }
            }
        }
    }
}
