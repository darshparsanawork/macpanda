import Foundation

/// What happens right after you select an area.
enum AfterCapture: String, CaseIterable, Identifiable {
    case editor, copy, save, copyAndSave
    var id: String { rawValue }
    var title: String {
        switch self {
        case .editor: "Open the editor"
        case .copy: "Copy to clipboard"
        case .save: "Save to folder"
        case .copyAndSave: "Copy and save"
        }
    }
}

enum ImageFormat: String, CaseIterable, Identifiable {
    case png, jpeg
    var id: String { rawValue }
    var ext: String { self == .png ? "png" : "jpg" }
}

/// Thin, typed wrapper over UserDefaults. Keys are shared with the SwiftUI settings (@AppStorage).
enum Prefs {
    private static let d = UserDefaults.standard

    enum Key {
        static let saveFolder = "saveFolder"
        static let closeAfterExport = "closeAfterExport"
        static let afterCapture = "afterCapture"
        static let format = "imageFormat"
        static let jpegQuality = "jpegQuality"
        static let showLoupe = "showLoupe"
        static let showHint = "showHint"
        static let playSound = "playSound"
    }

    static var saveFolder: URL {
        get {
            if let p = d.string(forKey: Key.saveFolder), FileManager.default.fileExists(atPath: p) {
                return URL(fileURLWithPath: p, isDirectory: true)
            }
            return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
        }
        set { d.set(newValue.path, forKey: Key.saveFolder) }
    }

    /// Close the editor right after Copy / Save (fast "capture → paste" workflow).
    static var closeAfterExport: Bool {
        get { d.object(forKey: Key.closeAfterExport) as? Bool ?? true }
        set { d.set(newValue, forKey: Key.closeAfterExport) }
    }

    static var afterCapture: AfterCapture {
        get { AfterCapture(rawValue: d.string(forKey: Key.afterCapture) ?? "") ?? .editor }
        set { d.set(newValue.rawValue, forKey: Key.afterCapture) }
    }

    static var format: ImageFormat {
        get { ImageFormat(rawValue: d.string(forKey: Key.format) ?? "") ?? .png }
        set { d.set(newValue.rawValue, forKey: Key.format) }
    }

    static var jpegQuality: Double {
        get { d.object(forKey: Key.jpegQuality) as? Double ?? 0.85 }
        set { d.set(newValue, forKey: Key.jpegQuality) }
    }

    static var showLoupe: Bool {
        get { d.object(forKey: Key.showLoupe) as? Bool ?? true }
        set { d.set(newValue, forKey: Key.showLoupe) }
    }

    static var showHint: Bool {
        get { d.object(forKey: Key.showHint) as? Bool ?? true }
        set { d.set(newValue, forKey: Key.showHint) }
    }

    static var playSound: Bool {
        get { d.object(forKey: Key.playSound) as? Bool ?? false }
        set { d.set(newValue, forKey: Key.playSound) }
    }

    // OCR
    /// Structured document OCR (paragraphs + tables, macOS 26+) instead of plain lines.
    static var ocrStructured: Bool {
        get { d.object(forKey: "ocrStructured") as? Bool ?? true }
        set { d.set(newValue, forKey: "ocrStructured") }
    }
    /// Also read QR codes / barcodes in OCR captures.
    static var ocrCodes: Bool {
        get { d.object(forKey: "ocrCodes") as? Bool ?? true }
        set { d.set(newValue, forKey: "ocrCodes") }
    }

