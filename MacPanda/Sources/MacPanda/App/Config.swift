import AppKit

/// Visual defaults a developer is likely to tweak. Shortcuts live in Shortcuts.swift
/// and are user-editable in the Dashboard.
enum Config {
    static let appName = "MacPanda"
    static let bundleID = "com.macpanda.app"
    static let repoURL = URL(string: "https://github.com/darshparsanawork/macpanda")!
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    /// Annotation palette (first one is the default). Keys 1–8 select them in the editor.
    static let palette: [NSColor] = [
        NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1), // red
        NSColor(srgbRed: 1.00, green: 0.58, blue: 0.00, alpha: 1), // orange
        NSColor(srgbRed: 1.00, green: 0.80, blue: 0.00, alpha: 1), // yellow
        NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1), // green
        NSColor(srgbRed: 0.00, green: 0.48, blue: 1.00, alpha: 1), // blue
        NSColor(srgbRed: 0.69, green: 0.32, blue: 0.87, alpha: 1), // purple
        NSColor(srgbRed: 0.10, green: 0.10, blue: 0.10, alpha: 1), // black
        NSColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 1), // white
    ]

    /// Stroke widths in *points* (converted to image pixels with the capture's scale).
    static let strokeWidths: [CGFloat] = [2, 4, 7]
    /// Text sizes in points, paired with the stroke width levels above.
    static let fontSizes: [CGFloat] = [14, 20, 30]
}

/// Gradient backgrounds ("backdrop") that frame a screenshot for sharing.
enum Backdrop: Int, CaseIterable {
    case none, sunset, ocean, mint, grape, graphite, paper

    var title: String {
        switch self {
        case .none: "No Background"
        case .sunset: "Sunset"
        case .ocean: "Ocean"
        case .mint: "Mint"
        case .grape: "Grape"
        case .graphite: "Graphite"
        case .paper: "Paper"
        }
    }

    var colors: (NSColor, NSColor) {
        func c(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        switch self {
        case .none: return (.clear, .clear)
        case .sunset: return (c(0xFF8A5B), c(0xEA4C89))
        case .ocean: return (c(0x4FACFE), c(0x6A5AE0))
        case .mint: return (c(0x43E97B), c(0x38B2AC))
        case .grape: return (c(0xA18CD1), c(0xFBC2EB))
        case .graphite: return (c(0x434343), c(0x111111))
        case .paper: return (c(0xF5F5F7), c(0xE3E3E8))
        }
    }

    /// Padding around the screenshot, in image pixels.
    func padding(for size: CGSize, pixelScale: CGFloat) -> CGFloat {
        guard self != .none else { return 0 }
        return min(max(max(size.width, size.height) * 0.07, 32 * pixelScale), 120 * pixelScale).rounded()
    }
}
