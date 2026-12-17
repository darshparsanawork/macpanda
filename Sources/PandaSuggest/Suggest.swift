import Foundation
import UniformTypeIdentifiers

/// What MacPanda suggests for a set of files, shared by the Finder menu (extension) and the app.
/// Pure and fast: it looks only at file extensions (and whether an item is a folder), so the Finder
/// menu appears instantly even for hundreds of selected files.
public enum Suggest {
    public enum Kind: String, Sendable { case csv, text, video, audio, image, pdf, zip, archive, part, folder, other }

    public struct Item: Equatable, Sendable {
        /// File Tools action id (mp3, png, compress, …).
        public let id: String
        /// Menu / button title, with counts for several files ("Convert 3 videos to MP3").
        public let title: String
        public let symbol: String
        /// Opens the File Tools panel with this action selected (it has choices worth making)
        /// instead of running right away.
        public let asksFirst: Bool
        public init(id: String, title: String, symbol: String, asksFirst: Bool) {
            self.id = id; self.title = title; self.symbol = symbol; self.asksFirst = asksFirst
        }
    }

    public static func kind(of url: URL) -> Kind {
        var isDir: ObjCBool = false
        if url.hasDirectoryPath || (FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue) {
            return url.pathExtension.lowercased() == "app" ? .other : .folder
        }
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "csv", "tsv": return .csv
        case "txt", "log", "jsonl", "ndjson", "md", "sql", "xml": return .text
        case "zip": return .zip
        case "tar", "tgz", "gz", "bz2", "tbz", "tbz2", "xz", "txz": return .archive
        case "pdf": return .pdf
        default: break
        }
        if ext.count == 3, Int(ext) != nil { return .part }
        if let t = UTType(filenameExtension: ext) {
            if t.conforms(to: .movie) || t.conforms(to: .video) { return .video }
            if t.conforms(to: .audio) { return .audio }
            if t.conforms(to: .image) { return .image }
            if t.conforms(to: .plainText) || t.conforms(to: .commaSeparatedText) { return .text }
        }
        return .other
    }

    private static func noun(_ k: Kind, _ n: Int) -> String {
        let one: String = switch k {
        case .video: "video"; case .audio: "audio file"; case .image: "image"; case .pdf: "PDF"; case .csv: "CSV"
        case .text: "text file"; case .zip: "ZIP"; case .archive: "archive"; case .part: "part"; case .folder: "folder"; case .other: "file"
        }
        return n == 1 ? one : "\(n) \(one)s"
    }

    /// Ordered suggestions for the selection: the most likely action first.
    public static func items(for urls: [URL]) -> [Item] {
        guard !urls.isEmpty else { return [] }
        let kinds = urls.map(kind(of:))
        let set = Set(kinds)
        let n = urls.count
        let k = set.count == 1 ? kinds[0] : nil
        let many = n > 1
        func conv(_ id: String, _ format: String, _ symbol: String) -> Item {
            Item(id: id, title: many && k != nil ? "Convert \(noun(k!, n)) to \(format)" : "Convert to \(format)", symbol: symbol, asksFirst: false)
        }
        func item(_ id: String, _ title: String, _ symbol: String, asks: Bool = false) -> Item { Item(id: id, title: title, symbol: symbol, asksFirst: asks) }

        var out: [Item] = []
        let exts = Set(urls.map { $0.pathExtension.lowercased() })
        func all(_ e: Set<String>) -> Bool { exts.isSubset(of: e) }   // skip "convert to what it already is"
        switch k {
        case .video?:
            out = [conv("mp3", "MP3", "music.note"), conv("m4a", "M4A", "waveform"),
                   item("hevc", many ? "Compress \(noun(.video, n))" : "Compress video", "arrow.down.right.and.arrow.up.left")]
            if !all(["mp4"]) { out.append(conv("mp4", "MP4", "film")) }
            out += [item("gif", many ? "Make \(n) GIFs" : "Make a GIF", "photo.stack"), conv("wav", "WAV", "waveform.path")]
        case .audio?:
            if !all(["mp3"]) { out.append(conv("mp3", "MP3", "music.note")) }
            if !all(["m4a", "aac"]) { out.append(conv("m4a", "M4A", "waveform")) }
            if !all(["wav"]) { out.append(conv("wav", "WAV", "waveform.path")) }
        case .image?:
            // iPhone photos (HEIC/HEIF, ProRAW DNG), WebP, AVIF, TIFF, BMP, GIF, PNG, JPEG…
            if !all(["png"]) { out.append(conv("png", "PNG", "photo")) }
            if !all(["jpg", "jpeg"]) { out.append(conv("jpg", "JPEG", "photo")) }
            out.append(item("removebg", many ? "Remove background from \(noun(.image, n))" : "Remove background", "wand.and.stars"))
            out.append(item("compress", many ? "Compress \(noun(.image, n)) to a size…" : "Compress to a size…", "arrow.down.right.and.arrow.up.left.circle", asks: true))
            if many { out.append(item("img2pdf", "Combine \(n) images into one PDF", "doc.richtext")) }
            out.append(item("resize", many ? "Resize \(noun(.image, n))…" : "Resize…", "arrow.up.left.and.arrow.down.right", asks: true))
            if !all(["heic", "heif"]) { out.append(conv("heic", "HEIC", "photo")) }
        case .pdf?:
            out = [item("compress", many ? "Compress \(noun(.pdf, n)) to a size…" : "Compress to a size…", "arrow.down.right.and.arrow.up.left.circle", asks: true)]
            if many { out.append(item("pdfmerge", "Merge \(n) PDFs into one", "doc.on.doc.fill")) }
            out += [item("pdf2png", "Pages to PNG", "doc.viewfinder"), item("pdfsplit", "Split PDF…", "doc.on.doc", asks: true)]
        case .csv?:
            out = [item("csvsplit", many ? "Split \(noun(.csv, n))…" : "Split CSV…", "tablecells", asks: true)]
            if many { out.append(item("csvmerge", "Merge \(n) CSVs into one", "tablecells.badge.ellipsis")) }
        case .text?:
            out = [item("textsplit", "Split…", "text.alignleft", asks: true)]
        case .zip?, .archive?:
            out = [item("extract", many ? "Extract \(n) archives" : "Extract", "archivebox.fill")]
        case .part?:
            out = [item("join", "Join parts", "link")]
        default:
            break
        }
        // Anything (folders, mixed selections, and as a last option for files) can be zipped.
        if k == nil || k == .folder || k == .other {
            out.append(item("zip", n == 1 ? "Compress to ZIP" : "Compress \(n) items to one ZIP", "archivebox"))
            out.append(item("zipparts", "Split into ZIPs for email…", "square.stack.3d.down.right", asks: true))
        }
        return out
    }
}
