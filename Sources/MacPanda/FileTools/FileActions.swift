import AppKit
import UniformTypeIdentifiers

/// What kind of thing a dropped / selected item is. Decides which actions are offered.
enum FileKind: String {
    case csv, text, video, audio, image, pdf, zip, archive, part, folder, other

    static func of(_ url: URL) -> FileKind {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue,
           url.pathExtension.lowercased() != "app" { return .folder }
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "csv", "tsv": return .csv
        case "txt", "log", "jsonl", "ndjson", "md", "sql", "xml": return .text
        case "zip": return .zip
        case "tar", "tgz", "gz", "bz2", "tbz", "tbz2", "xz", "txz": return .archive
        case "pdf": return .pdf
        default: break
        }
        if ext.count == 3, Int(ext) != nil { return .part }   // name.ext.001
        if let t = UTType(filenameExtension: ext) {
            if t.conforms(to: .movie) || t.conforms(to: .video) { return .video }
            if t.conforms(to: .audio) { return .audio }
            if t.conforms(to: .image) { return .image }
            if t.conforms(to: .plainText) || t.conforms(to: .commaSeparatedText) { return .text }
        }
        return .other
    }

    var label: String {
        switch self {
        case .csv: "CSV"
        case .text: "text"
        case .video: "video"
        case .audio: "audio"
        case .image: "image"
        case .pdf: "PDF"
        case .zip: "ZIP"
        case .archive: "archive"
        case .part: "part"
        case .folder: "folder"
        case .other: "file"
        }
    }
}

/// Parameters an action can ask for. Defaults come from Prefs and are remembered.
struct JobOptions {
    var sizeMB = Prefs.splitSizeMB
    var rows = Prefs.splitRows
    var pages = Prefs.splitPages
    var splitByRows = false
    var mp3Quality = Prefs.mp3Quality
    var maxImage = Prefs.imageMaxSize
    var targetKB = Prefs.compressTargetKB
    var keepFormat = Prefs.compressKeepFormat
    /// 0 = best quality, 1 = balanced, 2 = smallest. What it means depends on the action
    /// (see `FileAction.qualityHints`). Remembered per action.
    var quality = 1
    /// Remove background: crop to the subject / put it on white (JPEG) instead of transparent.
    var bgCrop = Prefs.bgCrop
    var bgWhite = Prefs.bgWhite

    init() {}
    /// Options with the remembered quality for this action.
    init(for actionID: String) { quality = Prefs.fileQuality(actionID) }

    func remember(actionID: String? = nil) {
        if let actionID { Prefs.setFileQuality(actionID, quality) }
        Prefs.bgCrop = bgCrop
        Prefs.bgWhite = bgWhite
        Prefs.compressTargetKB = targetKB
        Prefs.compressKeepFormat = keepFormat
        Prefs.splitSizeMB = sizeMB
        Prefs.splitRows = rows
        Prefs.splitPages = pages
        Prefs.mp3Quality = mp3Quality
        Prefs.imageMaxSize = maxImage
    }
}

enum OptionKind { case sizeMB, sizeOrRows, pages, mp3Quality, maxImage, targetSize, compressFormat, bgStyle }

/// Upload-size presets for "Compress to size". Values in KB.
enum CompressPreset {
    static let all: [(kb: Int, label: String)] = [
        (100, "100 KB · photos & signatures"),
        (200, "200 KB"),
        (500, "500 KB · GST registration documents"),
        (1000, "1 MB · most portals"),
        (2000, "2 MB"),
        (5000, "5 MB · GST refund documents"),
        (10000, "10 MB · email-friendly"),
    ]
}

/// One thing File Tools can do. `together` actions consume all inputs at once (merge, zip, …).
struct FileAction: Identifiable {
    enum Group: String, CaseIterable { case image = "Image tools", convert = "Convert", compress = "Compress", split = "Split", merge = "Merge & Join", archive = "Archive" }

    let id: String
    let group: Group
    let title: String
    let subtitle: String
    let symbol: String
    let kinds: Set<FileKind>
    var together = false
    var minItems = 1
    var options: [OptionKind] = []
    var needsFFmpeg = false
    /// File extension of the produced file(s), for naming.
    var outExt: String? = nil

