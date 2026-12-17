import AppKit
import Vision

/// On-device OCR. Uses Apple's newest document reader (macOS 26+: paragraphs, reading order,
/// 26 languages, QR/barcodes), falling back to VNRecognizeTextRequest(.accurate) elsewhere.
enum OCR {
    struct Result: Sendable {
        var text: String
        var codes: [String]
        var engine: String
    }

    static func recognize(_ input: CGImage) async -> Result {
        let img = upscaledIfSmall(input)
        #if compiler(>=6.2)   // Xcode 26 SDK or newer
        if Prefs.ocrStructured, #available(macOS 26.0, *) {
            if let r = try? await document(img), !(r.text.isEmpty && r.codes.isEmpty) { return r }
        }
        #endif
        return classic(img)
    }

    /// Tiny UI text reads much better at 2×; Vision itself doesn't upsample.
    private static func upscaledIfSmall(_ img: CGImage) -> CGImage {
        guard min(img.width, img.height) < 500, max(img.width, img.height) < 2000 else { return img }
        let w = img.width * 2, h = img.height * 2
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return img }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? img
    }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    private static func document(_ img: CGImage) async throws -> Result {
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.automaticallyDetectLanguage = true
        request.textRecognitionOptions.useLanguageCorrection = true
        let observations = try await request.perform(on: img)
        var paragraphs: [String] = []
        var codes: [String] = []
        for o in observations {
            let doc = o.document
            let paras = doc.paragraphs.map { $0.transcript.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if paras.isEmpty {
                let all = doc.text.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                if !all.isEmpty { paragraphs.append(all) }
            } else {
                paragraphs += paras
            }
            if Prefs.ocrCodes { codes += doc.barcodes.compactMap(\.payloadString) }
        }
        return Result(text: paragraphs.joined(separator: "\n\n"), codes: codes, engine: "document")
    }
    #endif

    private static func classic(_ img: CGImage) -> Result {
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        text.usesLanguageCorrection = true
        text.automaticallyDetectsLanguage = true
        text.minimumTextHeight = 0
        let barcodes = VNDetectBarcodesRequest()
        let handler = VNImageRequestHandler(cgImage: img, options: [:])
        try? handler.perform(Prefs.ocrCodes ? [text, barcodes] : [text])

        // Rebuild paragraphs: a vertical gap bigger than ~1 line height starts a new paragraph.
        let lines = (text.results ?? []).compactMap { obs -> (String, CGRect)? in
            guard let s = obs.topCandidates(1).first?.string else { return nil }
            return (s, obs.boundingBox)
        }
        var out = ""
        var prev: CGRect?
        for (s, box) in lines {
            if let prev {
                let gap = prev.minY - box.maxY
                out += gap > prev.height * 1.1 ? "\n\n" : "\n"
            }
            out += s
            prev = box
        }
        let codes = (barcodes.results ?? []).compactMap(\.payloadStringValue)
        return Result(text: out, codes: codes, engine: "classic")
    }

    /// Copies the result and confirms with a toast that previews what was copied.
    @MainActor
    static func deliver(_ r: Result) {
        let pb = NSPasteboard.general
        if r.text.isEmpty && r.codes.isEmpty {
            Toast.show("No text found", symbol: "text.magnifyingglass")
            return
        }
        // A selection that is basically just a QR code → copy the code's payload.
        let payload: String
        if !r.codes.isEmpty && r.text.count < 16 {
            payload = r.codes.joined(separator: "\n")
        } else if !r.codes.isEmpty {
            payload = r.text + "\n\n" + r.codes.joined(separator: "\n")
        } else {
            payload = r.text
        }
        pb.clearContents()
        pb.setString(payload, forType: .string)
        let lines = payload.split(separator: "\n", omittingEmptySubsequences: true).count
        let title = !r.codes.isEmpty && r.text.count < 16
            ? "Copied QR / barcode"
            : "Copied \(lines) line\(lines == 1 ? "" : "s") of text" + (r.codes.isEmpty ? "" : " + \(r.codes.count) code")
        let preview = payload.split(separator: "\n", omittingEmptySubsequences: true).prefix(3).joined(separator: "\n")
        Toast.show(title, symbol: r.codes.isEmpty ? "text.viewfinder" : "qrcode.viewfinder", detail: preview, duration: 2.8)
    }
}
