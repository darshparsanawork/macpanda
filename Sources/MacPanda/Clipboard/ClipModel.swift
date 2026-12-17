import AppKit

/// What a clipboard item is. Detected once when it's copied (see `ClipClassifier`).
enum ClipKind: String, CaseIterable {
    case text, code, link, email, phone, color, number, json, path, image, file, markdown

    var label: String {
        switch self {
        case .text: "Text"
        case .code: "Code"
        case .link: "Link"
        case .email: "Email"
        case .phone: "Phone"
        case .color: "Color"
        case .number: "Number"
        case .json: "JSON"
        case .path: "Path"
        case .image: "Image"
        case .file: "File"
        case .markdown: "Markdown"
        }
    }

    var symbol: String {
        switch self {
        case .text: "text.alignleft"
        case .markdown: "text.badge.checkmark"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .link: "link"
        case .email: "envelope"
        case .phone: "phone"
        case .color: "paintpalette"
        case .number: "number"
        case .json: "curlybraces"
        case .path: "folder"
        case .image: "photo"
        case .file: "doc"
        }
    }

    var tint: NSColor {
        switch self {
        case .code, .json: .systemPurple
        case .link: .systemBlue
        case .email, .phone: .systemTeal
        case .color: .systemPink
        case .number: .systemOrange
        case .path, .file: .systemBrown
        case .image: .systemGreen
        case .text: .secondaryLabelColor
        case .markdown: .systemIndigo
        }
    }
}

/// One clipboard history item.
struct Clip: Equatable, Identifiable {
    var id: Int64
    var kind: ClipKind
    /// Full text (for text-like kinds), file paths joined by newlines (files), or OCR text (images, if done).
    var text: String
    /// Short single-line title shown in lists (custom title for pins, else derived).
    var title: String
    var customTitle: String?
    var appName: String?
    var appBundleID: String?
    /// Web page the copy came from (browsers that publish it, e.g. Chrome, Arc, Edge, Brave).
    var sourceURL: String?
    var created: Date          // last time this exact content was copied
    var firstCopied: Date
    var useCount: Int
    var pinned: Bool
    var pinOrder: Double
    var sensitive: Bool
    /// Programming language for code ("Swift", "Python"…).
    var language: String?
    /// On-device AI keywords (optional), space separated.
    var tags: String?
    var imageFile: String?     // file name inside the images folder (images only)
    var imageWidth: Int
    var imageHeight: Int
    var bytes: Int
    var hash: String
    /// Words noticed at copy time ("otp address amount…"), searchable.
    var facts: String? = nil
    /// A one-time code found in the item (the Best match row pastes just this).
    var code: String? = nil
    /// "rtf" or "html" when the copy carried formatting (kept and pasted back; ⇧⏎ pastes plain).
    var richType: String? = nil
    /// The same content as Markdown (lists, headings, bold, links kept), for text copied with
    /// formatting or Markdown you copied; for a text/Markdown file copied in Finder, its contents.
    var markdown: String? = nil

    var displayTitle: String { customTitle?.isEmpty == false ? customTitle! : title }

    var fileURLs: [URL] {
        kind == .file ? text.split(separator: "\n").map { URL(fileURLWithPath: String($0)) } : []
    }

    /// The title as shown: passwords and keys are masked only when "Hide passwords on screen" is on.
    @MainActor var safeTitle: String {
        guard sensitive, Prefs.clipboardHidePasswords else { return displayTitle }
        let t = displayTitle
        return t.count <= 8 ? "••••••••" : String(t.prefix(4)) + "••••••••" + String(t.suffix(2))
    }
}