    func applies(to kinds: [FileKind]) -> Bool {
        guard kinds.count >= minItems, !kinds.isEmpty else { return false }
        return kinds.allSatisfy { self.kinds.contains($0) }
    }

    static let all: [FileAction] = [
        // Convert — media
        FileAction(id: "mp3", group: .convert, title: "Convert to MP3", subtitle: "Audio only · great quality VBR",
                   symbol: "music.note", kinds: [.video, .audio], needsFFmpeg: true, outExt: "mp3"),
        FileAction(id: "m4a", group: .convert, title: "Convert to M4A (AAC)", subtitle: "Audio only · Apple-native, smallest",
                   symbol: "waveform", kinds: [.video, .audio], outExt: "m4a"),
        FileAction(id: "wav", group: .convert, title: "Convert to WAV", subtitle: "Uncompressed 16-bit audio",
                   symbol: "waveform.path", kinds: [.video, .audio], outExt: "wav"),
        FileAction(id: "mp4", group: .convert, title: "Convert to MP4 (H.264)", subtitle: "Plays everywhere",
                   symbol: "film", kinds: [.video], outExt: "mp4"),
        FileAction(id: "hevc", group: .convert, title: "Compress video (HEVC)", subtitle: "Up to ~50% smaller, 1080p max",
                   symbol: "arrow.down.right.and.arrow.up.left", kinds: [.video], outExt: "mp4"),
        FileAction(id: "gif", group: .convert, title: "Convert to GIF", subtitle: "12 fps, up to 720 px wide",
                   symbol: "photo.stack", kinds: [.video], needsFFmpeg: true, outExt: "gif"),
        // Convert — images & PDF
        FileAction(id: "png", group: .convert, title: "Convert to PNG", subtitle: "Lossless · works everywhere (HEIC, DNG, WebP, AVIF, TIFF → PNG)",
                   symbol: "photo", kinds: [.image], outExt: "png"),
        FileAction(id: "jpg", group: .convert, title: "Convert to JPEG", subtitle: "Most compatible · iPhone HEIC & ProRAW → JPEG, keeps date & camera info",
                   symbol: "photo", kinds: [.image], outExt: "jpg"),
        FileAction(id: "heic", group: .convert, title: "Convert to HEIC", subtitle: "Apple's small, high-quality format",
                   symbol: "photo", kinds: [.image], outExt: "heic"),
        // Image tools
        FileAction(id: "removebg", group: .image, title: "Remove background",
                   subtitle: "One click · keeps the subject, full resolution, on this Mac",
                   symbol: "wand.and.stars", kinds: [.image], options: [.bgStyle], outExt: "png"),
        FileAction(id: "resize", group: .image, title: "Resize images", subtitle: "Fit within a maximum size",
                   symbol: "arrow.up.left.and.arrow.down.right", kinds: [.image], options: [.maxImage]),
        FileAction(id: "img2pdf", group: .convert, title: "Combine images into one PDF", subtitle: "In the selected order",
                   symbol: "doc.richtext", kinds: [.image], together: true, outExt: "pdf"),
        FileAction(id: "pdf2png", group: .convert, title: "PDF pages to PNG", subtitle: "One image per page, 2× resolution",
                   symbol: "doc.viewfinder", kinds: [.pdf], outExt: "png"),
        // Compress
        FileAction(id: "compress", group: .compress, title: "Compress to size",
                   subtitle: "Shrink images & PDFs under an upload limit (GST, forms, email)",
                   symbol: "arrow.down.right.and.arrow.up.left.circle", kinds: [.image, .pdf],
                   options: [.targetSize, .compressFormat]),
        // Split
        FileAction(id: "csvsplit", group: .split, title: "Split CSV", subtitle: "By size or rows · header kept in every part",
                   symbol: "tablecells", kinds: [.csv], options: [.sizeOrRows], outExt: nil),
        FileAction(id: "textsplit", group: .split, title: "Split text file", subtitle: "By size or lines, never mid-line",
                   symbol: "text.alignleft", kinds: [.text], options: [.sizeOrRows]),
        FileAction(id: "pdfsplit", group: .split, title: "Split PDF", subtitle: "Every N pages",
                   symbol: "doc.on.doc", kinds: [.pdf], options: [.pages], outExt: "pdf"),
        FileAction(id: "zipparts", group: .split, title: "Split into ZIPs (each opens on its own)",
                   subtitle: "Groups files into ZIPs under a size limit — ideal for email",
                   symbol: "square.stack.3d.down.right", kinds: [.folder, .zip, .csv, .text, .video, .audio, .image, .pdf, .archive, .other],
                   together: true, options: [.sizeMB], outExt: "zip"),
        FileAction(id: "zipvolumes", group: .split, title: "Split into ZIP volumes",
                   subtitle: "Standard multi-part archive (.zip + .z01, .z02 …)",
                   symbol: "rectangle.split.3x1", kinds: [.folder, .zip, .csv, .text, .video, .audio, .image, .pdf, .archive, .other],
                   together: true, options: [.sizeMB], outExt: "zip"),
        FileAction(id: "chunks", group: .split, title: "Split into parts (any file)", subtitle: "Exact-size .001, .002 … pieces",
                   symbol: "scissors", kinds: [.csv, .text, .video, .audio, .image, .pdf, .zip, .archive, .other], options: [.sizeMB]),
        // Merge & join
        FileAction(id: "pdfmerge", group: .merge, title: "Merge PDFs", subtitle: "In the selected order",
                   symbol: "doc.on.doc.fill", kinds: [.pdf], together: true, minItems: 2, outExt: "pdf"),
        FileAction(id: "csvmerge", group: .merge, title: "Merge CSVs", subtitle: "Header written once",
                   symbol: "tablecells.badge.ellipsis", kinds: [.csv], together: true, minItems: 2, outExt: "csv"),
        FileAction(id: "join", group: .merge, title: "Join parts", subtitle: "Rebuild the original from .001, .002 …",
                   symbol: "link", kinds: [.part]),
        // Archive
        FileAction(id: "zip", group: .archive, title: "Compress to ZIP", subtitle: "One ZIP for everything selected",
                   symbol: "archivebox", kinds: [.folder, .csv, .text, .video, .audio, .image, .pdf, .archive, .other, .zip],
                   together: true, outExt: "zip"),
        FileAction(id: "extract", group: .archive, title: "Extract", subtitle: "ZIP, TAR, TGZ, GZ, BZ2, XZ",
                   symbol: "archivebox.fill", kinds: [.zip, .archive]),
    ]