    // File Tools
    /// nil = write results next to the original file.
    static var fileOutputFolder: URL? {
        get { d.string(forKey: "fileOutputFolder").map { URL(fileURLWithPath: $0, isDirectory: true) } }
        set { d.set(newValue?.path, forKey: "fileOutputFolder") }
    }
    static var splitSizeMB: Double {
        get { d.object(forKey: "splitSizeMB") as? Double ?? 25 }
        set { d.set(newValue, forKey: "splitSizeMB") }
    }
    static var splitRows: Int {
        get { d.object(forKey: "splitRows") as? Int ?? 100_000 }
        set { d.set(newValue, forKey: "splitRows") }
    }
    static var splitPages: Int {
        get { d.object(forKey: "splitPages") as? Int ?? 1 }
        set { d.set(newValue, forKey: "splitPages") }
    }
    /// 0 = highest (V0 ≈ 245 kbps), 1 = standard (V2 ≈ 190 kbps), 2 = small (V5 ≈ 130 kbps)
    /// Remembered "Best / Balanced / Smallest" choice per File Tools action (default Balanced, MP3 Best).
    static func fileQuality(_ actionID: String) -> Int {
        (d.dictionary(forKey: "fileQuality")?[actionID] as? Int) ?? (actionID == "mp3" ? mp3Quality : 1)
    }
    static func setFileQuality(_ actionID: String, _ q: Int) {
        var all = d.dictionary(forKey: "fileQuality") ?? [:]
        all[actionID] = q
        d.set(all, forKey: "fileQuality")
    }
    /// Type instead of paste where a field refuses pasting (password fields, bank forms).
    static var clipboardSmartTyping: Bool {
        get { d.object(forKey: "clipboardSmartTyping") as? Bool ?? true }
        set { d.set(newValue, forKey: "clipboardSmartTyping") }
    }
    static var bgCrop: Bool {
        get { d.bool(forKey: "bgCrop") }
        set { d.set(newValue, forKey: "bgCrop") }
    }
    static var bgWhite: Bool {
        get { d.bool(forKey: "bgWhite") }
        set { d.set(newValue, forKey: "bgWhite") }
    }
    static var mp3Quality: Int {
        get { d.object(forKey: "mp3Quality") as? Int ?? 1 }
        set { d.set(newValue, forKey: "mp3Quality") }
    }
    /// "Compress to size" target, in KB (default 500 KB = GST registration upload limit).
    static var compressTargetKB: Int {
        get { d.object(forKey: "compressTargetKB") as? Int ?? 500 }
        set { d.set(max(20, newValue), forKey: "compressTargetKB") }
    }
    /// Keep PNG/HEIC instead of converting to JPEG when compressing images.
    static var compressKeepFormat: Bool {
        get { d.bool(forKey: "compressKeepFormat") }
        set { d.set(newValue, forKey: "compressKeepFormat") }
    }
    /// Close the File Tools window after a successful run so Finder shows the selected results.
    static var fileCloseAfterRun: Bool {
        get { d.object(forKey: "fileCloseAfterRun") as? Bool ?? true }
        set { d.set(newValue, forKey: "fileCloseAfterRun") }
    }
    // Clipboard
    static var clipboardMaxItems: Int {
        get { d.object(forKey: "clipboardMaxItems") as? Int ?? 1000 }
        set { d.set(newValue, forKey: "clipboardMaxItems") }
    }
    static var clipboardMaxDays: Int {
        get { d.object(forKey: "clipboardMaxDays") as? Int ?? 30 }
        set { d.set(newValue, forKey: "clipboardMaxDays") }
    }
    /// On-device AI for search understanding and labels (Apple Intelligence, when available).
    static var clipboardAI: Bool {
        get { d.object(forKey: "clipboardAI") as? Bool ?? true }
        set { d.set(newValue, forKey: "clipboardAI") }
    }
    /// ⏎ pastes into the app you came from (needs Accessibility to send ⌘V); otherwise it copies.
    static var clipboardPasteDirectly: Bool {
        get { d.object(forKey: "clipboardPasteDirectly") as? Bool ?? true }
        set { d.set(newValue, forKey: "clipboardPasteDirectly") }
    }
    /// Record passwords copied from password managers (they're kept like any other copy).
    static var clipboardSavePasswords: Bool {
        get { d.object(forKey: "clipboardSavePasswords") as? Bool ?? true }
        set { d.set(newValue, forKey: "clipboardSavePasswords") }
    }
    /// Show passwords and keys as •••• until revealed (e.g. while screen sharing).
    static var clipboardHidePasswords: Bool {
        get { d.bool(forKey: "clipboardHidePasswords") }
        set { d.set(newValue, forKey: "clipboardHidePasswords") }
    }
    static var clipboardExcludedApps: [String] {
        get {
            let stored = d.stringArray(forKey: "clipboardExcludedApps")
            if let stored, Set(stored) == Set(ClipHistory.oldDefaultExcluded) { d.removeObject(forKey: "clipboardExcludedApps"); return ClipHistory.defaultExcluded }
            return stored ?? ClipHistory.defaultExcluded
        }
        set { d.set(newValue, forKey: "clipboardExcludedApps") }
    }

