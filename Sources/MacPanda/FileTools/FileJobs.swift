import AVFoundation
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Implementations of every File Tools action. Everything streams or works page-by-page,
/// so multi-GB inputs never need to fit in memory.
enum FileJobs {
    struct Outcome {
        var outputs: [URL] = []
        var notes: [String] = []
    }

    /// `progress(itemIndex, fractionOfThatItem)`
    typealias ItemProgress = @Sendable (Int, Double) -> Void

    /// Runs `action` on every input. Several files run side by side; how many is decided by
    /// `WorkBudget` before each file starts (cores, heat, battery, memory, file sizes).
    /// `interactive`: the user is watching a window (full speed even on battery).
    /// `onGentle` reports why a batch is being slowed down, if it is.
    static func run(_ action: FileAction, inputs: [URL], options o: JobOptions, interactive: Bool = true,
                    onGentle: (@Sendable (String?) -> Void)? = nil,
                    progress: @escaping ItemProgress) async throws -> Outcome {
        WorkBudget.startWatchingMemory()
        let qos: QualityOfService = interactive ? .userInitiated : .utility
        if action.together {
            let out = try await WorkBudget.$processQoS.withValue(qos) {
                try await WorkBudget.$ffmpegThreads.withValue(WorkBudget.performanceCores) {
                    try await runTogether(action, inputs, o) { progress(0, $0) }
                }
            }
            releaseNames(out.outputs)
            return out
        }
        let base = min(inputs.count, WorkBudget.baseWidth(for: action.id, inputs: inputs))
        var results = [Outcome?](repeating: nil, count: inputs.count)
        var lastReason: String?
        try await withThrowingTaskGroup(of: (Int, Outcome).self) { group in
            var next = 0, running = 0
            func fill() {
                let (allowed, reason) = WorkBudget.width(base: base, interactive: interactive)
                if reason != lastReason { lastReason = reason; onGentle?(reason) }
                let threads = WorkBudget.threads(width: allowed)
                while running < allowed, next < inputs.count {
                    let i = next, url = inputs[i]
                    next += 1; running += 1
                    group.addTask(priority: interactive ? .userInitiated : .utility) {
                        try await WorkBudget.$processQoS.withValue(qos) {
                            try await WorkBudget.$ffmpegThreads.withValue(threads) {
                                try Task.checkCancellation()
                                var one = Outcome()
                                if action.id == "compress" {
                                    let r = try compress(url, targetBytes: o.targetKB * 1000, keepFormat: o.keepFormat)
                                    one.outputs = [r.url]; one.notes = [r.note]
                                } else {
                                    let r = try await runOne(action, url, o) { progress(i, $0) }
                                    one.outputs = r.outputs; one.notes = r.notes
                                }
                                progress(i, 1)
                                return (i, one)
                            }
                        }
                    }
                }
            }
            fill()
            while let (i, one) = try await group.next() {
                running -= 1
                results[i] = one
                fill()
            }
        }
        // Keep outputs in the order the files were given.
        let out = results.compactMap { $0 }.reduce(into: Outcome()) { $0.outputs += $1.outputs; $0.notes += $1.notes }
        releaseNames(out.outputs)
        return out
    }

    /// How many files of one action may run at once (before live conditions). Used by tests and logs.
    static func parallelism(for a: FileAction) -> Int { WorkBudget.baseWidth(for: a.id, inputs: []) }

    // MARK: Dispatch

