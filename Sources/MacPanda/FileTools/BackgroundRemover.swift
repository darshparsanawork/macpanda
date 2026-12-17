import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers
import Vision

/// One-click background removal, entirely on this Mac.
///
/// 1. Apple's subject-lifting model (Vision `VNGenerateForegroundInstanceMaskRequest`, the same one
///    behind "Lift subject" in Photos) finds every foreground subject. It runs on the Neural Engine on
///    a copy scaled to ≤ 2048 px, so it's quick and light on memory and GPU even for 48 MP photos.
/// 2. The mask is brought back up to full resolution with an edge-preserving upsample guided by the
///    photo itself, so hair and outlines stay crisp instead of blurry.
/// 3. The full-resolution photo is cut out with that mask and saved as a transparent PNG
///    (or JPEG on white), keeping the photo's date and camera details.
enum BackgroundRemover {
    /// One shared Core Image context: compiled kernels are reused, intermediates aren't kept.
    /// 8-bit working format: half the memory of the default, no visible difference in an 8-bit PNG/JPEG.
    private static let context = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBA8,
                                                     .name: "MacPanda.background"])
    private static let analysisSide: CGFloat = 2048

    static func run(_ src: URL, crop: Bool, whiteBackground: Bool) throws -> URL {
        // Everything Core Image and Vision allocate for this photo is released before returning.
        defer { context.clearCaches() }
        return try autoreleasepool { try cutOut(src, crop: crop, whiteBackground: whiteBackground) }
    }

    private static func cutOut(_ src: URL, crop: Bool, whiteBackground: Bool) throws -> URL {
        guard let full = CIImage(contentsOf: src, options: [.applyOrientationProperty: true]) else {
            throw FileToolsError.message("Can't read \(src.lastPathComponent).")
        }
        let extent = full.extent.integral
        let longSide = max(extent.width, extent.height)

        // 1. Subjects, found on a smaller copy.
        let scale = min(1, analysisSide / longSide)
        let small = scale < 1
            ? full.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
            : full
        let handler = VNImageRequestHandler(ciImage: small, options: [.ciContext: context])
        let request = VNGenerateForegroundInstanceMaskRequest()
        try autoreleasepool { try handler.perform([request]) }
        guard let obs = request.results?.first, !obs.allInstances.isEmpty else {
            throw FileToolsError.message("\(src.lastPathComponent): no clear subject found to keep.")
        }
        let buffer = try obs.generateScaledMaskForImage(forInstances: obs.allInstances, from: handler)

        // 2. Mask as grey (R copied to G and B), then guided back up to full size.
        var mask = CIImage(cvPixelBuffer: buffer)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
        if scale < 1 {
            let up = CIFilter.edgePreserveUpsample()
            up.inputImage = full
            up.smallImage = mask
            up.spatialSigma = 3
            up.lumaSigma = 0.12
            mask = up.outputImage ?? mask.transformed(by: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
        }
        mask = mask.cropped(to: extent).applyingFilter("CIColorClamp")

        // 3. Cut out (transparent or on white).
        let background = whiteBackground ? CIImage(color: .white).cropped(to: extent) : CIImage(color: .clear).cropped(to: extent)
        let cut = full.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: background, kCIInputMaskImageKey: mask])

        var rect = extent
        if crop, let box = subjectBox(buffer) {
            let pad = max(box.width, box.height) * 0.03
            rect = CGRect(x: box.minX / scale - pad, y: box.minY / scale - pad,
                          width: box.width / scale + 2 * pad, height: box.height / scale + 2 * pad).intersection(extent).integral
        }
        let space = full.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let out = context.createCGImage(cut, from: rect, format: .RGBA8, colorSpace: space) else {
            throw FileToolsError.message("Couldn't render \(src.lastPathComponent).")
        }

        let type: UTType = whiteBackground ? .jpeg : .png
        let dst = FileJobs.output(for: src, ext: whiteBackground ? "jpg" : "png", suffix: " (no background)")
        guard let dest = CGImageDestinationCreateWithURL(dst as CFURL, type.identifier as CFString, 1, nil) else {
            throw FileToolsError.message("Can't write \(dst.lastPathComponent).")
        }
        var props = FileJobs.keptMetadata(from: src)
        if whiteBackground { props[kCGImageDestinationLossyCompressionQuality] = 0.92 }
        CGImageDestinationAddImage(dest, out, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw FileToolsError.message("Couldn't save \(dst.lastPathComponent).") }
        return dst
    }

    /// Bounding box of the subject in the analysis image (CI coordinates, origin bottom-left).
    private static func subjectBox(_ buffer: CVPixelBuffer) -> CGRect? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent32Float else { return nil }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), row = CVPixelBufferGetBytesPerRow(buffer)
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            let line = base.advanced(by: y * row).assumingMemoryBound(to: Float.self)
            for x in 0..<w where line[x] > 0.5 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        // Buffer rows run top-down; CI's y axis runs bottom-up.
        return CGRect(x: minX, y: h - 1 - maxY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
}