    // Link Cleaner
    static var linkCleanerToast: Bool {
        get { d.object(forKey: "linkCleanerToast") as? Bool ?? true }
        set { d.set(newValue, forKey: "linkCleanerToast") }
    }
    // MARK: Menu Bar Icons

    static var menuBarHideOnStart: Bool {
        get { d.object(forKey: "menuBarHideOnStart") as? Bool ?? true }
        set { d.set(newValue, forKey: "menuBarHideOnStart") }
    }
    static var menuBarAlwaysHiddenSection: Bool {
        get { d.bool(forKey: "menuBarAlwaysHidden") }
        set { d.set(newValue, forKey: "menuBarAlwaysHidden") }
    }
    /// 0 automatic, 1 in the menu bar, 2 in the Panda Bar.
    static var menuBarRevealStyle: Int {
        get { d.integer(forKey: "menuBarRevealStyle") }
        set { d.set(newValue, forKey: "menuBarRevealStyle") }
    }
    static var menuBarRehideSeconds: Int {
        get { d.object(forKey: "menuBarRehide") as? Int ?? 0 }   // 0 = stay until you click ‹ again
        set { d.set(newValue, forKey: "menuBarRehide") }
    }
    static var menuBarShowOnHover: Bool {
        get { d.bool(forKey: "menuBarShowOnHover") }
        set { d.set(newValue, forKey: "menuBarShowOnHover") }
    }
    /// macOS 27: apps (bundle ids) in the hidden / always-hidden sections, read before hiding.
    static var menuBarHiddenApps: Set<String> {
        get { Set(d.stringArray(forKey: "menuBarHiddenApps") ?? []) }
        set { d.set(Array(newValue).sorted(), forKey: "menuBarHiddenApps") }
    }
    static var menuBarAlwaysApps: Set<String> {
        get { Set(d.stringArray(forKey: "menuBarAlwaysApps") ?? []) }
        set { d.set(Array(newValue).sorted(), forKey: "menuBarAlwaysApps") }
    }
    static var menuBarDividerVisible: Bool {
        get { d.object(forKey: "menuBarDividerVisible") as? Bool ?? true }
        set { d.set(newValue, forKey: "menuBarDividerVisible") }
    }

    // MARK: Video Downloader

    /// Platforms whose copied links do NOT bring up the download popup.
    static var videoQuietPlatforms: Set<String> {
        get { Set(d.stringArray(forKey: "videoQuietPlatforms") ?? []) }
        set { d.set(Array(newValue).sorted(), forKey: "videoQuietPlatforms") }
    }
    /// "best", "2160", "1080", "720", "480", "mp3", "m4a".
    static var videoQuality: String {
        get { d.string(forKey: "videoQuality") ?? "1080" }
        set { d.set(newValue, forKey: "videoQuality") }
    }
    /// Empty = the Downloads folder.
    static var videoFolder: String {
        get { d.string(forKey: "videoFolder") ?? "" }
        set { d.set(newValue, forKey: "videoFolder") }
    }
    static var videoConvertHEVC: Bool {
        get { d.object(forKey: "videoConvertHEVC") as? Bool ?? true }
        set { d.set(newValue, forKey: "videoConvertHEVC") }
    }
    /// "ask", "never", or a browser id ("chrome", "safari"…) to use without asking.
    static var videoSignIn: String {
        get { d.string(forKey: "videoSignIn") ?? "ask" }
        set { d.set(newValue, forKey: "videoSignIn") }
    }
    static var videoParallel: Int {
        get { d.object(forKey: "videoParallel") as? Int ?? 2 }
        set { d.set(newValue, forKey: "videoParallel") }
    }
    static var videoPopupSeconds: Int {
        get { d.object(forKey: "videoPopupSeconds") as? Int ?? 12 }
        set { d.set(newValue, forKey: "videoPopupSeconds") }
    }
    static var videoNotify: Bool {
        get { d.object(forKey: "videoNotify") as? Bool ?? true }
        set { d.set(newValue, forKey: "videoNotify") }
    }
    static var videoShowHint: Bool {
        get { d.object(forKey: "videoShowHint") as? Bool ?? true }
        set { d.set(newValue, forKey: "videoShowHint") }
    }
    static var videoCount: Int {
        get { d.integer(forKey: "videoCount") }
        set { d.set(newValue, forKey: "videoCount") }
    }
    static var videoEngineChecked: Date? {
        get { d.object(forKey: "videoEngineChecked") as? Date }
        set { d.set(newValue, forKey: "videoEngineChecked") }
    }