    /// What "Best / Balanced / Smallest" mean for this action, or nil if it has no quality choice.
    var qualityHints: [String]? {
        switch id {
        case "mp3": ["~245 kbps", "~190 kbps", "~130 kbps"]
        case "m4a": FFmpeg.isAvailable ? ["AAC 256 kbps", "AAC 192 kbps", "AAC 128 kbps"] : nil
        case "mp4": ["H.264 · original size", "H.264 · up to 1080p", "H.264 · up to 720p"]
        case "hevc": ["Same size · sharpest", "Up to 1080p · much smaller", "Up to 720p · smallest"]
        case "gif": ["720 px · 15 fps", "540 px · 12 fps", "400 px · 10 fps"]
        case "jpg": ["92% · near-lossless", "82% · balanced", "65% · smallest"]
        case "heic": ["85%", "75%", "60% · smallest"]
        case "pdf2png": ["3× · print", "2× · sharp", "1× · small"]
        default: nil
        }
    }

    static func available(for urls: [URL]) -> [FileAction] {
        let kinds = urls.map(FileKind.of)
        return all.filter { $0.applies(to: kinds) }
    }

    /// What's preselected when files arrive: PNG for photos (HEIC etc.), Compress for files
    /// that are already PNG/JPEG-ish or PDFs, otherwise the first offered action.
    static func defaultAction(for urls: [URL], among offered: [FileAction]) -> FileAction? {
        func pick(_ id: String) -> FileAction? { offered.first { $0.id == id } }
        let kinds = Set(urls.map(FileKind.of))
        if kinds == [.image] {
            let allPNG = urls.allSatisfy { $0.pathExtension.lowercased() == "png" }
            return (allPNG ? pick("compress") : pick("png")) ?? offered.first
        }
        if kinds == [.pdf], urls.count == 1 { return pick("compress") ?? offered.first }
        return offered.first
    }
}

