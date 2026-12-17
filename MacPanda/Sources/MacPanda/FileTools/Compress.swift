import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// "Compress to size": makes an image or PDF fit under an upload limit (e.g. 500 KB for GST),
/// keeping as much quality as the limit allows. Everything is encoded in memory and only the
/// final result is written, next to the original.
extension FileJobs {
    struct CompressResult {
        let url: URL
        let note: String
    }

    static func compress(_ src: URL, targetBytes: Int, keepFormat: Bool) throws -> CompressResult {
        switch FileKind.of(src) {
        case .image: return try compressImage(src, targetBytes: targetBytes, keepFormat: keepFormat)
        case .pdf: return try compressPDF(src, targetBytes: targetBytes)
        default: throw FileToolsError.message("\(src.lastPathComponent): only images and PDFs can be compressed to a size.")
        }
    }

    static func fmt(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private static func fileSize(_ url: URL) -> Int {
        // Not URL.resourceValues: those are cached per URL and go stale when the file is rewritten.
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
    }

    // MARK: Images

    /// Strategy: highest JPEG/HEIC quality (binary search, 0.30…0.92) that fits at full resolution;
    /// if even 0.30 is too big, scale the pixels down in proportion and search again.
    /// PNG (lossless) can only shrink by losing pixels, so with "keep format" PNGs are scaled only.
    /// Output never carries EXIF/GPS metadata; orientation is baked into the pixels.
    static func compressImage(_ src: URL, targetBytes: Int, keepFormat: Bool) throws -> CompressResult {
        guard let source = CGImageSourceCreateWithURL(src as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw FileToolsError.message("Can't read \(src.lastPathComponent).")
        }
        let original = fileSize(src)
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        var longest = max(w, h, 1)

        let srcExt = src.pathExtension.lowercased()
        let type: UTType
        if keepFormat, srcExt == "png" { type = .png }
        else if keepFormat, srcExt == "heic" || srcExt == "heif" { type = .heic }
        else { type = .jpeg }
        let ext = type == .jpeg ? "jpg" : type == .heic ? "heic" : "png"

        // Already small enough and already the right kind of file: nothing to do.
        let sameKind = (type == .jpeg && ["jpg", "jpeg"].contains(srcExt)) || (type == .png && srcExt == "png")
            || (type == .heic && ["heic", "heif"].contains(srcExt))
        if original <= targetBytes, sameKind {
            return CompressResult(url: src, note: "\(src.lastPathComponent) is already \(fmt(original)), under \(fmt(targetBytes)). Left as is.")
        }

        func render(_ maxPixel: Int) -> CGImage? {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                kCGImageSourceShouldCacheImmediately: false,
            ]
            guard let img = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else { return nil }
            return type == .png ? img : flattenOnWhite(img)
        }

        func encode(_ img: CGImage, quality: Double) -> Data? {
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
            var p: [CFString: Any] = [:]
            if type != .png { p[kCGImageDestinationLossyCompressionQuality] = quality }
            CGImageDestinationAddImage(dest, img, p as CFDictionary)
            return CGImageDestinationFinalize(dest) ? data as Data : nil
        }

        var best: (data: Data, q: Double, w: Int, h: Int)?
        var smallest: (data: Data, w: Int, h: Int)?
        for _ in 0..<10 {
            try Task.checkCancellation()
            guard let img = autoreleasepool(invoking: { render(longest) }) else {
                throw FileToolsError.message("Can't decode \(src.lastPathComponent).")
            }
            if type == .png {
                guard let d = encode(img, quality: 1) else { break }
                if smallest.map({ d.count < $0.data.count }) ?? true { smallest = (d, img.width, img.height) }
                if d.count <= targetBytes { best = (d, 1, img.width, img.height); break }
                // PNG size scales roughly with pixel count.
                longest = Int(Double(longest) * sqrt(Double(targetBytes) / Double(d.count)) * 0.93)
            } else {
                guard let low = encode(img, quality: 0.30) else { break }
                if smallest.map({ low.count < $0.data.count }) ?? true { smallest = (low, img.width, img.height) }
                if low.count > targetBytes {
                    longest = Int(Double(longest) * sqrt(Double(targetBytes) / Double(low.count)) * 0.95)
                } else {
                    var lo = 0.30, hi = 0.92
                    var fit = (data: low, q: 0.30)
                    if let top = encode(img, quality: hi), top.count <= targetBytes {
                        fit = (top, hi)
                    } else {
                        for _ in 0..<6 {
                            let mid = (lo + hi) / 2
                            guard let d = encode(img, quality: mid) else { break }
                            if d.count <= targetBytes { fit = (d, mid); lo = mid } else { hi = mid }
                        }
                    }
                    best = (fit.data, fit.q, img.width, img.height)
                    break
                }
            }
            if longest < 240 { break }
        }

        let dst = output(for: src, ext: ext, suffix: " (compressed)")
        if let best {
            try best.data.write(to: dst, options: .atomic)
            let q = type == .png ? "" : ", quality \(Int((best.q * 100).rounded()))%"
            let scaled = max(best.w, best.h) < max(w, h) ? ", resized to \(best.w)×\(best.h)" : ", full \(best.w)×\(best.h)"
            return CompressResult(url: dst, note: "\(src.lastPathComponent): \(fmt(original)) → \(fmt(best.data.count)) \(ext.uppercased())\(q)\(scaled)")
        }
        guard let smallest else { throw FileToolsError.message("Couldn't compress \(src.lastPathComponent).") }
        try smallest.data.write(to: dst, options: .atomic)
        return CompressResult(url: dst, note: "⚠︎ \(src.lastPathComponent): smallest possible is \(fmt(smallest.data.count)) (\(smallest.w)×\(smallest.h)), still above \(fmt(targetBytes))."
                              + (type == .png ? " Turn off \"Keep format\" to use JPEG." : ""))
    }