    /// Domains (and their subdomains) whose links are never changed.
    static var linkCleanerSkipDomains: [String] {
        get { d.stringArray(forKey: "linkCleanerSkip") ?? [] }
        set { d.set(newValue.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }, forKey: "linkCleanerSkip") }
    }
    static var linkCleanerCount: Int {
        get { d.integer(forKey: "linkCleanerCount") }
        set { d.set(newValue, forKey: "linkCleanerCount") }
    }
    static var linkCleanerRemoved: Int {
        get { d.integer(forKey: "linkCleanerRemoved") }
        set { d.set(newValue, forKey: "linkCleanerRemoved") }
    }

    /// Tools pinned to the menu-bar panel (Action raw values + "battery").
    static var menuBarPins: [String] {
        get { d.stringArray(forKey: "menuBarPins") ?? ["area", "text", "colorPicker", "fullscreen", "fileToolsForSelection", "fileToolsWindow", "linkCleaner", "battery"] }
        set { d.set(newValue, forKey: "menuBarPins") }
    }

    static var imageMaxSize: Int {
        get { d.object(forKey: "imageMaxSize") as? Int ?? 2048 }
        set { d.set(newValue, forKey: "imageMaxSize") }
    }

    static var hasOnboarded: Bool {
        get { d.bool(forKey: "hasOnboarded") }
        set { d.set(newValue, forKey: "hasOnboarded") }
    }

    // Editor state that persists between screenshots
    static var colorIndex: Int {
        get { min(max(d.integer(forKey: "colorIndex"), 0), Config.palette.count - 1) }
        set { d.set(newValue, forKey: "colorIndex") }
    }

    static var widthIndex: Int {
        get { min(max(d.object(forKey: "widthIndex") as? Int ?? 1, 0), Config.strokeWidths.count - 1) }
        set { d.set(newValue, forKey: "widthIndex") }
    }

    static var tool: Tool {
        get {
            let t = Tool(rawValue: d.string(forKey: "tool") ?? "") ?? .arrow
            return t.isOneShot ? .arrow : t
        }
        set { d.set(newValue.rawValue, forKey: "tool") }
    }

    static var fill: Bool {
        get { d.bool(forKey: "fill") }
        set { d.set(newValue, forKey: "fill") }
    }

    static var backdrop: Backdrop {
        get { Backdrop(rawValue: d.integer(forKey: "backdrop")) ?? .none }
        set { d.set(newValue.rawValue, forKey: "backdrop") }
    }

    /// Last selected area (screen-local points) for "Repeat Last Area".
    static var lastArea: (displayID: UInt32, rect: CGRect)? {
        get {
            guard let a = d.array(forKey: "lastArea") as? [Double], a.count == 5 else { return nil }
            return (UInt32(a[0]), CGRect(x: a[1], y: a[2], width: a[3], height: a[4]))
        }
        set {
            guard let v = newValue else { d.removeObject(forKey: "lastArea"); return }
            d.set([Double(v.displayID), v.rect.minX, v.rect.minY, v.rect.width, v.rect.height], forKey: "lastArea")
        }
    }
}