enum FileToolsError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case let .message(m) = self { return m }; return nil }
}

/// Runs command-line tools (zip, ditto, tar, ffmpeg) without blocking, cancellable via Task cancellation.
enum Proc {
    struct Result { let status: Int32; let stderr: String }

    @discardableResult
    static func run(_ exe: String, _ args: [String], cwd: URL? = nil, stdin: Data? = nil, stdoutTo: URL? = nil,
                    onStdoutLine: (@Sendable (String) -> Void)? = nil) async throws -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        p.environment = env
        p.qualityOfService = WorkBudget.processQoS     // background-friendly unless the user is watching
        let errPipe = Pipe()
        p.standardError = errPipe
        if let stdoutTo {
            FileManager.default.createFile(atPath: stdoutTo.path, contents: nil)
            p.standardOutput = try FileHandle(forWritingTo: stdoutTo)
        } else if let onStdoutLine {
            let outPipe = Pipe()
            p.standardOutput = outPipe
            let buffer = LineBuffer(onStdoutLine)
            outPipe.fileHandleForReading.readabilityHandler = { h in buffer.feed(h.availableData) }
        } else {
            p.standardOutput = FileHandle.nullDevice
        }
        let inPipe = Pipe()
        if stdin != nil { p.standardInput = inPipe }

        let errData = ErrorCollector()
        errPipe.fileHandleForReading.readabilityHandler = { h in errData.append(h.availableData) }
        let done = DoneSignal()
        p.terminationHandler = { _ in done.fire() }

        try p.run()
        if let stdin {
            inPipe.fileHandleForWriting.write(stdin)
            try? inPipe.fileHandleForWriting.close()
        }
        await withTaskCancellationHandler {
            await done.wait()
        } onCancel: {
            p.terminate()
        }
        errPipe.fileHandleForReading.readabilityHandler = nil
        (p.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        (p.standardOutput as? FileHandle)?.closeFile()
        try Task.checkCancellation()
        return Result(status: p.terminationStatus, stderr: errData.string)
    }

    /// One-shot signal that may fire before or after someone waits on it.
    private final class DoneSignal: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        private var waiter: CheckedContinuation<Void, Never>?
        func fire() {
            lock.lock()
            fired = true
            let w = waiter
            waiter = nil
            lock.unlock()
            w?.resume()
        }
        func wait() async {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                lock.lock()
                if fired { lock.unlock(); c.resume() } else { waiter = c; lock.unlock() }
            }
        }
    }

    private final class ErrorCollector: @unchecked Sendable {
        private var data = Data()
        private let lock = NSLock()
        func append(_ d: Data) { lock.lock(); if data.count < 64_000 { data.append(d) }; lock.unlock() }
        var string: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
    }

    private final class LineBuffer: @unchecked Sendable {
        private var pending = Data()
        private let lock = NSLock()
        private let handler: @Sendable (String) -> Void
        init(_ handler: @escaping @Sendable (String) -> Void) { self.handler = handler }
        func feed(_ d: Data) {
            lock.lock()
            pending.append(d)
            var lines: [String] = []
            while let nl = pending.firstIndex(of: 0x0A) {
                lines.append(String(decoding: pending[pending.startIndex..<nl], as: UTF8.self))
                pending.removeSubrange(pending.startIndex...nl)
            }
            lock.unlock()
            lines.forEach(handler)
        }
    }
}

/// Locates ffmpeg (Homebrew or anywhere common). MP3/GIF/WAV-from-video need it; everything else is native.
enum FFmpeg {
    static var path: String? {
        ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/opt/local/bin/ffmpeg", NSHomeDirectory() + "/bin/ffmpeg"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    static var probePath: String? { path.map { ($0 as NSString).deletingLastPathComponent + "/ffprobe" } }
    static var brewPath: String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    static var isAvailable: Bool { path != nil }
}