    /// JPEG has no transparency; flatten onto white so transparent areas don't turn black.
    private static func flattenOnWhite(_ img: CGImage) -> CGImage {
        let alpha = img.alphaInfo
        guard alpha != .none, alpha != .noneSkipFirst, alpha != .noneSkipLast else { return img }
        guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return img }
        let r = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(r)
        ctx.draw(img, in: r)
        return ctx.makeImage() ?? img
    }

    // MARK: PDF

    /// 1. Re-save with PDFKit's image optimisation (keeps text selectable).
    /// 2. If still too big, rebuild each page as a JPEG at falling resolution/quality until it fits
    ///    (text then becomes part of the picture, like a scan).
    static func compressPDF(_ src: URL, targetBytes: Int) throws -> CompressResult {
        guard let doc = PDFDocument(url: src) else { throw FileToolsError.message("Can't open \(src.lastPathComponent).") }
        if doc.isLocked { throw FileToolsError.message("\(src.lastPathComponent) is password-protected.") }
        let original = fileSize(src)
        if original <= targetBytes {
            return CompressResult(url: src, note: "\(src.lastPathComponent) is already \(fmt(original)), under \(fmt(targetBytes)). Left as is.")
        }
        let dst = output(for: src, ext: "pdf", suffix: " (compressed)")
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mp-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Step 1: keep text.
        let opts: [PDFDocumentWriteOption: Any] = [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true]
        if doc.write(to: tmp, withOptions: opts) {
            let s = fileSize(tmp)
            if s > 0, s <= targetBytes, s < original {
                try? FileManager.default.removeItem(at: dst)
                try FileManager.default.moveItem(at: tmp, to: dst)
                return CompressResult(url: dst, note: "\(src.lastPathComponent): \(fmt(original)) → \(fmt(s)), text still selectable")
            }
        }

        // Step 2: rasterise.
        let steps: [(dpi: CGFloat, q: Double)] = [(150, 0.75), (130, 0.65), (110, 0.6), (96, 0.55), (80, 0.5), (72, 0.42), (60, 0.38), (50, 0.33)]
        var smallest: (size: Int, dpi: CGFloat)?
        for step in steps {
            try Task.checkCancellation()
            try rasterPDF(doc, to: tmp, dpi: step.dpi, quality: step.q)
            let s = fileSize(tmp)
            if smallest.map({ s < $0.size }) ?? true {
                smallest = (s, step.dpi)
                try? FileManager.default.removeItem(at: dst)
                try FileManager.default.copyItem(at: tmp, to: dst)
            }
            if s <= targetBytes {
                return CompressResult(url: dst, note: "\(src.lastPathComponent): \(fmt(original)) → \(fmt(s)) (pages as images, \(Int(step.dpi)) dpi)")
            }
        }
        guard let smallest else { throw FileToolsError.message("Couldn't compress \(src.lastPathComponent).") }
        return CompressResult(url: dst, note: "⚠︎ \(src.lastPathComponent): smallest possible is \(fmt(smallest.size)) at \(Int(smallest.dpi)) dpi, still above \(fmt(targetBytes)). Try splitting the PDF.")
    }

    /// Writes a PDF whose pages are JPEG images, embedded byte-for-byte (DCTDecode), so the file
    /// size is exactly the sum of the JPEGs. Quartz would re-encode them losslessly, which is huge.
    private static func rasterPDF(_ doc: PDFDocument, to url: URL, dpi: CGFloat, quality: Double) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let out = try? FileHandle(forWritingTo: url) else { throw FileToolsError.message("Can't write the compressed PDF.") }
        defer { try? out.close() }
        var offset = 0
        var offsets: [Int: Int] = [:]
        func emit(_ d: Data) { out.write(d); offset += d.count }
        func emit(_ s: String) { emit(Data(s.utf8)) }
        func object(_ n: Int, _ body: () -> Void) { offsets[n] = offset; emit("\(n) 0 obj\n"); body(); emit("\nendobj\n") }

        let n = doc.pageCount
        // Object numbers: 1 catalog, 2 pages, then per page: page, contents, image.
        func pageObj(_ i: Int) -> Int { 3 + i * 3 }
        emit("%PDF-1.4\n%\u{E2}\u{E3}\u{CF}\u{D3}\n")
        object(1) { emit("<< /Type /Catalog /Pages 2 0 R >>") }
        object(2) { emit("<< /Type /Pages /Count \(n) /Kids [" + (0..<n).map { "\(pageObj($0)) 0 R" }.joined(separator: " ") + "] >>") }

        let scale = dpi / 72
        for i in 0..<n {
            try autoreleasepool {
                guard let page = doc.page(at: i) else { throw FileToolsError.message("Can't read page \(i + 1).") }
                // Size as displayed (rotation applied), like Preview shows it.
                let thumbSize = page.bounds(for: .cropBox).size
                let shown = page.rotation % 180 == 0 ? thumbSize : CGSize(width: thumbSize.height, height: thumbSize.width)
                let w = max(1, Int(shown.width * scale)), h = max(1, Int(shown.height * scale))
                // PDFKit's thumbnail renders with rotation and a white background.
                let nsimg = page.thumbnail(of: NSSize(width: w, height: h), for: .cropBox)
                var rect = NSRect(x: 0, y: 0, width: w, height: h)
                guard let rendered = nsimg.cgImage(forProposedRect: &rect, context: nil, hints: nil),
                      let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                else { throw FileToolsError.message("Couldn't render page \(i + 1).") }
                ctx.setFillColor(CGColor(gray: 1, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.draw(rendered, in: CGRect(x: 0, y: 0, width: w, height: h))
                guard let raster = ctx.makeImage() else { throw FileToolsError.message("Couldn't render page \(i + 1).") }
                let jpeg = NSMutableData()
                guard let dest = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else { return }
                CGImageDestinationAddImage(dest, raster, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                guard CGImageDestinationFinalize(dest) else { throw FileToolsError.message("Couldn't encode page \(i + 1).") }

                let pw = String(format: "%.2f", shown.width), ph = String(format: "%.2f", shown.height)
                let p = pageObj(i)
                object(p) {
                    emit("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(pw) \(ph)] /Contents \(p + 1) 0 R "
                         + "/Resources << /XObject << /Im0 \(p + 2) 0 R >> /ProcSet [/PDF /ImageC] >> >>")
                }
                let content = "q \(pw) 0 0 \(ph) 0 0 cm /Im0 Do Q"
                object(p + 1) { emit("<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream") }
                object(p + 2) {
                    emit("<< /Type /XObject /Subtype /Image /Width \(w) /Height \(h) /ColorSpace /DeviceRGB "
                         + "/BitsPerComponent 8 /Filter /DCTDecode /Length \(jpeg.length) >>\nstream\n")
                    emit(jpeg as Data)
                    emit("\nendstream")
                }
            }
        }
        let total = 3 + n * 3
        let xref = offset
        var table = "xref\n0 \(total)\n0000000000 65535 f \n"
        for k in 1..<total { table += String(format: "%010d 00000 n \n", offsets[k] ?? 0) }
        emit(table + "trailer\n<< /Size \(total) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n")
    }
}