    private static func runOne(_ a: FileAction, _ src: URL, _ o: JobOptions, _ p: @escaping @Sendable (Double) -> Void) async throws -> Outcome {
        switch a.id {
        case "mp3":
            let q = ["0", "2", "5"][min(max(o.quality, 0), 2)]
            return Outcome(outputs: [try await ffmpeg(src, ext: "mp3", ["-vn", "-map", "0:a:0", "-c:a", "libmp3lame", "-q:a", q], p)])
        case "wav":
            if FFmpeg.isAvailable { return Outcome(outputs: [try await ffmpeg(src, ext: "wav", ["-vn", "-map", "0:a:0", "-c:a", "pcm_s16le"], p)]) }
            let dst = output(for: src, ext: "wav")
            let r = try await Proc.run("/usr/bin/afconvert", ["-f", "WAVE", "-d", "LEI16", src.path, dst.path])
            guard r.status == 0 else { throw FileToolsError.message("WAV conversion of this file needs ffmpeg. \(r.stderr)") }
            return Outcome(outputs: [dst])
        case "gif":
            let q = min(max(o.quality, 0), 2)
            let (w, fps) = [(720, 15), (540, 12), (400, 10)][q]
            let vf = "fps=\(fps),scale='min(\(w),iw)':-2:flags=lanczos,split[s0][s1];[s0]palettegen=stats_mode=diff[pl];[s1][pl]paletteuse=dither=bayer:bayer_scale=5"
            return Outcome(outputs: [try await ffmpeg(src, ext: "gif", ["-vf", vf, "-loop", "0"], p)])
        case "m4a":
            let info = await MediaInfo.load(src)
            let rates = [256_000, 192_000, 128_000]
            let target = rates[min(max(o.quality, 0), 2)]
            // The audio is already AAC at (or below) the chosen quality: copy it out, no re-encoding.
            if FFmpeg.isAvailable, info.audioIsAAC, info.audioRate > 0, info.audioRate <= Double(target) * 1.1 || o.quality == 0 {
                let out = try await ffmpeg(src, ext: "m4a", ["-vn", "-map", "0:a:0", "-c:a", "copy"], p)
                return Outcome(outputs: [out], notes: ["\(src.lastPathComponent): audio copied as is (no quality loss, instant)."])
            }
            if FFmpeg.isAvailable {
                return Outcome(outputs: [try await ffmpeg(src, ext: "m4a", ["-vn", "-map", "0:a:0", "-c:a", "aac_at", "-b:a", "\(target / 1000)k"], p)])
            }
            return Outcome(outputs: [try await export(src, ext: "m4a", preset: AVAssetExportPresetAppleM4A, type: .m4a, p)])
        case "mp4":
            let q = min(max(o.quality, 0), 2)
            let info = await MediaInfo.load(src)
            let cap: CGFloat = [.greatestFiniteMagnitude, 1920, 1280][q]
            // Already H.264 (+ AAC) and small enough: repackage into .mp4 without re-encoding.
            if info.videoIsH264, info.audioIsAAC || !info.hasAudio, info.longSide <= cap {
                let out: URL
                if FFmpeg.isAvailable {
                    out = try await ffmpeg(src, ext: "mp4", ["-map", "0:v:0", "-map", "0:a:0?", "-c", "copy", "-movflags", "+faststart"], p)
                } else {
                    out = try await export(src, ext: "mp4", preset: AVAssetExportPresetPassthrough, type: .mp4, p)
                }
                return Outcome(outputs: [out], notes: ["\(src.lastPathComponent): repackaged as MP4 without re-encoding (instant, no quality loss)."])
            }
            let preset = [AVAssetExportPresetHighestQuality, AVAssetExportPreset1920x1080, AVAssetExportPreset1280x720][q]
            return Outcome(outputs: [try await export(src, ext: "mp4", preset: preset, type: .mp4, p)])
        case "hevc":
            return try await compressVideo(src, quality: min(max(o.quality, 0), 2), p)
        case "removebg":
            return Outcome(outputs: [try BackgroundRemover.run(src, crop: o.bgCrop, whiteBackground: o.bgWhite)])
        case "jpg", "png", "heic":
            return Outcome(outputs: [try convertImage(src, toExt: a.id, maxPixels: nil, quality: o.quality)])
        case "resize":
            return Outcome(outputs: [try convertImage(src, toExt: nil, maxPixels: o.maxImage)])
        case "pdf2png":
            return Outcome(outputs: try pdfToImages(src, scale: [3.0, 2.0, 1.0][min(max(o.quality, 0), 2)], p))
        case "pdfsplit":
            return Outcome(outputs: try splitPDF(src, every: max(1, o.pages), p))
        case "csvsplit", "textsplit":
            let bytes = o.splitByRows ? nil : Int(o.sizeMB * 1_048_576)
            let rows = o.splitByRows ? max(1, o.rows) : nil
            return Outcome(outputs: try splitLines(src, header: a.id == "csvsplit", maxBytes: bytes, maxRows: rows, p))
        case "chunks":
            return Outcome(outputs: try splitChunks(src, partBytes: Int(o.sizeMB * 1_048_576), p))
        case "join":
            return Outcome(outputs: [try joinParts(src, p)])
        case "extract":
            return Outcome(outputs: [try await extract(src)])
        default:
            throw FileToolsError.message("Unknown action \(a.id)")
        }
    }

    private static func runTogether(_ a: FileAction, _ srcs: [URL], _ o: JobOptions,
                                    _ p: @escaping @Sendable (Double) -> Void) async throws -> Outcome {
        switch a.id {
        case "zip": return Outcome(outputs: [try await compress(srcs)])
        case "zipvolumes": return Outcome(outputs: try await zipVolumes(srcs, sizeMB: o.sizeMB))
        case "zipparts": return try await zipParts(srcs, sizeMB: o.sizeMB, p)
        case "pdfmerge": return Outcome(outputs: [try mergePDFs(srcs, p)])
        case "img2pdf": return Outcome(outputs: [try imagesToPDF(srcs, p)])
        case "csvmerge": return try mergeCSVs(srcs, p)
        default: throw FileToolsError.message("Unknown action \(a.id)")
        }
    }

    // MARK: Naming

    static func outputDir(for src: URL) -> URL {
        Prefs.fileOutputFolder ?? src.deletingLastPathComponent()
    }

    /// Names handed out but not written yet (files run in parallel, so two jobs could pick the same name).
    /// Entries expire after a few minutes and are dropped when a job finishes (the files exist by then).
    nonisolated(unsafe) private static var reserved: [String: Date] = [:]
    private static let reserveLock = NSLock()

    static func releaseNames(_ urls: [URL]) {
        reserveLock.lock(); defer { reserveLock.unlock() }
        for u in urls { reserved.removeValue(forKey: u.path) }
    }

