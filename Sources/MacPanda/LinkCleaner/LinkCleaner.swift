import AppKit

/// Link Cleaner: when you copy a single web link, replaces it with the clean version (see `LinkRules`).
/// Driven by `PasteboardMonitor`, which calls `process(_:)` on every clipboard change *before* the
/// clipboard history records it, so history always stores the clean link.
///
/// Never touches:
/// - anything that isn't exactly one http(s) link (text, code, multiple links…),
/// - copies marked concealed/transient by password managers (nspasteboard.org conventions),
/// - links on domains you've excluded in the Dashboard,
/// - signed links (see `LinkRules`).
@MainActor
final class LinkCleaner {
    static let shared = LinkCleaner()
    static let didClean = Notification.Name("MacPandaLinkCleaned")

    var isEnabled: Bool { Modules.isEnabled(.linkCleaner) }

    /// Called by `PasteboardMonitor` for each new clipboard content. Returns true if it rewrote the clipboard.
    func process(_ pb: NSPasteboard) -> Bool {
        guard isEnabled, !PasteboardMonitor.isPassword(pb), !PasteboardMonitor.isTransient(pb) else { return false }
        guard let text = pb.string(forType: .string), text.count < 8192,
              let r = LinkRules.clean(text), r.changed else { return false }
        if let host = URL(string: r.cleaned)?.host?.lowercased(),
           Prefs.linkCleanerSkipDomains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return false }

        PasteboardMonitor.shared.write(string: r.cleaned, asURL: true)
        Prefs.linkCleanerCount += 1
        Prefs.linkCleanerRemoved += r.removed.count
        Log.event("link cleaned: removed \(r.removed.count) [\(r.removed.prefix(6).joined(separator: ","))]")
        NotificationCenter.default.post(name: Self.didClean, object: nil)
        if Prefs.linkCleanerToast {
            let what = r.removed.prefix(3).joined(separator: ", ") + (r.removed.count > 3 ? " +\(r.removed.count - 3)" : "")
            Toast.show("Link cleaned", symbol: "link.badge.plus", detail: "Removed \(what) · click to undo", duration: 2.6) {
                PasteboardMonitor.shared.write(string: r.original, asURL: true)   // undo
                Toast.show("Original link restored", symbol: "arrow.uturn.backward", duration: 1.4)
            }
        }
        return true
    }
}
