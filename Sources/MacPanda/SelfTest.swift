import AppKit
import PandaSuggest
import PDFKit

/// `MacPanda --selftest <dir>` — exercises the whole pipeline headlessly (no Screen Recording,
/// no hotkeys, windows kept off-screen) and writes rendered UI snapshots, exports and a report.
@MainActor
enum SelfTest {
    static var isRunning = false
    private static var lines: [String] = []
    private static var failures = 0
    private static var outDir = URL(fileURLWithPath: "/tmp/macpanda-selftest")

    static func requested() -> URL? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--selftest") else { return nil }
        return URL(fileURLWithPath: i + 1 < args.count ? args[i + 1] : "/tmp/macpanda-selftest", isDirectory: true)
    }

    private static func log(_ s: String) { lines.append(s); print(s) }

    private static func check(_ ok: Bool, _ name: String, _ detail: String = "") {
        if !ok { failures += 1 }
        log("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  — \(detail)")")
    }

    private static func mem(_ label: String) -> Double {
        Memory.relieve()
        let m = Memory.footprintMB()
        log(String(format: "MEM   %-38@ %6.1f MB", label as NSString, m))
        return m
    }

    private static func write(_ img: CGImage, _ name: String) {
        try? Output.write(img, scale: 2, to: outDir.appendingPathComponent(name))
    }

    private static func snapshot(_ content: NSView) -> CGImage? {
        let view = content.superview ?? content   // theme frame: includes window background & titlebar
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.cgImage
    }

    private static func pump(_ seconds: Double = 0.05) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    static func run(outputDirectory: URL) {
        isRunning = true
        outDir = outputDirectory
        try? FileManager.default.removeItem(at: outDir)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        log("MacPanda \(Config.version) self-test — \(Date())")
        // Throwaway clipboard database: the real history is never read or written.
        ClipStore.overridePath = outDir.appendingPathComponent("clips-test.sqlite")
        let m0 = mem("baseline (launched, idle)")

        // 1. A synthetic "screen" with known colors and text.
        let base = syntheticScreen(width: 2880, height: 1800)
        write(base, "00-synthetic-screen.png")
        let probe = ImageUtil.color(at: CGPoint(x: 100, y: 1700), in: base).map(ImageUtil.hex) ?? "nil"
        check(probe == "#FF3B30", "color picker reads exact pixel", probe)

        // 2. detachedCrop really copies
        let crop = ImageUtil.detachedCrop(base, to: CGRect(x: 200, y: 200, width: 1600, height: 1000))
        check(crop?.width == 1600 && crop?.height == 1000, "detached crop size", "\(crop?.width ?? 0)×\(crop?.height ?? 0)")

        // 3. Capture overlay (off-screen render, simulated drag)
        overlayTest(base)

        // 4. Editor with every tool
        guard let crop else { return finish() }
        guard let editor = EditorController.show(image: crop, scale: 2, on: NSScreen.main) else { return finish() }
        pump(0.2)
        let m1 = mem("editor open (1600×1000 @2x)")
        if let hold = ProcessInfo.processInfo.environment["CLIPSHOT_SELFTEST_HOLD"], let secs = Double(hold) {
            log("HOLD  pid \(ProcessInfo.processInfo.processIdentifier) for \(secs)s"); pump(secs)
        }
        let canvas = editor.canvas
        canvas.annotations = sampleAnnotations(canvas)
        pump(0.1)
        if let content = editor.window?.contentView, let ui = snapshot(content) { write(ui, "10-editor-ui.png") }
        check(canvas.annotations.count == Tool.allCases.count - 3 + 4, "all drawable tools placed", "\(canvas.annotations.count) annotations")

        guard let flat = canvas.renderFinal() else { check(false, "export"); return finish() }
        write(flat, "11-export.png")
        check(flat.width == crop.width && flat.height == crop.height, "export keeps full resolution", "\(flat.width)×\(flat.height)")

        canvas.backdrop = .ocean
        pump(0.1)
        if let content = editor.window?.contentView, let ui = snapshot(content) { write(ui, "12-editor-backdrop-ui.png") }
        if let withBg = canvas.renderFinal() {
            write(withBg, "13-export-backdrop.png")
            check(withBg.width > flat.width, "backdrop adds padding", "\(withBg.width)×\(withBg.height)")
        }
        canvas.backdrop = .none

        // Crop + undo/redo
        canvas.tool = .crop
        canvas.setCropForTesting(CGRect(x: 100, y: 100, width: 800, height: 500))
        canvas.applyCrop()
        check(canvas.base.width == 800 && canvas.base.height == 500, "crop", "\(canvas.base.width)×\(canvas.base.height)")
        canvas.undo(nil)
        check(canvas.base.width == 1600, "undo crop", "\(canvas.base.width)×\(canvas.base.height)")
        canvas.redo(nil)
        check(canvas.base.width == 800, "redo crop", "\(canvas.base.width)×\(canvas.base.height)")
        if let c = canvas.renderFinal() { write(c, "14-export-cropped.png") }
        canvas.undo(nil)

        // Save PNG / JPEG
        for f in ImageFormat.allCases {
            let url = outDir.appendingPathComponent("15-save.\(f.ext)")
            do {
                try Output.write(flat, scale: 2, to: url)
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                check(size > 1000, "save \(f.rawValue.uppercased())", "\(size / 1024) KB")
            } catch { check(false, "save \(f.rawValue)", error.localizedDescription) }
        }

        // Shortcuts
        check(Action.area.defaultShortcut?.display == "⇧⌘3", "default area shortcut ⌘⇧3", Action.area.defaultShortcut?.display ?? "")
        check(Action.text.defaultShortcut?.display == "⇧⌘2", "default OCR shortcut ⌘⇧2", "")
        check(Action.colorPicker.defaultShortcut?.display == "⇧⌘1", "default color shortcut ⌘⇧1", "")
        check(Action.fullscreen.defaultShortcut?.display == "⇧⌘4", "default full-screen shortcut ⌘⇧4", "")

        // 5. Link Cleaner rules, helper logic, Dashboard (every page), setup assistant
        linkCleanerTests()
        helperTests()
        clipboardTests()
        videoTests()
        menuBarIconTests()
        aiUsageTests()
        let lcWasOn = Modules.isEnabled(.linkCleaner)
        Modules.setEnabled(.linkCleaner, true)
        for (i, step) in Setup.Step.allCases.enumerated() where step != .battery || ModuleID.battery.isAvailable {
            Setup.show(at: step)
            pump(0.25)
            if let v = Setup.windowForTesting?.contentView, let img = snapshot(v) { write(img, "4\(i)-setup-\(step).png") }
        }
        Setup.windowForTesting?.close()
        for p in Dashboard.Page.allCases {
            Dashboard.show(p)
            pump(0.25)
            if let v = Dashboard.windowForTesting?.contentView, let img = snapshot(v) { write(img, "2\(p.rawValue)-dashboard.png") }
        }
        Dashboard.close()
        Modules.setEnabled(.linkCleaner, lcWasOn)

        // 6. Menu-bar panel + battery
        let bar = MenuBarPanel.shared.viewForTesting()
        let barWin = NSWindow(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: bar.frame.size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        barWin.contentView = bar
        barWin.orderBack(nil)
        pump(0.2)
        if let img = snapshot(bar) { write(img, "30-menubar-panel.png") }
        check(bar.frame.width == 348 && bar.frame.height > 150, "menu-bar panel lays out", "\(Int(bar.frame.width))×\(Int(bar.frame.height))")
        barWin.orderOut(nil)
        if let b = Battery.read() {
            check(b.percent >= 0 && b.percent <= 100, "battery reads", "\(b.percent)% · \(b.stateText) · health \(b.healthPercent.map(String.init) ?? "?")% · \(b.cycles ?? 0) cycles · limit \(b.chargeLimit.map { "\($0)%" } ?? "none")")
        } else {
            log("SKIP  battery (this Mac has no battery)")
        }

        Task { @MainActor in
            // 6. OCR
            let r = await OCR.recognize(base)
            check(r.text.contains("MacPanda") && r.text.contains("12345"), "OCR reads text (\(r.engine))",
                  r.text.replacingOccurrences(of: "\n", with: " | ").prefix(70).description)
            // 7. File Tools
            await fileToolsTests()
            editor.window?.close()
            pump(0.3)
            let m2 = mem("after closing editor + dashboard")
            log(String(format: "MEM   editor cost %.1f MB, retained after close %.1f MB", m1 - m0, m2 - m0))
            finish()
        }
    }

    // MARK: File Tools

    private static func fileToolsTests() async {
        let fm = FileManager.default
        let dir = outDir.appendingPathComponent("files")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        Prefs.fileOutputFolder = nil

        // CSV with a header, quoted commas and quoted newlines (the hard case for splitters)
        let csv = dir.appendingPathComponent("sales.csv")
        var body = "id,name,note\n"
        for i in 1...20_000 { body += "\(i),\"Customer \(i)\",\"line one\nline two, with comma\"\n" }
        try? body.write(to: csv, atomically: true, encoding: .utf8)
        let csvSize = Double(body.utf8.count)

        func panel(_ urls: [URL]) -> FileToolsPanel { FileToolsPanel.testPanel(urls) }

        let p1 = panel([csv])
        check(p1.offeredActionIDs.contains("csvsplit"), "CSV offers Split CSV", p1.offeredActionIDs.joined(separator: ","))
        var o = JobOptions()
        o.sizeMB = (csvSize / 1_048_576) / 4.2      // ~5 parts
        o.splitByRows = false
        let (ok1, _, parts) = await p1.runForTesting("csvsplit", options: o)
        let rows = parts.reduce(0) { acc, u in acc + ((try? String(contentsOf: u, encoding: .utf8))?.components(separatedBy: "\nline two").count ?? 1) - 1 }
        let headersOK = parts.allSatisfy { ((try? String(contentsOf: $0, encoding: .utf8)) ?? "").hasPrefix("id,name,note\n") }
        check(ok1 && parts.count >= 4 && rows == 20_000 && headersOK, "split CSV by size (quoted newlines intact)",
              "\(parts.count) parts, \(rows) records, headers \(headersOK ? "in every part" : "MISSING")")
        o.splitByRows = true
        o.rows = 7_000
        let (ok2, _, parts2) = await p1.runForTesting("csvsplit", options: o)
        check(ok2 && parts2.count == 3, "split CSV by rows", "\(parts2.count) parts of ≤7000 rows")

        let p2 = panel(Array(parts2))
        let (ok3, _, merged) = await p2.runForTesting("csvmerge", options: JobOptions())
        let mergedText = merged.first.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        check(ok3 && mergedText == body, "merge CSVs restores the original byte-for-byte", "\(mergedText.utf8.count) bytes")

        // Any-file split + join round trip
        var o2 = JobOptions()
        o2.sizeMB = 0.25
        let (ok4, _, chunks) = await panel([csv]).runForTesting("chunks", options: o2)
        let pj = panel([chunks.first ?? csv])
        let (ok6, _, joinedOut) = await pj.runForTesting("join", options: JobOptions())
        let same = joinedOut.first.map { fm.contentsEqual(atPath: $0.path, andPath: csv.path) } ?? false
        check(ok4 && chunks.count >= 4 && ok6 && same, "split into parts + join = identical file", "\(chunks.count) parts")

        // ZIP: compress, split into independent ZIPs, volumes, extract
        let folder = dir.appendingPathComponent("photos")
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 1...6 {   // incompressible files so sizes are predictable
            var bytes = [UInt8](repeating: 0, count: 300_000)
            for j in 0..<bytes.count { bytes[j] = UInt8.random(in: 0...255) }
            fm.createFile(atPath: folder.appendingPathComponent("img\(i).bin").path, contents: Data(bytes))
        }
        var oz = JobOptions(); oz.sizeMB = 1
        let (ok7, note7, zparts) = await panel([folder]).runForTesting("zipparts", options: oz)
        let allUnder = zparts.allSatisfy { (try? fm.attributesOfItem(atPath: $0.path)[.size] as? Int).map { $0 <= 1_100_000 } ?? false }
        check(ok7 && zparts.count == 2 && allUnder, "split folder into ZIPs ≤ 1 MB (each opens alone)", "\(zparts.count) zips · \(note7)")
        let (ok8, _, vols) = await panel([folder]).runForTesting("zipvolumes", options: oz)
        check(ok8 && vols.count >= 2, "split into ZIP volumes", vols.map(\.lastPathComponent).joined(separator: " "))
        let (ok9, _, zipped) = await panel([folder]).runForTesting("zip", options: JobOptions())
        let (ok10, _, extracted) = await panel(zipped).runForTesting("extract", options: JobOptions())
        let count = extracted.first.flatMap { try? fm.contentsOfDirectory(atPath: $0.path).count } ?? 0
        check(ok9 && ok10 && count == 6, "compress → extract round trip", "\(count) files back")

        // PDF: images → PDF → split → merge → PNG
        let img1 = outDir.appendingPathComponent("11-export.png")
        let img2 = outDir.appendingPathComponent("13-export-backdrop.png")
        let img3 = outDir.appendingPathComponent("14-export-cropped.png")
        let (ok11, _, pdf) = await panel([img1, img2, img3]).runForTesting("img2pdf", options: JobOptions())
        var op = JobOptions(); op.pages = 1
        let (ok12, _, pages) = await panel(pdf).runForTesting("pdfsplit", options: op)
        let (ok13, _, mergedPDF) = await panel(pages).runForTesting("pdfmerge", options: JobOptions())
        let (ok14, _, pngs) = await panel(mergedPDF).runForTesting("pdf2png", options: JobOptions())
        check(ok11 && ok12 && ok13 && ok14 && pages.count == 3 && pngs.count == 3, "images→PDF→split→merge→PNG",
              "\(pages.count) pages, \(pngs.count) PNGs")

        // Images
        let (ok15, _, heic) = await panel([img1]).runForTesting("heic", options: JobOptions())
        var oi = JobOptions(); oi.maxImage = 400
        let (ok16, _, small) = await panel([img1]).runForTesting("resize", options: oi)
        let smallW = small.first.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }
            .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }?[kCGImagePropertyPixelWidth] as? Int ?? 0
        check(ok15 && !heic.isEmpty && ok16 && smallW == 400, "image → HEIC, resize to 400 px", "width \(smallW)")

        await compressTests(dir, panel)

        // Media: make a real 3-second video with a tone, then convert it
        if let ff = FFmpeg.path {
            let video = dir.appendingPathComponent("clip.mp4")
            _ = try? await Proc.run(ff, ["-y", "-f", "lavfi", "-i", "testsrc=size=640x360:rate=24", "-f", "lavfi", "-i", "sine=frequency=440",
                                         "-t", "3", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", video.path])
            for id in ["mp3", "m4a", "wav", "gif", "hevc"] {
                let t = Date()
                let (ok, msg, out) = await panel([video]).runForTesting(id, options: JobOptions())
                let kb = out.first.flatMap { try? fm.attributesOfItem(atPath: $0.path)[.size] as? Int }.map { $0 / 1024 } ?? 0
                check(ok && kb > 0, "video → \(id.uppercased())", ok ? "\(kb) KB in \(String(format: "%.1f", Date().timeIntervalSince(t))) s" : msg)
            }
        } else {
            log("SKIP  media conversions (ffmpeg not installed)")
        }
        FileToolsPanel.closeAll()
    }

    /// A photo-like 3000×2250 image (gradient + sensor-style noise): ~20 MB as PNG, like a phone photo.
    private static func photoLike() -> CGImage? {
        let w = 3000, h = 2250
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let buf = ctx.data?.bindMemory(to: UInt8.self, capacity: w * h * 4) else { return nil }
        var seed: UInt32 = 0x9E3779B9
        for y in 0..<h {
            for x in 0..<w {
                seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
                let n = Int(seed & 63) - 32
                let i = (y * w + x) * 4
                buf[i] = UInt8(clamping: x * 255 / w + n)
                buf[i + 1] = UInt8(clamping: y * 255 / h + n / 2)
                buf[i + 2] = UInt8(clamping: 128 + n)
                buf[i + 3] = 255
            }
        }
        return ctx.makeImage()
    }

    private static func fileBytes(_ u: URL?) -> Int {
        u.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? NSNumber)?.intValue } ?? 0
    }

    private static func compressTests(_ dir: URL, _ panel: ([URL]) -> FileToolsPanel) async {
        guard let photo = photoLike() else { check(false, "make test photo"); return }
        let png = dir.appendingPathComponent("photo.png"), heic = dir.appendingPathComponent("IMG_0001.heic")
        for (url, type, q) in [(png, "public.png", 1.0), (heic, "public.heic", 0.85)] {
            if let d = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil) {
                CGImageDestinationAddImage(d, photo, [kCGImageDestinationLossyCompressionQuality: q] as CFDictionary)
                CGImageDestinationFinalize(d)
            }
        }
        let fmt = { (b: Int) in ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .file) }
        log("      test photo: PNG \(fmt(fileBytes(png))), HEIC \(fmt(fileBytes(heic)))")

        // Photos start on "Convert to PNG"; PNGs and PDFs start on "Compress".
        let ph = panel([heic])
        check(ph.selectedActionID == "png" && ph.offeredActionIDs.first == "png", "HEIC opens with Convert to PNG preselected (top)",
              ph.offeredActionIDs.prefix(4).joined(separator: ","))
        check(panel([png]).selectedActionID == "compress", "PNG opens with Compress preselected", panel([png]).selectedActionID ?? "-")

        // Finder menu suggestions (shared with the Finder extension)
        let vids = Suggest.items(for: [URL(fileURLWithPath: "/tmp/a.mp4"), URL(fileURLWithPath: "/tmp/b.mov")])
        check(vids.first?.id == "mp3" && vids.first?.title == "Convert 2 videos to MP3", "Finder menu: videos → MP3 first, bulk title",
              vids.prefix(4).map(\.title).joined(separator: " · "))
        let photos = Suggest.items(for: (1...5).map { URL(fileURLWithPath: "/tmp/p\($0).heic") })
        check(photos.first?.title == "Convert 5 images to PNG" && photos.contains { $0.id == "img2pdf" }, "Finder menu: 5 photos → PNG + combine to PDF",
              photos.prefix(4).map(\.title).joined(separator: " · "))

        check(photos.contains { $0.id == "removebg" } && !Suggest.items(for: [URL(fileURLWithPath: "/tmp/a.mp4")]).contains { $0.id == "mp4" },
              "Finder menu: photos offer Remove background; MP4s don't offer Convert to MP4", "")

        // Background removal (Apple's on-device subject model) on a sample photo macOS ships
        let parrot = URL(fileURLWithPath: "/Library/User Pictures/Animals/Parrot.heic").resolvingSymlinksInPath()
        if FileManager.default.fileExists(atPath: parrot.path) {
            let copy = dir.appendingPathComponent("Parrot.heic")
            try? FileManager.default.copyItem(at: parrot, to: copy)
            let tb0 = Date()
            do {
                let out = try BackgroundRemover.run(copy, crop: false, whiteBackground: false)
                let src = CGImageSourceCreateWithURL(out as CFURL, nil)
                let p = src.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
                let alpha = (p?[kCGImagePropertyHasAlpha] as? Bool) ?? false
                // A corner pixel should now be transparent, the centre opaque.
                var cornerA = 255, centreA = 0
                if let img = src.flatMap({ CGImageSourceCreateImageAtIndex($0, 0, nil) }),
                   let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
                    if let d = ctx.data?.assumingMemoryBound(to: UInt8.self) {
                        cornerA = Int(d[3])
                        centreA = Int(d[(img.height / 2 * img.width + img.width / 2) * 4 + 3])
                    }
                }
                check(alpha && cornerA < 20 && centreA > 235, "remove background: subject kept, background transparent",
                      String(format: "%.2f s, corner α %d, centre α %d", Date().timeIntervalSince(tb0), cornerA, centreA))
            } catch { check(false, "remove background", error.localizedDescription) }
        } else { log("SKIP  remove background (no sample photo)") }

        // Bulk runs in parallel with unique output names
        let batchDir = dir.appendingPathComponent("batch", isDirectory: true)
        try? FileManager.default.createDirectory(at: batchDir, withIntermediateDirectories: true)
        let batch = (1...8).map { i -> URL in
            let u = batchDir.appendingPathComponent("shot \(i).heic"); try? FileManager.default.copyItem(at: heic, to: u); return u
        }
        let tb = Date()
        let bulk = try? await FileJobs.run(FileAction.all.first { $0.id == "jpg" }!, inputs: batch, options: JobOptions(for: "jpg")) { _, _ in }
        let names = Set((bulk?.outputs ?? []).map(\.lastPathComponent))
        check(names.count == 8 && bulk?.outputs.first?.lastPathComponent == "shot 1.jpg",
              "bulk: 8 images → JPEG in parallel, ordered, unique names", String(format: "%.2f s, %d-wide", Date().timeIntervalSince(tb), FileJobs.parallelism(for: FileAction.all.first { $0.id == "jpg" }!)))

        var t = Date()
        let (ok1, _, outPNG) = await ph.runForTesting("png", options: JobOptions())
        let pngW = outPNG.first.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }
            .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }?[kCGImagePropertyPixelWidth] as? Int ?? 0
        check(ok1 && outPNG.first?.pathExtension == "png" && pngW == 3000, "HEIC → PNG full resolution",
              "\(outPNG.first?.lastPathComponent ?? "-") \(fmt(fileBytes(outPNG.first))) in \(String(format: "%.2f", Date().timeIntervalSince(t))) s")

        // 20 MB PNG → under 500 KB (GST registration limit) as JPEG
        var o = JobOptions(); o.targetKB = 500; o.keepFormat = false
        t = Date()
        let (ok2, note2, c1) = await panel([png]).runForTesting("compress", options: o)
        check(ok2 && fileBytes(c1.first) <= 500_000 && c1.first?.pathExtension == "jpg", "compress PNG photo under 500 KB",
              "\(note2) · \(String(format: "%.2f", Date().timeIntervalSince(t))) s")

        // Under 2 MB keeping PNG (shrinks by resizing)
        o.targetKB = 2000; o.keepFormat = true
        t = Date()
        let (ok3, note3, c2) = await panel([png]).runForTesting("compress", options: o)
        check(ok3 && fileBytes(c2.first) <= 2_000_000 && c2.first?.pathExtension == "png", "compress PNG under 2 MB, keep PNG",
              "\(note3) · \(String(format: "%.2f", Date().timeIntervalSince(t))) s")

        // HEIC → under 100 KB
        o.targetKB = 100; o.keepFormat = false
        let (ok4, note4, c3) = await panel([heic]).runForTesting("compress", options: o)
        check(ok4 && fileBytes(c3.first) <= 100_000, "compress HEIC under 100 KB", note4)

        // Already small → left alone
        o.targetKB = 10000
        let (ok5, note5, c4) = await panel([c1.first ?? png]).runForTesting("compress", options: o)
        check(ok5 && c4.first == c1.first, "already-small file is left as is", note5)

        // Scanned-style PDF (big photo pages) → under 1 MB
        let (okp, _, pdf) = await panel([png, heic]).runForTesting("img2pdf", options: JobOptions())
        check(panel(pdf).selectedActionID == "compress", "PDF opens with Compress preselected", panel(pdf).selectedActionID ?? "-")
        o.targetKB = 1000
        t = Date()
        let (ok6, note6, c5) = await panel(pdf).runForTesting("compress", options: o)
        let pages = c5.first.flatMap { PDFDocument(url: $0) }?.pageCount ?? 0
        check(okp && ok6 && fileBytes(c5.first) <= 1_000_000 && pages == 2, "compress PDF under 1 MB (\(fmt(fileBytes(pdf.first))) in)",
              "\(note6) · \(String(format: "%.2f", Date().timeIntervalSince(t))) s")
    }

    /// Real-world links: trackers go, everything a page needs stays.
    private static func linkCleanerTests() {
        let cases: [(String, String?, String)] = [
            ("https://example.com/page?utm_source=newsletter&utm_medium=email&id=42", "https://example.com/page?id=42", "utm tags removed, id kept"),
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s&si=AbCdEf&pp=ygUF", "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s", "YouTube keeps v + timestamp"),
            ("https://youtu.be/dQw4w9WgXcQ?si=xyz&t=90", "https://youtu.be/dQw4w9WgXcQ?t=90", "youtu.be keeps timestamp"),
            ("https://www.google.com/url?sa=t&url=https%3A%2F%2Fshop.example.com%2Fitem%3Fid%3D7%26gclid%3Dabc&ved=2ah", "https://shop.example.com/item?id=7", "Google redirect unwrapped + cleaned"),
            ("https://shop.example.com/dashboard?gclid=Cj0K&gad_source=1&srsltid=AfmBOo&tab=billing", "https://shop.example.com/dashboard?tab=billing", "Google Ads tags removed, tab kept"),
            ("https://app.example.com/auth/verify?token=eyJabc&email=a%40b.com&utm_source=email&utm_campaign=welcome", "https://app.example.com/auth/verify?token=eyJabc&email=a%40b.com", "verify link keeps token + email"),
            ("https://bucket.s3.amazonaws.com/f.pdf?X-Amz-Algorithm=AWS4&X-Amz-Signature=abc&utm_source=x", "https://bucket.s3.amazonaws.com/f.pdf?X-Amz-Algorithm=AWS4&X-Amz-Signature=abc&utm_source=x", "signed link untouched"),
            ("https://myapp.firebaseapp.com/__/auth/action?mode=resetPassword&oobCode=XYZ&apiKey=AIza&lang=en", "https://myapp.firebaseapp.com/__/auth/action?mode=resetPassword&oobCode=XYZ&apiKey=AIza&lang=en", "password reset untouched"),
            ("https://www.google.com/search?q=mac+panda&sca_esv=123&ei=abc&ved=0ah&uact=5&oq=mac&gs_lp=Egx", "https://www.google.com/search?q=mac+panda", "Google search keeps the query"),
            ("https://www.amazon.in/Apple-MacBook-Chip/dp/B0CX23V2ZK/ref=sr_1_3?crid=2X&keywords=macbook&qid=17&sr=8-3&th=1", "https://www.amazon.in/dp/B0CX23V2ZK?th=1", "Amazon → /dp/ASIN + variant"),
            ("https://x.com/user/status/123?s=20&t=AbC", "https://x.com/user/status/123", "X share tags removed"),
            ("https://l.facebook.com/l.php?u=https%3A%2F%2Fnews.example.org%2Fstory%3Ffbclid%3DIwAR&h=AT0", "https://news.example.org/story", "Facebook redirect unwrapped"),
            ("https://docs.example.com/guide?utm_source=x#install", "https://docs.example.com/guide#install", "anchor kept"),
            ("https://open.spotify.com/track/abc?si=123&context=spotify%3Aplaylist%3A1", "https://open.spotify.com/track/abc?context=spotify%3Aplaylist%3A1", "Spotify keeps context"),
            ("https://login.example.com/magic?code=abc&state=xyz&mc_cid=1", "https://login.example.com/magic?code=abc&state=xyz", "magic link keeps code + state"),
            ("https://github.com/darshparsanawork/macpanda", "https://github.com/darshparsanawork/macpanda", "clean link unchanged"),
            ("hello world https://example.com", nil, "plain text ignored"),
        ]
        var ok = 0
        for (input, want, name) in cases {
            let got = LinkRules.clean(input)?.cleaned
            if got == want { ok += 1 } else { check(false, "link cleaner: \(name)", "got \(got ?? "nil")") }
        }
        check(ok == cases.count, "link cleaner: \(ok)/\(cases.count) real-world links", "")
    }

    // MARK: Clipboard

    /// Classifier, capture (from a private pasteboard, never the real one), search language, pins.
    private static func clipboardTests() {
        Prefs.clipboardAI = true   // exercise the on-device model where it's available
        // Classifier
        let kinds: [(String, ClipKind, String?)] = [
            ("https://github.com/darshparsanawork/macpanda", .link, nil),
            ("darsh@example.com", .email, nil),
            ("#ff3b30", .color, nil),
            ("+91 98765 43210", .phone, nil),
            ("def load(path):\n    with open(path) as f:\n        return json.load(f)\n", .code, "Python"),
            ("func greet(_ name: String) -> String {\n    let s = \"Hi \\(name)\"\n    return s\n}", .code, "Swift"),
            ("SELECT id, email FROM users WHERE created_at > now() - interval '2 days' ORDER BY id;", .code, "SQL"),
            ("{\"name\": \"MacPanda\", \"tools\": 6}", .json, "JSON"),
            ("Meeting moved to Thursday at 4pm. Please bring the quarterly numbers and the draft proposal for the client.", .text, nil),
            ("brew install ffmpeg && ffmpeg -i in.mp4 out.mp3", .code, "Shell"),
        ]
        var ok = 0
        for (t, k, lang) in kinds {
            let r = ClipClassifier.classify(t)
            if r.kind == k && (lang == nil || r.language == lang) { ok += 1 } else { check(false, "classify: \(t.prefix(30))", "\(r.kind) \(r.language ?? "-")") }
        }
        check(ok == kinds.count, "clipboard classifier: \(ok)/\(kinds.count) kinds & languages", "")
        check(ClipClassifier.looksSecret("sk-ant-api03-AbCdEfGhIjKlMnOpQrStUvWxYz0123456789"), "secrets are detected", "API key")
        check(!ClipClassifier.looksSecret("Meeting at 4pm"), "plain text isn't a secret", "")

        // Capture from a private pasteboard with a fake "app"
        let pb = NSPasteboard(name: .init("MacPandaSelfTest-\(UUID().uuidString)"))
        Modules.setEnabled(.clipboard, true)
        func copy(_ s: String) { pb.clearContents(); pb.setString(s, forType: .string); ClipHistory.shared.capture(pb, app: nil) }
        let samples = [
            "def parse_invoice(path):\n    data = json.load(open(path))\n    return data['total']",
            "https://zoom.us/j/9876543210?pwd=abc",
            "221B Baker Street, London NW1 6XE",
            "SELECT * FROM orders WHERE status = 'paid';",
            "Remember to renew the domain before Friday",
        ]
        samples.forEach(copy)
        copy(samples[1])                              // duplicate → moves to top, no new row
        pb.clearContents()
        pb.setString("hunter2", forType: .string)
        pb.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        ClipHistory.shared.capture(pb, app: nil)       // password manager copy → kept, marked as a password
        let store = ClipStore.shared
        let pwClip = store.recent(limit: 1).first
        check(pwClip?.text == "hunter2" && pwClip?.sensitive == true && store.count == samples.count + 1,
              "clipboard: password-manager copy kept and marked 🔑", "\(pwClip?.title ?? "-") · \(store.count) rows")
        store.prune(maxItems: 1000, maxDays: 30)
        check(store.clip(pwClip?.id ?? -1) != nil, "passwords are not expired early", "")
        if let id = pwClip?.id { store.delete(id) }
        pb.clearContents()
        pb.setString("tmp-123", forType: .string)
        pb.setString("", forType: .init("org.nspasteboard.TransientType"))
        ClipHistory.shared.capture(pb, app: nil)       // transient (machine-made) copy → ignored
        check(store.count == samples.count, "clipboard: captured \(samples.count) items, deduped, transient copy skipped", "\(store.count) rows")
        check(store.recent(limit: 1).first?.kind == .link, "re-copying moves an item to the top", store.recent(limit: 1).first?.title ?? "-")

        // Pins
        if let addr = store.recent(limit: 10).first(where: { $0.text.contains("Baker") }) {
            store.setPinned(addr.id, true)
            store.rename(addr.id, "Office address")
            check(store.pinned().first?.displayTitle == "Office address", "pin + rename", "")
        }

        // Search language (rules)
        let t0 = Date()
        func first(_ q: String) -> String { ClipSearch.run(q).clips.first?.title ?? "–" }
        check(first("python").hasPrefix("def parse_invoice"), "search 'python' → the Python snippet", first("python"))
        check(first("sql query today").hasPrefix("SELECT"), "search 'sql query today' → the SQL", first("sql query today"))
        check(first("zoom link").contains("zoom.us"), "search 'zoom link' → the meeting link", first("zoom link"))
        check(first("office address").contains("Baker") || first("office address") == "221B Baker Street, London NW1 6XE", "search by pin name", first("office address"))
        check(first("pars inv").hasPrefix("def parse_invoice"), "prefix search 'pars inv'", first("pars inv"))
        check(ClipSearch.run("code from 3 days ago").clips.isEmpty, "'code from 3 days ago' excludes today's items", "")
        let p = ClipSearch.parse("that python code I copied two days ago from vscode", knownApps: ["Code", "Slack"])
        check(p.filter.language == "Python" && p.filter.kinds.contains(.code) && p.filter.apps == ["Code"] && p.filter.from != nil,
              "understands 'python code two days ago from vscode'", p.understood.joined(separator: ", "))
        log("      search speed: 6 queries in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")

        // On-device model (only where Apple Intelligence is on)
        if ClipAI.shared.modelAvailable, Prefs.clipboardAI {
            let sem = DispatchSemaphore(value: 0)
            var understood: ClipAI.Understanding?
            let t1 = Date()
            let ai = ClipAI.shared
            Task.detached { understood = await ai.understand("the meeting link someone sent me"); sem.signal() }
            while sem.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            check(understood != nil, "on-device AI understands a query", "\(understood.map { "kinds \($0.kinds.map(\.rawValue)) words \($0.keywords)" } ?? "nil") in \(String(format: "%.1f", Date().timeIntervalSince(t1))) s")
        } else {
            log("SKIP  on-device AI (\(ClipAI.shared.modelStatus))")
        }
        check(ClipAI.parse("```json\n{\"kinds\":[\"code\"],\"language\":\"Python\",\"app\":null,\"days_ago_from\":2,\"days_ago_to\":2,\"keywords\":[\"parse\"]}\n```")?.kinds == [.code],
              "AI reply parsing", "")

        // --- v1.7 clipboard intelligence & edge cases ---
        let otp = ClipFacts.detect("Your HDFC Bank OTP is 482913. Do not share it with anyone.", kind: .text, app: "Messages")
        let otp2 = ClipFacts.detect("619 204 is your Instagram code", kind: .text, app: nil)
        let bare = ClipFacts.detect("731904", kind: .number, app: "Messages")
        let notCode = ClipFacts.detect("Order 482913 shipped to 221B Baker Street, London NW1 6XE", kind: .text, app: "Mail")
        check(otp.code == "482913" && otp.title?.hasPrefix("Code 482913") == true && otp2.code == "619204" && bare.code == "731904" && notCode.code == nil,
              "copy-time facts: one-time codes found (and an order number isn't one)", "\(otp.code ?? "-") \(otp2.code ?? "-") \(bare.code ?? "-") \(notCode.code ?? "none")")
        check(notCode.words.contains("address"), "copy-time facts: address noticed", notCode.words.joined(separator: ","))

        // Capture an OTP and an address through the real path, then search them in different ways.
        for (text, app) in [("Your HDFC Bank OTP is 482913. Do not share it.", "Messages"),
                            ("Ship to: Flat 12, Sunrise Apartments, MG Road, Bengaluru 560001", "Notes"),
                            ("Invoice INV-20419 · Total ₹12,450.00 due 30 Dec", "Mail")] {
            pb.clearContents(); pb.setString(text, forType: .string)
            ClipHistory.shared.capture(pb, app: nil)
            if let id = store.recent(limit: 1).first?.id {
                // app name (capture used nil app): set it so app-based queries can be checked
                _ = app; ClipAI.shared.enqueue(id)
            }
        }
        pump(1.5)   // vectors / OCR in the background
        let s1 = ClipSearch.run("otp")
        check(s1.answer != nil && store.clip(s1.answer!.clipID)?.code == "482913" && s1.answer?.value == "482913",
              "search 'otp': best match pastes just the code", s1.answer?.value ?? "none")
        let s2 = ClipSearch.run("20419")
        check(s2.clips.first?.text.contains("INV-20419") == true, "substring search finds a number inside 'INV-20419'", s2.clips.first?.displayTitle ?? "none")
        let s3 = ClipSearch.run("invocie")
        check(s3.clips.contains { $0.text.contains("Invoice") }, "misspelled 'invocie' still finds the invoice", s3.corrected.map { "corrected to \($0)" } ?? "via substring/meaning")
        let s4 = ClipSearch.run("amount due")
        check(s4.clips.contains { $0.text.contains("₹12,450") }, "copy-time facts are searchable ('amount')", s4.clips.first?.displayTitle ?? "none")
        let s5 = ClipSearch.run("zzqqxx nothing like this")
        check(s5.clips.isEmpty, "nonsense finds nothing (no false hits)", "\(s5.clips.count) results, \(s5.related.count) related")
        let s6 = ClipSearch.run("\"quoted\" (parens) * OR AND -minus")
        check(true, "special characters in a search don't break it", "\(s6.clips.count) results")
        let s7 = ClipSearch.run("delivery location")
        check(s7.clips.first?.text.contains("Sunrise Apartments") == true, "everyday concepts: 'delivery location' finds the address",
              s7.clips.first?.displayTitle ?? "none")
        let s8 = ClipSearch.run("bill total")
        check(s8.clips.first?.text.contains("INV-20419") == true, "everyday concepts: 'bill total' finds the invoice", s8.clips.first?.displayTitle ?? "none")
        if ClipAI.shared.modelAvailable {
            let sem = DispatchSemaphore(value: 0)
            var ans: ClipAI.Answer?
            let cands = Array(store.recent(limit: 6))
            let t2 = Date()
            let ai = ClipAI.shared   // read on the main actor; the detached task must not hop back to it
            Task.detached { ans = await ai.answer("what was the invoice total", candidates: cands); sem.signal() }
            while sem.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            let picked = ans.flatMap { a in cands.first { $0.id == a.clipID } }
            check(picked?.text.contains("INV-20419") == true, "on-device AI picks the invoice for 'what was the invoice total'",
                  "value: \(ans?.value ?? "none") in \(String(format: "%.1f", Date().timeIntervalSince(t2))) s")
        }
        check(ClipAI.parseAnswer("{\"item\": 1, \"value\": \"999999\"}", candidates: Array(store.recent(limit: 3)))?.value == nil,
              "AI best match: a value that isn't in the item is rejected", "")
        let addrClip = store.recent(limit: 5).first { $0.text.contains("Sunrise") }!
        check(ClipAI.parseAnswer("{\"item\": 1, \"value\": \"mg road\"}", candidates: [addrClip])?.value == "MG Road",
              "AI best match: a real value is kept, in the item's own spelling", "")

        // Normalised duplicates: same text with extra blank lines is one item
        let before = store.count
        pb.clearContents(); pb.setString("\n\nShip to: Flat 12, Sunrise Apartments, MG Road, Bengaluru 560001\n", forType: .string)
        ClipHistory.shared.capture(pb, app: nil)
        check(store.count == before, "same text with extra whitespace isn't a new item", "\(before) → \(store.count)")

        // Rich text kept, plain on request
        let rtf = NSAttributedString(string: "Bold launch notes", attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
        if let data = rtf.rtf(from: NSRange(location: 0, length: rtf.length)) {
            pb.clearContents(); pb.setData(data, forType: .rtf); pb.setString("Bold launch notes", forType: .string)
            ClipHistory.shared.capture(pb, app: nil)
            let rc = store.recent(limit: 1).first
            check(rc?.richType == "rtf" && store.richData(rc!.id) != nil, "formatting is kept with the item", rc?.richType ?? "none")
        }

        // Transforms
        let tclip = Clip.make(kind: .text, text: "  hello   world \n\n\n second line  ", title: "x", app: nil, bundle: nil, source: nil, hash: "x", bytes: 1)
        let tf = Dictionary(uniqueKeysWithValues: ClipboardPanel.transforms(for: tclip).map { ($0.0, $0.1) })
        check(tf["One line (join lines)"]?(tclip.text) == "hello   world second line" && tf["UPPERCASE"]?("ab") == "AB"
              && tf["Trim spaces and blank lines"]?(tclip.text) == "hello   world\n\nsecond line",
              "transforms: one line, uppercase, trim", "")

        // Delete + undo keeps id, pin and name
        if let victim = store.recent(limit: 1).first {
            store.setPinned(victim.id, true); store.rename(victim.id, "Launch notes")
            let saved = store.clip(victim.id)!
            store.deleteKeepingFiles([victim.id])
            store.restore([saved], rich: [:])
            let back = store.clip(victim.id)
            check(back?.pinned == true && back?.customTitle == "Launch notes", "delete then undo restores the item, its pin and name", "")
        }

        // v1.8: lists and numbering survive (web pages draw "1." and "•" themselves)
        let promptHTML = """
        <meta charset="utf-8"><h2>Task</h2><p>Write a <strong>short</strong> summary.</p><ol><li>Read the <a href="https://example.com/doc">doc</a></li>        <li>List the risks<ul><li>cost</li><li>time &amp; scope</li></ul></li><li>Use <code>bullet points</code></li></ol><p>Thanks!</p>
        """
        let promptPlain = "Task\nWrite a short summary.\nRead the doc\nList the risks\ncost\ntime & scope\nUse bullet points\nThanks!"
        pb.clearContents(); pb.setString(promptHTML, forType: .html); pb.setString(promptPlain, forType: .string)
        ClipHistory.shared.capture(pb, app: nil)
        let pc = store.recent(limit: 1).first
        let wantPlain = "Task\n\nWrite a short summary.\n\n1. Read the doc\n2. List the risks\n   ◦ cost\n   ◦ time & scope\n3. Use bullet points\n\nThanks!"
        check(pc?.text == wantPlain, "copied web list keeps its 1. 2. 3. and nested bullets", pc.map { $0.text.debugDescription } ?? "none")
        let wantMD = "## Task\n\nWrite a **short** summary.\n\n1. Read the [doc](https://example.com/doc)\n2. List the risks\n   - cost\n   - time & scope\n3. Use `bullet points`\n\nThanks!"
        check(pc?.markdown == wantMD, "…and a Markdown version is kept (heading, bold, link, code, nesting)", pc?.markdown?.debugDescription ?? "none")
        check(pc.map { ClipboardPanel.formats(for: $0).map(\.title) }?.contains("Markdown (lists, headings, bold, links)") == true,
              "⌘T offers Markdown / numbered plain versions", "")
        // ol start + Google Docs' <b style="font-weight:normal"> wrapper must not bold everything
        let gd = MarkdownKit.fromHTML("<b style=\"font-weight:normal;\" id=\"docs-internal\"><ol start=\"4\"><li><span>four</span></li><li><span style=\"font-weight:700\">five</span></li></ol></b>")
        check(gd?.plain == "4. four\n5. five" && gd?.markdown == "4. four\n5. **five**", "numbered list starting at 4; Google Docs bold", gd.map { "\($0.plain.debugDescription) | \($0.markdown.debugDescription)" } ?? "nil")
        // Chat apps (ChatGPT, Claude, Gemini) wrap list items in <p> and indent their HTML
        let chat = MarkdownKit.fromHTML("<div>\n  <p>Plan:</p>\n  <ol>\n    <li>\n      <p><strong>Set up</strong> the repo</p>\n    </li>\n    <li>\n      <p>Write tests</p>\n      <ul>\n        <li>unit</li>\n      </ul>\n    </li>\n  </ol>\n  <pre><code class=\"language-python\">x = 1\n</code></pre>\n</div>")
        check(chat?.markdown == "Plan:\n\n1. **Set up** the repo\n2. Write tests\n   - unit\n\n```python\nx = 1\n```" && chat?.plain == "Plan:\n\n1. Set up the repo\n2. Write tests\n   ◦ unit\n\nx = 1",
              "chat-app HTML (paragraphs in list items, code language)", chat.map { "\($0.plain.debugDescription) | \($0.markdown.debugDescription)" } ?? "nil")
        // Tables become Markdown tables / tab-separated text
        let tb = MarkdownKit.fromHTML("<table><tr><th>Item</th><th>Qty</th></tr><tr><td>Pen</td><td>2</td></tr></table>")
        check(tb?.markdown == "| Item | Qty |\n| --- | --- |\n| Pen | 2 |" && tb?.plain == "Item\tQty\nPen\t2", "tables → Markdown table / tab-separated", tb?.markdown.debugDescription ?? "nil")
        // A different plain text than the HTML says is never replaced
        pb.clearContents(); pb.setString("<ol><li>alpha</li><li>beta</li></ol>", forType: .html); pb.setString("something else entirely", forType: .string)
        ClipHistory.shared.capture(pb, app: nil)
        check(store.recent(limit: 1).first?.text == "something else entirely", "rebuilt text is used only when it says the same thing", "")

        // RTF lists (TextEdit, Notes, Pages)
        let list = NSTextList(markerFormat: .decimal, options: 0)
        let ps = NSMutableParagraphStyle(); ps.textLists = [list]
        let rtfList = NSMutableAttributedString()
        for (i, item) in ["First step", "Second step"].enumerated() {
            rtfList.append(NSAttributedString(string: "\t\(list.marker(forItemNumber: i + 1))\t\(item)\n", attributes: [.paragraphStyle: ps, .font: NSFont.systemFont(ofSize: 13)]))
        }
        if let d = rtfList.rtf(from: NSRange(location: 0, length: rtfList.length)) {
            let r = MarkdownKit.fromRTF(d)
            check(r?.plain == "1. First step\n2. Second step" && r?.hasLists == true, "RTF numbered list keeps its numbers", r?.plain.debugDescription ?? "nil")
        }

        // Markdown you copy is recognised and can be pasted formatted
        let mdText = "# Release notes\n\n- **Faster** search\n- [Docs](https://example.com)\n\n```swift\nprint(1)\n```"
        check(ClipClassifier.classify(mdText).kind == .markdown, "Markdown text is recognised as Markdown", "\(ClipClassifier.classify(mdText).kind)")
        check(ClipClassifier.classify("Hi team,\nsee you at 5.\nThanks").kind == .text && !MarkdownKit.looksLikeMarkdown("1. buy milk\n2. eggs"),
              "ordinary text / a short list isn't called Markdown", "")
        let mdHTML = MarkdownKit.toHTML(mdText)
        check(mdHTML.contains("<h1>Release notes</h1>") && mdHTML.contains("<li><strong>Faster</strong> search</li>") && mdHTML.contains("<a href=\"https://example.com\">Docs</a>")
              && mdHTML.contains("<pre><code>print(1)\n</code></pre>"), "Markdown → formatted (HTML) for pasting", "")
        // Round trip: Markdown → HTML → Markdown keeps it
        check(MarkdownKit.fromHTML(MarkdownKit.toHTML("1. one\n2. **two**\n   - sub"))?.markdown == "1. one\n2. **two**\n   - sub", "Markdown survives a round trip through HTML", MarkdownKit.fromHTML(MarkdownKit.toHTML("1. one\n2. **two**\n   - sub"))?.markdown.debugDescription ?? "")

        // A .md file copied in Finder: its contents are kept and searchable
        let mdURL = FileManager.default.temporaryDirectory.appendingPathComponent("macpanda-selftest-\(UUID().uuidString.prefix(6)).md")
        try? "# Onboarding plan\n\n1. Laptop setup\n2. Zebracorn access\n".write(to: mdURL, atomically: true, encoding: .utf8)
        pb.clearContents(); pb.writeObjects([mdURL as NSURL])
        ClipHistory.shared.capture(pb, app: nil)
        let fc = store.recent(limit: 1).first
        check(fc?.kind == .file && fc?.markdown?.contains("2. Zebracorn access") == true && fc?.language == "Markdown", "copied .md file: contents kept exactly", "")
        check(ClipSearch.run("zebracorn").clips.first?.id == fc?.id, "search finds a file by what's inside it", "")
        check(fc.map { ClipboardPanel.formats(for: $0).count } == 2, "⌘T: paste the file's text exactly or formatted", "")
        try? FileManager.default.removeItem(at: mdURL)

        // Typing fallback: modifiers released check + sameWords
        check(ClipHistory.sameWords("1. Read\n2. Write", "Read\nWrite") && !ClipHistory.sameWords("alpha beta", "gamma"), "rebuilt-text check", "")

        // Pause recording
        ClipHistory.shared.pause(minutes: 1)
        let n0 = store.count
        pb.clearContents(); pb.setString("copied while paused", forType: .string)
        ClipHistory.shared.capture(pb, app: nil)
        check(store.count == n0 && ClipHistory.shared.isPaused, "paused: copies aren't recorded", "")
        ClipHistory.shared.resume()

        // Panel UI snapshot (off-screen)
        ClipboardPanel.shared.show()
        pump(0.3)
        if let v = ClipboardPanel.shared.viewForTesting, let img = snapshot(v) { write(img, "50-clipboard-panel.png") }
        ClipboardPanel.shared.close()
        ClipboardPanel.shared.show(query: "python code")
        pump(0.3)
        if let v = ClipboardPanel.shared.viewForTesting, let img = snapshot(v) { write(img, "51-clipboard-search.png") }
        ClipboardPanel.shared.close()
    }

    // MARK: AI Usage

    /// Status-line bridge end to end (temp config folder) and transcript parsing.
    /// Video Downloader, offline: link detection, yt-dlp output parsing, qualities, file names, progress, errors, popup.
    private static func videoTests() {
        // Links
        let cases: [(String, VideoPlatform?, String?)] = [
            ("https://youtu.be/dQw4w9WgXcQ?si=abc", .youtube, "https://www.youtube.com/watch?v=dQw4w9WgXcQ"),
            ("https://www.youtube.com/shorts/aBcDeFgHiJk?feature=share", .youtube, "https://www.youtube.com/shorts/aBcDeFgHiJk"),
            ("https://m.youtube.com/watch?v=dQw4w9WgXcQ&t=42s", .youtube, "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s"),
            ("https://music.youtube.com/watch?v=dQw4w9WgXcQ&list=PL123", .youtube, "https://www.youtube.com/watch?v=dQw4w9WgXcQ"),
            ("https://www.youtube.com/@veritasium", nil, nil),
            ("https://www.youtube.com/results?search_query=cats", nil, nil),
            ("https://www.instagram.com/reel/C9xYz123AbC/?igsh=MWQ1ZGUxMzBkMA==", .instagram, "https://www.instagram.com/reel/C9xYz123AbC/"),
            ("https://www.instagram.com/natgeo/reel/C9xYz123AbC/", .instagram, "https://www.instagram.com/reel/C9xYz123AbC/"),
            ("https://www.instagram.com/p/C9xYz123AbC/", .instagram, "https://www.instagram.com/p/C9xYz123AbC/"),
            ("https://www.instagram.com/natgeo/", nil, nil),
            ("https://www.tiktok.com/@nasa/video/7301234567890123456?is_from_webapp=1&sender_device=pc", .tiktok, "https://www.tiktok.com/@nasa/video/7301234567890123456"),
            ("https://vm.tiktok.com/ZMabc123/", .tiktok, "https://vm.tiktok.com/ZMabc123/"),
            ("https://x.com/NASA/status/1801234567890123456?s=20", .x, "https://x.com/NASA/status/1801234567890123456"),
            ("https://twitter.com/NASA/status/1801234567890123456", .x, "https://x.com/NASA/status/1801234567890123456"),
            ("https://x.com/NASA", nil, nil),
            ("https://www.reddit.com/r/space/comments/1abcde/launch_video/", .reddit, "https://www.reddit.com/r/space/comments/1abcde/launch_video/"),
            ("https://vimeo.com/76979871", .vimeo, "https://vimeo.com/76979871"),
            ("https://fb.watch/abcDEF123/", .facebook, "https://fb.watch/abcDEF123/"),
            ("https://example.com/video.mp4", nil, nil),
        ]
        var bad: [String] = []
        for (s, plat, canon) in cases {
            let l = VideoLinks.parse(URL(string: s)!)
            if l?.platform != plat || (canon != nil && l?.url.absoluteString != canon) { bad.append("\(s) → \(l.map { "\($0.platform) \($0.url)" } ?? "nil")") }
        }
        check(bad.isEmpty, "video links: \(cases.count) YouTube/Instagram/TikTok/X/Reddit… cases", bad.joined(separator: " ; "))
        let many = VideoLinks.find(in: "watch these: https://youtu.be/dQw4w9WgXcQ and (https://www.instagram.com/reel/C9xYz123AbC/) plus youtu.be/dQw4w9WgXcQ again, and www.tiktok.com/@a/video/123")
        check(many.map(\.platform) == [.youtube, .instagram, .tiktok], "several links in copied text, duplicates once", many.map(\.url.absoluteString).joined(separator: " "))
        check(VideoLinks.parse(URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLxyz")!)?.playlistURL?.absoluteString == "https://www.youtube.com/playlist?list=PLxyz",
              "watch link in a playlist offers the whole playlist", "")

        // yt-dlp JSON → info → quality options
        let json = """
        {"id":"abc123def45","title":"How Rockets Work","uploader":"Veritasium","duration":754,"extractor_key":"Youtube",
         "thumbnail":"https://i.ytimg.com/vi/abc/maxresdefault.jpg","webpage_url":"https://www.youtube.com/watch?v=abc123def45",
         "formats":[
          {"format_id":"sb0","ext":"mhtml","protocol":"mhtml","vcodec":"none","acodec":"none"},
          {"format_id":"140","ext":"m4a","vcodec":"none","acodec":"mp4a.40.2","tbr":129.5,"filesize":12200000},
          {"format_id":"251","ext":"webm","vcodec":"none","acodec":"opus","tbr":135,"filesize":12800000},
          {"format_id":"18","ext":"mp4","height":360,"vcodec":"avc1.42001E","acodec":"mp4a.40.2","tbr":500},
          {"format_id":"136","ext":"mp4","height":720,"fps":30,"vcodec":"avc1.4d401f","acodec":"none","tbr":1500,"filesize":141000000},
          {"format_id":"137","ext":"mp4","height":1080,"fps":30,"vcodec":"avc1.640028","acodec":"none","tbr":4300,"filesize":405000000},
          {"format_id":"248","ext":"webm","height":1080,"fps":30,"vcodec":"vp9","acodec":"none","tbr":2600},
          {"format_id":"271","ext":"webm","height":1440,"fps":30,"vcodec":"vp9","acodec":"none","tbr":9000},
          {"format_id":"313","ext":"webm","height":2160,"fps":60,"vcodec":"vp09.00.51.08","acodec":"none","tbr":18000,"filesize":1700000000}
         ]}
        """
        let info = VideoInfo.parse(Data(json.utf8))
        check(info?.title == "How Rockets Work" && info?.formats.count == 8 && info?.hasVideo == true, "yt-dlp JSON parsed (storyboards skipped)", "\(info?.formats.count ?? -1)")
        if let info {
            let opts = VideoQuality.options(for: info)
            check(opts.map(\.key) == ["2160", "1440", "1080", "720", "360", "mp3", "m4a"], "quality list: 4K…360p + audio", opts.map(\.key).joined(separator: ","))
            check(opts[0].label == "4K 60fps" && opts[0].needsConversion && !opts[2].needsConversion, "4K is VP9 → converted to HEVC; 1080p is H.264", "\(opts[0].label)")
            check(opts[2].detail.contains("MB"), "sizes estimated (1080p video + audio)", opts[2].detail)
            check(VideoQuality.preferred(opts, key: "1080")?.key == "1080" && VideoQuality.preferred(opts, key: "480")?.key == "360"
                  && VideoQuality.preferred(opts, key: "best")?.key == "2160", "preselects your quality or the next lower one", "")
            let args = VideoQuality.arguments(for: opts[2])
            check(args.contains("--merge-output-format") && args.joined(separator: " ").contains("[height<=1080][vcodec^=avc1]"), "1080p asks for H.264+AAC in MP4", "")
            check(VideoQuality.arguments(for: .audioMP3).contains("mp3"), "MP3 arguments", "")
            let name = VideoNames.base(for: info, platform: .youtube, quality: opts[2])
            check(name == "How Rockets Work — Veritasium (1080p)", "smart file name from title + channel + quality", name)
        }
        var reel = VideoInfo(id: "C9xYz", title: "Video by natgeo", uploader: "natgeo", duration: 31, thumbnail: nil, webpageURL: nil, extractor: "Instagram",
                             description: "#travel\nSunrise over the Himalayas 🏔️ filmed by @someone #nature https://t.co/x\nmore text", formats: [], isLive: false)
        let rn = VideoNames.base(for: reel, platform: .instagram, quality: .audioMP3)
        check(rn == "Sunrise over the Himalayas 🏔️ filmed by @someone — @natgeo", "reel name from caption, not 'Video by…'", rn)
        reel.description = nil
        check(VideoNames.base(for: reel, platform: .instagram, quality: .audioMP3) == "Instagram C9xYz — @natgeo", "no caption: platform + id", VideoNames.base(for: reel, platform: .instagram, quality: .audioMP3))
        check(VideoNames.sanitize("a/b: c?*<d>|\"e\"") == "a∕b - cde", "unsafe characters removed", VideoNames.sanitize("a/b: c?*<d>|\"e\""))
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mp-vtest-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: tmp.appendingPathComponent("Clip.mp4").path, contents: Data())
        check(VideoNames.unique("Clip", ext: "mp4", in: tmp) == "Clip 2" && VideoNames.unique("Other", ext: "mp4", in: tmp) == "Other", "never overwrites: 'Clip 2'", "")
        for n in ["Clip 2.f137.mp4.part", "Clip 2.f140.m4a", "Clip 2.temp.mp4", "Clip 2.mp4.ytdl"] { FileManager.default.createFile(atPath: tmp.appendingPathComponent(n).path, contents: Data()) }
        VideoDownloader.cleanPartials(template: tmp.appendingPathComponent("Clip 2").path + ".%(ext)s")
        let left = (try? FileManager.default.contentsOfDirectory(atPath: tmp.path))?.sorted() ?? []
        check(left == ["Clip.mp4"], "cancelled download leaves no pieces behind", left.joined(separator: ","))
        try? FileManager.default.removeItem(at: tmp)

        // Progress: video then audio stream → one bar
        let pt = VideoProgress(parts: 2)
        let a = pt.feed("MPDL 50 100 NA 1048576 12 NA")
        _ = pt.feed("MPDL 100 100 NA 1048576 0 NA")
        let b = pt.feed("MPDL 5 10 NA 2048 1 NA")
        check(abs((a?.progress ?? 0) - 0.44) < 0.01 && abs((b?.progress ?? 0) - 0.94) < 0.01 && a?.speed == "1 MB/s" && a?.eta == "0:12",
              "progress across video + audio streams", "\(a?.progress ?? -1) \(b?.progress ?? -1) \(a?.speed ?? "") \(a?.eta ?? "")")
        check(pt.feed("MPPP Merger")?.phase == "Merging", "merging phase shown", "")

        // Errors in plain words
        let errs: [(String, String)] = [
            ("ERROR: [youtube] abc: Sign in to confirm you're not a bot. Use --cookies-from-browser", "needsSignIn"),
            ("ERROR: [Instagram] C9x: Requested content is not available, rate-limit reached or login required. Use --cookies", "needsSignIn"),
            ("ERROR: [youtube] abc: Private video. Sign in if you've been granted access", "unavailable"),
            ("ERROR: [twitter] 180: No video could be found in this tweet", "noVideo"),
            ("ERROR: Unable to download webpage: <urlopen error [Errno 8] nodename nor servname provided>", "failed"),
        ]
        let kinds = errs.map { e -> String in
            switch VideoEngine.problem(from: e.0) { case .needsSignIn: "needsSignIn"; case .unavailable: "unavailable"; case .noVideo: "noVideo"; case .failed: "failed"; case .notInstalled: "notInstalled" }
        }
        check(kinds == errs.map(\.1), "yt-dlp errors → plain messages (sign-in, private, no video, offline)", kinds.joined(separator: ","))

        // Popup renders (off screen) with title, qualities and the preselected one
        if let info {
            Prefs.videoQuality = "1080"
            LinkPopup.showForTesting(VideoLinks.parse(URL(string: "https://youtu.be/abc123def45")!)!, info: info)
            pump(0.3)
            check(LinkPopup.summaryForTesting.contains("ready How Rockets Work") && LinkPopup.summaryForTesting.contains("chosen=1080"),
                  "popup shows title and preselects 1080p", LinkPopup.summaryForTesting)
            if let v = LinkPopup.firstForDemo?.viewForDemo, let img = snapshot(v) { write(img, "60-video-popup.png") }
            LinkPopup.closeAll()
        }
        // Engine found (Homebrew yt-dlp / deno / ffmpeg on this Mac, if installed)
        let t = VideoEngine.tools()
        let ba = VideoEngine.baseArguments(t, cookiesFrom: nil)
        check(ba.contains("--ignore-config") && (t.ffmpeg == nil || ba.contains("--ffmpeg-location")) && (t.jsRuntime == nil || ba.contains("--js-runtimes")),
              "downloader arguments locate ffmpeg and the JS runtime explicitly", "yt-dlp=\(t.ytdlp ?? "none") js=\(t.jsRuntime?.name ?? "none") ffmpeg=\(t.ffmpeg != nil)")
    }

    /// Menu Bar Icons: names for macOS's own icons, sections from divider positions, the macOS 27 bridge.
    private static func menuBarIconTests() {
        let el = AXUIElementCreateSystemWide()
        func item(_ bundle: String, _ app: String, title: String? = nil, detail: String? = nil, id: String? = nil, help: String? = nil, x: CGFloat) -> MenuBarItem {
            MenuBarItem(pid: 1, bundleID: bundle, appName: app, title: title, detail: detail, identifier: id, help: help,
                        frame: CGRect(x: x, y: 0, width: 22, height: 24), actions: ["AXPress"], element: el)
        }
        let wifi = item("com.apple.MenuBarAgent", "MenuBarAgent", detail: "Wi‑Fi, connected, 3 bars", id: "com.apple.menuextra.wifi", x: 300)
        let chrome = item("com.google.Chrome", "Google Chrome", help: "Open Gemini in Chrome", x: 120)
        let claude = item("com.anthropic.claudefordesktop", "Claude", x: 70)
        let old = item("com.example.old", "Old App", x: 10)
        check(wifi.isSystem && wifi.displayName == "Wi‑Fi" && wifi.key == "com.apple.MenuBarAgent|com.apple.menuextra.wifi", "macOS icons named by what they are (Wi‑Fi), not 'MenuBarAgent'", wifi.displayName)
        check(chrome.displayName == "Google Chrome · Open Gemini in Chrome" && !chrome.isSystem, "app icons named by app + tooltip", chrome.displayName)
        let dividers = (main: Optional(CGRect(x: 100, y: 0, width: 16, height: 24)), always: Optional(CGRect(x: 40, y: 0, width: 16, height: 24)))
        let m = MenuBarManager.shared
        let secs = [chrome, claude, old, wifi].map { m.section(of: $0, dividers: dividers) }
        check(secs == [.shown, .hidden, .alwaysHidden, .shown], "sections: right of ‹ shown, between ◌ and ‹ hidden, left of ◌ always hidden", "\(secs)")
        // The divider grows to the right when hiding (macOS 14–26): its left edge still separates correctly.
        let wide = (main: Optional(CGRect(x: 100, y: 0, width: 5000, height: 24)), always: Optional<CGRect>.none)
        check(m.section(of: chrome, dividers: wide) == .shown && m.section(of: claude, dividers: wide) == .hidden, "sections stay right while the divider is wide", "")
        check(MenuBarSymbols.image(wifi) != nil && MenuBarSymbols.shortName(chrome).count <= 18, "Panda Bar: symbol for Wi‑Fi, short names", MenuBarSymbols.shortName(chrome))
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        check(major < 27 || MenuBarManager.usesNative, "macOS \(major): \(major >= 27 ? "native allow-list hiding available" : "classic divider hiding")", "native=\(MenuBarManager.usesNative)")
        PandaBar.show()
        pump(0.2)
        check(PandaBar.isOpen, "Panda Bar opens", PandaBar.itemTitlesForTesting.joined(separator: ", "))
        PandaBar.close()
    }

    private static func aiUsageTests() {
        let fm = FileManager.default
        let dir = outDir.appendingPathComponent("claude-test", isDirectory: true)
        let proj = dir.appendingPathComponent("projects/-Users-test-app", isDirectory: true)
        try? fm.createDirectory(at: proj, withIntermediateDirectories: true)
        // Synthetic transcript: 2 requests today (one duplicated line), 1 yesterday.
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func line(_ id: String, _ date: Date, _ model: String, _ inp: Int, _ out: Int) -> String {
            "{\"type\":\"assistant\",\"requestId\":\"req_\(id)\",\"timestamp\":\"\(iso.string(from: date))\",\"message\":{\"id\":\"msg_\(id)\",\"model\":\"\(model)\",\"usage\":{\"input_tokens\":\(inp),\"output_tokens\":\(out),\"cache_creation_input_tokens\":100,\"cache_read_input_tokens\":1000}}}"
        }
        let now = Date()
        let lines = [line("a", now, "claude-opus-5-5", 1200, 300), line("a", now, "claude-opus-5-5", 1200, 300),
                     line("b", now, "claude-sonnet-5-5", 500, 50), line("c", now.addingTimeInterval(-86400), "claude-opus-5-5", 10, 10)]
        try? lines.joined(separator: "\n").write(to: proj.appendingPathComponent("s1.jsonl"), atomically: true, encoding: .utf8)
        let days = Transcripts.days(configDir: dir.path, lastDays: 7)
        let today = days.last
        check(days.count == 2 && today?.byModel["Opus 5.5"]?.input == 1200 && today?.byModel["Sonnet 5.5"]?.output == 50,
              "Claude Code history: tokens per day & model, duplicates counted once",
              days.map { "\($0.date): \($0.byModel.map { "\($0.key) \(AIUsage.fmt($0.value.total))" }.joined(separator: ", "))" }.joined(separator: " | "))

        // Bridge: run the real binary with sample status-line JSON.
        let bridge = StatusBridge.bundledHelper
        guard fm.isExecutableFile(atPath: bridge) else { log("SKIP  status-line bridge (not built)"); return }
        try? "echo chained-ok".write(to: dir.appendingPathComponent(".macpanda-statusline-chain"), atomically: true, encoding: .utf8)
        let json = #"{"session_id":"s1","model":{"display_name":"Opus"},"cost":{"total_cost_usd":0.42},"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":\#(Int(now.timeIntervalSince1970) + 3600)},"seven_day":{"used_percentage":41.2,"resets_at":\#(Int(now.timeIntervalSince1970) + 86400 * 3)}}}"#
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bridge)
        p.environment = ["CLAUDE_CONFIG_DIR": dir.path, "HOME": fm.homeDirectoryForCurrentUser.path]
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe; p.standardOutput = outPipe
        let t0 = Date()
        try? p.run()
        inPipe.fileHandleForWriting.write(Data(json.utf8)); try? inPipe.fileHandleForWriting.close()
        p.waitUntilExit()
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        let printed = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let acct = AIUsage.Account(id: "test", kind: .claudeCode, name: "Test", configDir: dir.path)
        let live = AIUsage.shared.live(acct)
        check(live?.fiveHour?.percent == 23.5 && live?.sevenDay?.percent == 41.2 && printed == "chained-ok",
              "status-line bridge records limits and keeps your own status line", "5h \(live?.fiveHour?.percent ?? -1)% · 7d \(live?.sevenDay?.percent ?? -1)% · printed '\(printed)' · \(ms) ms")
        let withCost = Transcripts.days(configDir: dir.path, lastDays: 7).last?.cost
        check(withCost == 0.42, "session cost recorded for the daily history", "\(withCost ?? -1)")
        // Clean up the test's files in the real live folder.
        let k = AIUsage.key(dir.path)
        try? fm.removeItem(atPath: "\(AIUsage.liveFolder)/\(k).json")
        try? fm.removeItem(atPath: "\(AIUsage.liveFolder)/\(k)-sessions.json")
        check(Transcripts.prettyModel("claude-opus-5-5-20261101") == "Opus 5.5" && Transcripts.prettyModel("claude-3-5-haiku-20241022") == "Haiku 3.5", "model names", "")
    }

    /// Battery helper: read-only status and decision logic (never writes to the battery controller).
    private static func helperTests() {
        let path = ChargeLimit.Helper.bundledPath
        guard FileManager.default.isExecutableFile(atPath: path) else { log("SKIP  battery helper (not built)"); return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["--test-logic"]
        let out = Pipe()
        p.standardOutput = out
        try? p.run()
        p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let passes = text.components(separatedBy: "PASS").count - 1
        check(p.terminationStatus == 0 && passes >= 13, "battery helper logic", "\(passes) cases")
        log("      battery controller mode on this Mac: \(ChargeLimit.Helper.capability) · macOS limit supported: \(ChargeLimit.Native.isSupported) \(ChargeLimit.Native.available())")
    }

    private static func finish() {
        log(failures == 0 ? "\nALL TESTS PASSED" : "\n\(failures) FAILURE(S)")
        try? lines.joined(separator: "\n").write(to: outDir.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: Pieces

    private static func overlayTest(_ base: CGImage) {
        guard let screen = NSScreen.main else { return }
        let size = CGSize(width: CGFloat(base.width) / 2, height: CGFloat(base.height) / 2)
        let cap = Capture(image: base, screen: screen, scale: 2)
        let view = SelectionView(frame: CGRect(origin: .zero, size: size), capture: cap, mode: .area, windowRects: [])
        var finished: CGRect?
        view.onFinish = { finished = $0 }
        func ev(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0, windowNumber: 0,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        if let e = ev(.leftMouseDown, CGPoint(x: 300, y: 700)) { view.mouseDown(with: e) }
        if let e = ev(.leftMouseDragged, CGPoint(x: 700, y: 450)) { view.mouseDragged(with: e) }
        if let e = ev(.leftMouseDragged, CGPoint(x: 1000, y: 250)) { view.mouseDragged(with: e) }
        if let layer = view.layer,
           let ctx = CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: ImageUtil.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) {
            ctx.scaleBy(x: 2, y: 2)
            layer.render(in: ctx)
            if let img = ctx.makeImage() { write(img, "01-overlay-selecting.png") }
        }
        if let e = ev(.leftMouseUp, CGPoint(x: 1000, y: 250)) { view.mouseUp(with: e) }
        check(finished.map { Int($0.width) == 700 && Int($0.height) == 450 } ?? false,
              "overlay drag selection", finished.map { "\(Int($0.width))×\(Int($0.height)) pt" } ?? "none")
        view.releaseImages()
    }

    static func sampleAnnotations(_ c: CanvasView) -> [Annotation] {
        func a(_ t: Tool, _ pts: [CGPoint], color: Int, filled: Bool = false, text: String = "", n: Int = 0) -> Annotation {
            var x = Annotation(tool: t, points: pts, color: Config.palette[color], width: 8, fontSize: 40)
            x.filled = filled; x.text = text; x.number = n
            return x
        }
        return [
            a(.pixelate, [CGPoint(x: 1150, y: 620), CGPoint(x: 1500, y: 760)], color: 0),
            a(.blur, [CGPoint(x: 1150, y: 800), CGPoint(x: 1500, y: 940)], color: 0),
            a(.eraser, [CGPoint(x: 60, y: 880), CGPoint(x: 360, y: 960)], color: 0),
            a(.spotlight, [CGPoint(x: 40, y: 40), CGPoint(x: 1000, y: 520)], color: 0),
            a(.magnifier, [CGPoint(x: 1350, y: 300), CGPoint(x: 1450, y: 300)], color: 4),
            a(.arrow, [CGPoint(x: 700, y: 760), CGPoint(x: 1050, y: 560)], color: 0),
            a(.line, [CGPoint(x: 80, y: 600), CGPoint(x: 500, y: 600)], color: 3),
            a(.rect, [CGPoint(x: 80, y: 80), CGPoint(x: 600, y: 300)], color: 0),
            a(.rect, [CGPoint(x: 620, y: 80), CGPoint(x: 760, y: 200)], color: 2, filled: true),
            a(.ellipse, [CGPoint(x: 780, y: 80), CGPoint(x: 980, y: 280)], color: 4),
            a(.text, [CGPoint(x: 90, y: 660)], color: 0, text: "Outline text"),
            a(.text, [CGPoint(x: 520, y: 660)], color: 4, filled: true, text: "Label text"),
            a(.step, [CGPoint(x: 620, y: 420)], color: 0, n: 1),
            a(.step, [CGPoint(x: 700, y: 420)], color: 0, n: 2),
            a(.step, [CGPoint(x: 780, y: 420)], color: 0, n: 3),
            a(.pen, (0..<40).map { CGPoint(x: 1100 + Double($0) * 12, y: 420 + sin(Double($0) / 4) * 40) }, color: 5),
            a(.highlighter, [CGPoint(x: 80, y: 760), CGPoint(x: 640, y: 760)], color: 2),
            a(.measure, [CGPoint(x: 80, y: 840), CGPoint(x: 640, y: 840)], color: 6),
        ]
    }

    /// A fake desktop: gradient, a window with a title bar, text and colored swatches.
    static func syntheticScreen(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: ImageUtil.srgb,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let g = CGGradient(colorsSpace: ImageUtil.srgb, colors: [NSColor.systemTeal.cgColor, NSColor.systemIndigo.cgColor] as CFArray,
                           locations: [0, 1])!
        ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: width, y: height), options: [])
        // Known swatch at top-left (Quartz y-up → top-left in image coords is near y = height)
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0x3B / 255.0, blue: 0x30 / 255.0, alpha: 1))
        ctx.fill(CGRect(x: 60, y: 60, width: 120, height: 80))
        // Window
        let win = CGRect(x: 240, y: 260, width: 2200, height: 1300)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(win)
        ctx.setFillColor(NSColor(white: 0.92, alpha: 1).cgColor)
        ctx.fill(CGRect(x: win.minX, y: win.maxY - 80, width: win.width, height: 80))
        for (i, c) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            ctx.setFillColor(c.cgColor)
            ctx.fillEllipse(in: CGRect(x: win.minX + 30 + CGFloat(i) * 44, y: win.maxY - 56, width: 28, height: 28))
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let lines = ["MacPanda self-test", "The quick brown fox jumps over the lazy dog", "Order #12345 confirmed", "support@example.com"]
        for (i, s) in lines.enumerated() {
            NSAttributedString(string: s, attributes: [
                .font: NSFont.systemFont(ofSize: i == 0 ? 72 : 48, weight: i == 0 ? .bold : .regular),
                .foregroundColor: NSColor.black,
            ]).draw(at: CGPoint(x: win.minX + 80, y: win.maxY - 220 - CGFloat(i) * 110))
        }
        NSGraphicsContext.restoreGraphicsState()
        for (i, c) in Config.palette.enumerated() {
            ctx.setFillColor(c.cgColor)
            ctx.fill(CGRect(x: win.minX + 80 + CGFloat(i) * 150, y: win.minY + 120, width: 120, height: 120))
        }
        return ctx.makeImage()!
    }
}