    static func unique(_ url: URL) -> URL {
        reserveLock.lock(); defer { reserveLock.unlock() }
        let now = Date()
        reserved = reserved.filter { now.timeIntervalSince($0.value) < 600 }
        let fm = FileManager.default
        func taken(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) || reserved[u.path] != nil }
        guard taken(url) else { reserved[url.path] = now; return url }
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        for n in 2... {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            let candidate = dir.appendingPathComponent(name)
            if !taken(candidate) { reserved[candidate.path] = now; return candidate }
        }
        return url
    }

    static func output(for src: URL, ext: String, suffix: String = "") -> URL {
        let base = src.deletingPathExtension().lastPathComponent
        return unique(outputDir(for: src).appendingPathComponent("\(base)\(suffix).\(ext)"))
    }

    static func outputFolder(for src: URL, label: String) throws -> URL {
        let base = src.deletingPathExtension().lastPathComponent
        let dir = unique(outputDir(for: src).appendingPathComponent("\(base) (\(label))"))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func size(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    // MARK: Media (ffmpeg)

    private static func ffmpeg(_ src: URL, ext: String, suffix: String = "", _ args: [String], _ p: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let bin = FFmpeg.path else {
            throw FileToolsError.message("This conversion needs ffmpeg. Open MacPanda → File Tools → Install ffmpeg.")
        }
        let duration = await mediaDuration(src)
        var dst = output(for: src, ext: ext, suffix: suffix)
        if dst.path == src.path { dst = output(for: src, ext: ext, suffix: " (converted)") }
        let threads = WorkBudget.ffmpegThreads > 0 ? ["-threads", "\(WorkBudget.ffmpegThreads)"] : []
        let all = ["-hide_banner", "-nostdin", "-y", "-i", src.path] + args + threads
            + ["-progress", "pipe:1", "-nostats", "-loglevel", "error", dst.path]
        let r = try await Proc.run(bin, all, onStdoutLine: { line in
            guard duration > 0, line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)) else { return }
            p(min(0.99, us / 1_000_000 / duration))
        })
        guard r.status == 0 else {
            try? FileManager.default.removeItem(at: dst)
            let msg = r.stderr.contains("matches no streams") ? "This file has no audio track." : r.stderr
            throw FileToolsError.message(msg.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return dst
    }

    /// "Compress video": HEVC on the Mac's hardware encoder, at a bitrate derived from the source so the
    /// result is always clearly smaller. Best keeps the size (≈60% of the bitrate), Balanced caps at 1080p
    /// (≈40%), Smallest at 720p (≈25%). Without ffmpeg, Apple's presets are used and a result that isn't
    /// smaller is discarded.
    /// "Compress video": HEVC on the Mac's hardware encoder, at a bitrate derived from the source so the
    /// result is always clearly smaller. Best keeps the size (≈60% of the bitrate), Balanced caps at 1080p
    /// (≈40%), Smallest at 720p (≈25%). A video that's already compact is left alone. Without ffmpeg,
    /// Apple's presets are used and a result that isn't smaller is discarded.
    private static func compressVideo(_ src: URL, quality q: Int, _ p: @escaping @Sendable (Double) -> Void) async throws -> Outcome {
        let info = await MediaInfo.load(src)
        let srcBytes = Self.size(src)
        if FFmpeg.isAvailable, info.videoRate > 0 {
            let maxSide: CGFloat = [info.longSide, 1920, 1280][q]
            let scale = info.longSide > maxSide ? maxSide / info.longSide : 1
            let pixels = Double(info.pixels) * Double(scale * scale)
            // Ceiling per quality for this many pixels (≈ 8 / 4 / 1.6 Mbps at 1080p), never above the share of the source.
            let ceiling = pixels / (1920 * 1080) * [8_000_000, 4_000_000, 1_600_000][q]
            let target = max(300_000, min(info.videoRate * [0.6, 0.4, 0.25][q], ceiling))
            if scale >= 1, info.videoIsHEVC, info.videoRate <= target * 1.25 {
                return Outcome(outputs: [], notes: ["\(src.lastPathComponent) is already compact (HEVC, \(String(format: "%.1f", info.videoRate / 1_000_000)) Mbps). Try Smallest for a smaller copy."])
            }
            var args = ["-map", "0:v:0", "-map", "0:a:0?", "-c:v", "hevc_videotoolbox", "-b:v", "\(Int(target))",
                        "-maxrate", "\(Int(target * 1.5))", "-bufsize", "\(Int(target * 2))", "-tag:v", "hvc1",
                        "-c:a", "aac_at", "-b:a", q == 2 ? "96k" : "160k", "-movflags", "+faststart"]
            if scale < 1 { args = ["-vf", "scale='min(\(Int(maxSide)),iw)':'min(\(Int(maxSide)),ih)':force_original_aspect_ratio=decrease:force_divisible_by=2"] + args }
            let out = try await ffmpeg(src, ext: "mp4", suffix: " (compressed)", args, p)
            return Outcome(outputs: [out])
        }
        let preset = [AVAssetExportPresetHEVCHighestQuality, AVAssetExportPresetHEVC1920x1080, AVAssetExportPreset1280x720][q]
        let out = try await export(src, ext: "mp4", suffix: " (compressed)", preset: preset, type: .mp4, p)
        if Self.size(out) >= srcBytes {
            try? FileManager.default.removeItem(at: out)
            throw FileToolsError.message("\(src.lastPathComponent) is already well compressed; try Smallest, or install ffmpeg for finer control.")
        }
        return Outcome(outputs: [out])
    }

    private static func mediaDuration(_ src: URL) async -> Double {
        let asset = AVURLAsset(url: src)
        if let d = try? await asset.load(.duration), d.seconds.isFinite, d.seconds > 0 { return d.seconds }
        return 0
    }

    // MARK: Media (native AVFoundation)

    private static func export(_ src: URL, ext: String, suffix: String = "", preset: String, type: AVFileType,
                               _ p: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let asset = AVURLAsset(url: src)
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw FileToolsError.message("This file can't be converted with Apple's encoder.")
        }
        var dst = output(for: src, ext: ext, suffix: suffix)
        if dst.path == src.path { dst = output(for: src, ext: ext, suffix: " (converted)") }
        session.outputURL = dst
        session.outputFileType = type
        session.shouldOptimizeForNetworkUse = true
        let box = SessionBox(session)
        let poller = Task.detached {
            while !Task.isCancelled {
                p(Double(box.session.progress))
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        defer { poller.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                box.session.exportAsynchronously { c.resume() }
            }
        } onCancel: {
            box.session.cancelExport()
        }
        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: dst)
            throw session.error ?? FileToolsError.message("Export failed.")
        }
        return dst
    }

    private final class SessionBox: @unchecked Sendable {
        let session: AVAssetExportSession
        init(_ s: AVAssetExportSession) { session = s }
    }

    // MARK: Images (ImageIO, never decodes more pixels than needed)

    /// The photo's details worth keeping in a converted copy (date taken, camera, lens, colour profile,
    /// location), with orientation reset because the pixels are already upright.
    static func keptMetadata(from src: URL) -> [CFString: Any] {
        guard let s = CGImageSourceCreateWithURL(src as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              var p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] else { return [:] }
        for k in [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight, kCGImagePropertyDepth, kCGImagePropertyHasAlpha,
                  kCGImagePropertyFileSize, kCGImagePropertyPNGDictionary, kCGImagePropertyHEICSDictionary,
                  kCGImagePropertyJFIFDictionary, kCGImagePropertyRawDictionary, kCGImagePropertyMakerAppleDictionary] { p.removeValue(forKey: k) }
        p[kCGImagePropertyOrientation] = 1
        if var t = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] { t[kCGImagePropertyTIFFOrientation] = 1; p[kCGImagePropertyTIFFDictionary] = t }
        return p
    }

    static func convertImage(_ src: URL, toExt: String?, maxPixels: Int?, quality: Int = 1) throws -> URL {
        guard let source = CGImageSourceCreateWithURL(src as CFURL, nil) else {
            throw FileToolsError.message("Can't read this image.")
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let longest = max(w, h, 1)
        let target = min(maxPixels ?? longest, longest)
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,   // respect EXIF orientation
            kCGImageSourceThumbnailMaxPixelSize: target,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
            throw FileToolsError.message("Can't decode this image.")
        }
        var ext = toExt ?? src.pathExtension.lowercased()
        var type: UTType = ext == "jpg" ? .jpeg : (UTType(filenameExtension: ext) ?? .png)
        let writable = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
        if !writable.contains(type.identifier) { ext = "png"; type = .png }
        let suffix = toExt == nil ? " (\(img.width)×\(img.height))" : ""
        var dst = output(for: src, ext: ext, suffix: suffix)
        if dst.path == src.path { dst = output(for: src, ext: ext, suffix: " (converted)") }
        guard let dest = CGImageDestinationCreateWithURL(dst as CFURL, type.identifier as CFString, 1, nil) else {
            throw FileToolsError.message("Can't write \(ext.uppercased()).")
        }
        var outProps = keptMetadata(from: src)
        let q = min(max(quality, 0), 2)
        if type == .jpeg { outProps[kCGImageDestinationLossyCompressionQuality] = [0.92, 0.82, 0.65][q] }
        if type == .heic { outProps[kCGImageDestinationLossyCompressionQuality] = [0.85, 0.75, 0.6][q] }
        CGImageDestinationAddImage(dest, img, outProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw FileToolsError.message("Couldn't save the image.") }
        return dst
    }

    // MARK: PDF (PDFKit, page by page)

    private static func pdfToImages(_ src: URL, scale: CGFloat = 2, _ p: @Sendable (Double) -> Void) throws -> [URL] {
        guard let doc = PDFDocument(url: src) else { throw FileToolsError.message("Can't open this PDF.") }
        let dir = try outputFolder(for: src, label: "pages")
        let base = src.deletingPathExtension().lastPathComponent
        var out: [URL] = []
        for i in 0..<doc.pageCount {
            try autoreleasepool {
                guard let page = doc.page(at: i) else { return }
                let box = page.bounds(for: .mediaBox)
                let w = Int(box.width * scale), h = Int(box.height * scale)
                guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
                else { return }
                ctx.setFillColor(CGColor(gray: 1, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.scaleBy(x: scale, y: scale)
                page.draw(with: .mediaBox, to: ctx)
                guard let img = ctx.makeImage() else { return }
                let url = dir.appendingPathComponent(String(format: "%@_p%03d.png", base, i + 1))
                guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
                CGImageDestinationAddImage(dest, img, nil)
                if CGImageDestinationFinalize(dest) { out.append(url) } else { throw FileToolsError.message("Couldn't write page \(i + 1).") }
            }
            p(Double(i + 1) / Double(max(doc.pageCount, 1)))
        }
        return out
    }

    private static func splitPDF(_ src: URL, every n: Int, _ p: @Sendable (Double) -> Void) throws -> [URL] {
        guard let doc = PDFDocument(url: src) else { throw FileToolsError.message("Can't open this PDF.") }
        guard doc.pageCount > n else { throw FileToolsError.message("This PDF has only \(doc.pageCount) page(s).") }
        let dir = try outputFolder(for: src, label: "split")
        let base = src.deletingPathExtension().lastPathComponent
        var out: [URL] = []
        var start = 0, part = 1
        while start < doc.pageCount {
            let end = min(start + n, doc.pageCount)
            let piece = PDFDocument()
            for i in start..<end {
                if let page = doc.page(at: i)?.copy() as? PDFPage { piece.insert(page, at: piece.pageCount) }
            }
            let name = n == 1 ? String(format: "%@_p%03d.pdf", base, start + 1)
                : String(format: "%@_pages_%03d-%03d.pdf", base, start + 1, end)
            let url = dir.appendingPathComponent(name)
            guard piece.write(to: url) else { throw FileToolsError.message("Couldn't write part \(part).") }
            out.append(url)
            start = end
            part += 1
            p(Double(start) / Double(doc.pageCount))
        }
        return out
    }

    private static func mergePDFs(_ srcs: [URL], _ p: @Sendable (Double) -> Void) throws -> URL {
        let merged = PDFDocument()
        for (i, src) in srcs.enumerated() {
            guard let doc = PDFDocument(url: src) else { throw FileToolsError.message("Can't open \(src.lastPathComponent).") }
            for j in 0..<doc.pageCount {
                if let page = doc.page(at: j)?.copy() as? PDFPage { merged.insert(page, at: merged.pageCount) }
            }
            p(Double(i + 1) / Double(srcs.count))
        }
        let dst = unique(outputDir(for: srcs[0]).appendingPathComponent("Merged.pdf"))
        guard merged.write(to: dst) else { throw FileToolsError.message("Couldn't write the merged PDF.") }
        return dst
    }

    private static func imagesToPDF(_ srcs: [URL], _ p: @Sendable (Double) -> Void) throws -> URL {
        let doc = PDFDocument()
        for (i, src) in srcs.enumerated() {
            autoreleasepool {
                if let img = NSImage(contentsOf: src), let page = PDFPage(image: img) {
                    doc.insert(page, at: doc.pageCount)
                }
            }
            p(Double(i + 1) / Double(srcs.count))
        }
        guard doc.pageCount > 0 else { throw FileToolsError.message("None of these images could be read.") }
        let name = srcs.count == 1 ? srcs[0].deletingPathExtension().lastPathComponent + ".pdf" : "Images.pdf"
        let dst = unique(outputDir(for: srcs[0]).appendingPathComponent(name))
        guard doc.write(to: dst) else { throw FileToolsError.message("Couldn't write the PDF.") }
        return dst
    }

    // MARK: CSV / text split (streaming, quote-aware)

    /// Buffered writer for one output part.
    private final class PartWriter {
        let url: URL
        private let handle: FileHandle
        private var buffer = [UInt8]()
        private(set) var bytes = 0
        private(set) var rows = 0

        init(url: URL, header: [UInt8]?) throws {
            self.url = url
            FileManager.default.createFile(atPath: url.path, contents: nil)
            handle = try FileHandle(forWritingTo: url)
            buffer.reserveCapacity(1 << 23)
            if let header { write(header[...]); rows = 0 }
        }

        func write(_ bytes: ArraySlice<UInt8>) {
            buffer.append(contentsOf: bytes)
            self.bytes += bytes.count
            if buffer.count >= 1 << 23 { flush() }
        }

        func endRecord() { rows += 1 }

        func flush() {
            guard !buffer.isEmpty else { return }
            buffer.withUnsafeBytes { handle.write(Data($0)) }
            buffer.removeAll(keepingCapacity: true)
        }

        func close() { flush(); try? handle.close() }
    }

    /// Splits at record boundaries. For CSV (`header`), newlines inside quoted fields never end a
    /// record and the header row is repeated at the top of every part.
    static func splitLines(_ src: URL, header useHeader: Bool, maxBytes: Int?, maxRows: Int?,
                           _ p: @Sendable (Double) -> Void) throws -> [URL] {
        guard let input = InputStream(url: src) else { throw FileToolsError.message("Can't read this file.") }
        input.open()
        defer { input.close() }
        let total = Double(max(size(src), 1))
        let dir = try outputFolder(for: src, label: "parts")
        let base = src.deletingPathExtension().lastPathComponent
        let ext = src.pathExtension.isEmpty ? "txt" : src.pathExtension

        let chunk = 1 << 22
        var buf = [UInt8](repeating: 0, count: chunk)
        var carry = [UInt8]()          // start of a record that spans chunks
        var header: [UInt8]? = nil
        var inQuotes = false
        var writer: PartWriter? = nil
        var outputs: [URL] = []
        var readTotal = 0

        func startPart() throws {
            writer?.close()
            let url = dir.appendingPathComponent(String(format: "%@_part%03d.%@", base, outputs.count + 1, ext))
            writer = try PartWriter(url: url, header: header)
            outputs.append(url)
        }

        /// Emit one complete record made of `carry` + `slice`.
        func emit(_ slice: ArraySlice<UInt8>) throws {
            let length = carry.count + slice.count
            if useHeader && header == nil {
                header = carry + Array(slice)
                carry.removeAll(keepingCapacity: true)
                return
            }
            if let w = writer {
                let overSize = maxBytes.map { w.rows > 0 && w.bytes + length > $0 } ?? false
                let overRows = maxRows.map { w.rows >= $0 } ?? false
                if overSize || overRows { try startPart() }
            } else {
                try startPart()
            }
            if !carry.isEmpty { writer!.write(carry[...]); carry.removeAll(keepingCapacity: true) }
            writer!.write(slice)
            writer!.endRecord()
        }

        while true {
            try Task.checkCancellation()
            let n = input.read(&buf, maxLength: chunk)
            if n < 0 { throw input.streamError ?? FileToolsError.message("Read error.") }
            if n == 0 { break }
            readTotal += n
            // Find record ends in this chunk (fast, no allocation).
            var ends: [Int] = []
            buf.withUnsafeBufferPointer { ptr in
                for i in 0..<n {
                    let b = ptr[i]
                    if b == 0x22 && useHeader { inQuotes.toggle() }       // "
                    else if b == 0x0A && !inQuotes { ends.append(i) }     // \n
                }
            }
            var start = 0
            for e in ends {
                try emit(buf[start...e])
                start = e + 1
            }
            if start < n { carry.append(contentsOf: buf[start..<n]) }
            p(Double(readTotal) / total)
        }
        if !carry.isEmpty { let rest = carry; carry.removeAll(); try emit(rest[...]) }
        if outputs.isEmpty, let header {             // header-only file
            writer = try PartWriter(url: dir.appendingPathComponent("\(base)_part001.\(ext)"), header: header)
            outputs.append(writer!.url)
        }
        writer?.close()
        return outputs
    }

    private static func mergeCSVs(_ srcs: [URL], _ p: @Sendable (Double) -> Void) throws -> Outcome {
        let dst = unique(outputDir(for: srcs[0]).appendingPathComponent("Merged.csv"))
        FileManager.default.createFile(atPath: dst.path, contents: nil)
        let out = try FileHandle(forWritingTo: dst)
        defer { try? out.close() }
        var firstHeader: Data?
        var notes: [String] = []
        var endedWithNewline = true
        for (i, src) in srcs.enumerated() {
            let fh = try FileHandle(forReadingFrom: src)
            defer { try? fh.close() }
            var firstChunk = true
            while let data = try fh.read(upToCount: 1 << 22), !data.isEmpty {
                var slice = data[...]
                if firstChunk {
                    firstChunk = false
                    let headerEnd = data.firstIndex(of: 0x0A).map { data.index(after: $0) } ?? data.endIndex
                    let header = data[data.startIndex..<headerEnd]
                    if firstHeader == nil {
                        firstHeader = Data(header)
                    } else if Data(header) == firstHeader {
                        slice = data[headerEnd...]
                    } else {
                        notes.append("\(src.lastPathComponent) has a different header; its rows were appended as-is.")
                    }
                    if !endedWithNewline { out.write(Data([0x0A])) }
                }
                out.write(Data(slice))
                endedWithNewline = data.last == 0x0A
            }
            p(Double(i + 1) / Double(srcs.count))
        }
        return Outcome(outputs: [dst], notes: notes)
    }

    // MARK: Split any file into parts / join them back

    private static func splitChunks(_ src: URL, partBytes: Int, _ p: @Sendable (Double) -> Void) throws -> [URL] {
        guard partBytes >= 1024 else { throw FileToolsError.message("Part size is too small.") }
        let total = size(src)
        guard total > Int64(partBytes) else { throw FileToolsError.message("The file is already smaller than the part size.") }
        let dir = try outputFolder(for: src, label: "parts")
        let fh = try FileHandle(forReadingFrom: src)
        defer { try? fh.close() }
        var outputs: [URL] = []
        var done: Int64 = 0
        while done < total {
            try Task.checkCancellation()
            let url = dir.appendingPathComponent(String(format: "%@.%03d", src.lastPathComponent, outputs.count + 1))
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let out = try FileHandle(forWritingTo: url)
            var written = 0
            while written < partBytes {
                let want = min(1 << 23, partBytes - written)
                guard let data = try fh.read(upToCount: want), !data.isEmpty else { break }
                out.write(data)
                written += data.count
                done += Int64(data.count)
                p(Double(done) / Double(total))
            }
            try out.close()
            outputs.append(url)
        }
        return outputs
    }

    private static func joinParts(_ any: URL, _ p: @Sendable (Double) -> Void) throws -> URL {
        let dir = any.deletingLastPathComponent()
        let baseName = any.deletingPathExtension().lastPathComponent        // "file.csv"
        let parts = (try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))
            .filter { $0.deletingPathExtension().lastPathComponent == baseName && Int($0.pathExtension) != nil && $0.pathExtension.count == 3 }
            .sorted { $0.pathExtension < $1.pathExtension }
        guard !parts.isEmpty else { throw FileToolsError.message("No parts found next to \(any.lastPathComponent).") }
        for (i, part) in parts.enumerated() where Int(part.pathExtension) != i + 1 {
            throw FileToolsError.message("Part .\(String(format: "%03d", i + 1)) is missing.")
        }
        let dstDir = Prefs.fileOutputFolder ?? (dir.lastPathComponent.hasSuffix("(parts)") ? dir.deletingLastPathComponent() : dir)
        let dst = unique(dstDir.appendingPathComponent(baseName))
        FileManager.default.createFile(atPath: dst.path, contents: nil)
        let out = try FileHandle(forWritingTo: dst)
        defer { try? out.close() }
        for (i, part) in parts.enumerated() {
            let fh = try FileHandle(forReadingFrom: part)
            while let data = try fh.read(upToCount: 1 << 23), !data.isEmpty { out.write(data) }
            try fh.close()
            p(Double(i + 1) / Double(parts.count))
        }
        return dst
    }

    // MARK: Archives

    private static func compress(_ srcs: [URL]) async throws -> URL {
        let parent = srcs[0].deletingLastPathComponent()
        if srcs.count == 1 {
            let dst = unique(outputDir(for: srcs[0]).appendingPathComponent(srcs[0].lastPathComponent + ".zip"))
            let r = try await Proc.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", srcs[0].path, dst.path])
            guard r.status == 0 else { throw FileToolsError.message(r.stderr) }
            return dst
        }
        let dst = unique(outputDir(for: srcs[0]).appendingPathComponent("Archive.zip"))
        let names = srcs.map { $0.deletingLastPathComponent() == parent ? $0.lastPathComponent : $0.path }
        let r = try await Proc.run("/usr/bin/zip", ["-q", "-r", "-X", dst.path] + names + ["-x", "*.DS_Store"], cwd: parent)
        guard r.status == 0 else { throw FileToolsError.message(r.stderr) }
        return dst
    }

    private static func extract(_ src: URL) async throws -> URL {
        let name = src.lastPathComponent
        let lower = name.lowercased()
        var stem = src.deletingPathExtension().lastPathComponent
        if stem.lowercased().hasSuffix(".tar") { stem = String(stem.dropLast(4)) }
        let isTar = lower.hasSuffix(".tar") || lower.hasSuffix(".tgz") || lower.hasSuffix(".tbz") || lower.hasSuffix(".tbz2")
            || lower.hasSuffix(".txz") || lower.contains(".tar.")
        if lower.hasSuffix(".zip") || isTar {
            let dir = unique(outputDir(for: src).appendingPathComponent(stem))
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let r = lower.hasSuffix(".zip")
                ? try await Proc.run("/usr/bin/ditto", ["-x", "-k", src.path, dir.path])
                : try await Proc.run("/usr/bin/tar", ["-xf", src.path, "-C", dir.path])
            guard r.status == 0 else { throw FileToolsError.message(r.stderr) }
            // Avoid a pointless "name/name/…" when the archive holds one top-level folder of the same name.
            let items = (try? FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0 != "__MACOSX" }) ?? []
            var isDir: ObjCBool = false
            if items.count == 1, items[0] == stem || items[0] == dir.lastPathComponent,
               FileManager.default.fileExists(atPath: dir.appendingPathComponent(items[0]).path, isDirectory: &isDir), isDir.boolValue {
                let inner = dir.appendingPathComponent(items[0])
                let tmp = dir.deletingLastPathComponent().appendingPathComponent(".macpanda-\(UUID().uuidString)")
                try FileManager.default.moveItem(at: inner, to: tmp)
                try? FileManager.default.removeItem(at: dir)
                try FileManager.default.moveItem(at: tmp, to: dir)
            }
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("__MACOSX"))
            return dir
        }
        // Single compressed file: data.csv.gz → data.csv
        let tool: String
        switch src.pathExtension.lowercased() {
        case "gz": tool = "/usr/bin/gzip"
        case "bz2": tool = "/usr/bin/bzip2"
        default: throw FileToolsError.message("Unsupported archive type: .\(src.pathExtension)")
        }
        let dst = unique(outputDir(for: src).appendingPathComponent(stem))
        let r = try await Proc.run(tool, ["-dc", src.path], stdoutTo: dst)
        guard r.status == 0 else { try? FileManager.default.removeItem(at: dst); throw FileToolsError.message(r.stderr) }
        return dst
    }

    private static func zipVolumes(_ srcs: [URL], sizeMB: Double) async throws -> [URL] {
        let kb = max(64, Int(sizeMB * 1024))
        let first = srcs[0]
        let label = "split ZIP"
        let dir = try outputFolder(for: srcs.count == 1 ? first : first.deletingLastPathComponent().appendingPathComponent("Archive"), label: label)
        let base = srcs.count == 1 ? first.deletingPathExtension().lastPathComponent : "Archive"
        let dst = dir.appendingPathComponent(base + ".zip")
        let r: Proc.Result
        if srcs.count == 1, FileKind.of(first) == .zip {
            r = try await Proc.run("/usr/bin/zip", ["-q", "-s", "\(kb)k", first.path, "--out", dst.path])
        } else {
            let parent = first.deletingLastPathComponent()
            r = try await Proc.run("/usr/bin/zip", ["-q", "-r", "-X", "-s", "\(kb)k", dst.path] + srcs.map(\.lastPathComponent)
                                   + ["-x", "*.DS_Store"], cwd: parent)
        }
        guard r.status == 0 else { throw FileToolsError.message(r.stderr) }
        return ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).sorted { $0.path < $1.path }
    }

    /// Packs files into independent ZIPs that each stay under the limit (first-fit decreasing).
    private static func zipParts(_ srcs: [URL], sizeMB: Double, _ p: @escaping @Sendable (Double) -> Void) async throws -> Outcome {
        struct Item { let root: URL; let rel: String; let size: Int64 }
        let fm = FileManager.default
        var items: [Item] = []
        var temps: [URL] = []
        defer { temps.forEach { try? fm.removeItem(at: $0) } }

        for src in srcs {
            switch FileKind.of(src) {
            case .folder:
                let root = src.deletingLastPathComponent()
                if let e = fm.enumerator(at: src, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
                    for case let f as URL in e where f.lastPathComponent != ".DS_Store" {
                        let v = try? f.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                        guard v?.isRegularFile == true else { continue }
                        items.append(Item(root: root, rel: String(f.path.dropFirst(root.path.count + 1)), size: Int64(v?.fileSize ?? 0)))
                    }
                }
            case .zip:
                let tmp = fm.temporaryDirectory.appendingPathComponent("macpanda-\(UUID().uuidString)")
                temps.append(tmp)
                let inner = tmp.appendingPathComponent(src.deletingPathExtension().lastPathComponent)
                try fm.createDirectory(at: inner, withIntermediateDirectories: true)
                let r = try await Proc.run("/usr/bin/ditto", ["-x", "-k", src.path, inner.path])
                guard r.status == 0 else { throw FileToolsError.message(r.stderr) }
                if let e = fm.enumerator(at: inner, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
                    for case let f as URL in e where !f.path.contains("__MACOSX") && f.lastPathComponent != ".DS_Store" {
                        let v = try? f.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                        guard v?.isRegularFile == true else { continue }
                        items.append(Item(root: tmp, rel: String(f.path.dropFirst(tmp.path.count + 1)), size: Int64(v?.fileSize ?? 0)))
                    }
                }
            default:
                items.append(Item(root: src.deletingLastPathComponent(), rel: src.lastPathComponent, size: size(src)))
            }
        }
        guard !items.isEmpty else { throw FileToolsError.message("Nothing to zip.") }

        let limit = Int64(sizeMB * 1_048_576)
        var bins: [[Item]] = []
        var binSizes: [Int64] = []
        var oversize = 0
        for it in items.sorted(by: { $0.size > $1.size }) {
            if it.size > limit { oversize += 1; bins.append([it]); binSizes.append(it.size); continue }
            if let i = binSizes.firstIndex(where: { $0 + it.size <= limit }) {
                bins[i].append(it); binSizes[i] += it.size
            } else {
                bins.append([it]); binSizes.append(it.size)
            }
        }

        let first = srcs[0]
        let base = srcs.count == 1 ? first.deletingPathExtension().lastPathComponent : "Archive"
        let dir = try outputFolder(for: srcs.count == 1 ? first : first.deletingLastPathComponent().appendingPathComponent(base), label: "ZIP parts")
        var outputs: [URL] = []
        for (i, bin) in bins.enumerated() {
            try Task.checkCancellation()
            let dst = dir.appendingPathComponent(String(format: "%@_part%02d.zip", base, i + 1))
            for (root, group) in Dictionary(grouping: bin, by: { $0.root }) {
                let list = group.map(\.rel).joined(separator: "\n").data(using: .utf8)
                let r = try await Proc.run("/usr/bin/zip", ["-q", "-X", dst.path, "-@"], cwd: root, stdin: list)
                guard r.status == 0 else { throw FileToolsError.message(r.stderr) }
            }
            outputs.append(dst)
            p(Double(i + 1) / Double(bins.count))
        }
        var notes = ["\(items.count) files packed into \(bins.count) ZIP\(bins.count == 1 ? "" : "s")."]
        if oversize > 0 { notes.append("\(oversize) file(s) are bigger than the limit on their own and got their own ZIP.") }
        return Outcome(outputs: outputs, notes: notes)
    }
}
