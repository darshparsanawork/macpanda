import AppKit
import CoreImage

/// Caches the (relatively expensive) pixelate / blur / eraser results per annotation.
final class EffectCache {
    private var store: [UUID: (key: CGRect, image: CGImage)] = [:]

    func image(for id: UUID, rect: CGRect, make: () -> CGImage?) -> CGImage? {
        if let hit = store[id], hit.key == rect { return hit.image }
        guard let img = make() else { return nil }
        store[id] = (rect, img)
        return img
    }

    func prune(keeping ids: Set<UUID>) { store = store.filter { ids.contains($0.key) } }
    func removeAll() { store.removeAll() }
}

/// Single source of truth for drawing. Used both by the on-screen canvas and the export,
/// so what you see is exactly what you get.
///
/// Coordinate contract: the CGContext passed in is set up so that 1 unit = 1 image pixel,
/// origin top-left, y pointing down; and NSGraphicsContext.current wraps it as `flipped`.
enum Renderer {
    static let ciContext = CIContext(options: [.cacheIntermediates: false])

    struct Env {
        let base: CGImage
        /// Image pixels per screen point (2 on Retina) — sizes blur radius, shadows, labels.
        let pixelScale: CGFloat
        /// Context base-space units per image pixel (zoom on screen, 1 for export) — for shadows.
        let deviceScale: CGFloat
        let cache: EffectCache
    }

    // MARK: Entry points

    static func render(_ annotations: [Annotation], env: Env, in ctx: CGContext) {
        let imageRect = CGRect(x: 0, y: 0, width: env.base.width, height: env.base.height)
        drawUpright(env.base, in: imageRect, ctx)

        ctx.saveGState()
        ctx.clip(to: imageRect)

        // 1. Pixel effects read from the original screenshot.
        for a in annotations where a.tool == .pixelate || a.tool == .blur || a.tool == .eraser {
            drawEffect(a, env: env, imageRect: imageRect, in: ctx)
        }

        // 2. Spotlight: dim everything except the union of spotlight rects.
        let spots = annotations.filter { $0.tool == .spotlight && $0.rect.width > 1 && $0.rect.height > 1 }
        if !spots.isEmpty {
            ctx.saveGState()
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
            ctx.fill(imageRect)
            ctx.setBlendMode(.clear)
            for s in spots {
                let r = s.rect
                let radius = min(8 * env.pixelScale, min(r.width, r.height) / 2)
                ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
                ctx.fillPath()
            }
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }

        // 3. Magnifier callouts (zoom of the original pixels).
        for a in annotations where a.tool == .magnifier { drawMagnifier(a, env: env, in: ctx) }

        // 4. Vector annotations, in z-order.
        for a in annotations where !a.tool.isAreaEffect { draw(a, env: env, in: ctx) }
        ctx.restoreGState()
    }

    /// Flattens the screenshot + annotations (+ optional backdrop) into a new full-resolution image.
    static func export(base: CGImage, annotations: [Annotation], pixelScale: CGFloat,
                       cache: EffectCache, backdrop: Backdrop = .none) -> CGImage? {
        var flat: CGImage? = base
        if !annotations.isEmpty {
            let w = base.width, h = base.height
            guard let ctx = ImageUtil.context(width: w, height: h, like: base) else { return nil }
            ctx.interpolationQuality = .high
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            render(annotations, env: Env(base: base, pixelScale: pixelScale, deviceScale: 1, cache: cache), in: ctx)
            NSGraphicsContext.restoreGraphicsState()
            flat = ctx.makeImage()
        }
        guard let flat else { return nil }
        return backdrop == .none ? flat : applyBackdrop(flat, style: backdrop, pixelScale: pixelScale)
    }

    static func applyBackdrop(_ img: CGImage, style: Backdrop, pixelScale: CGFloat) -> CGImage? {
        let size = CGSize(width: img.width, height: img.height)
        let pad = style.padding(for: size, pixelScale: pixelScale)
        let W = Int(size.width + pad * 2), H = Int(size.height + pad * 2)
        guard let ctx = ImageUtil.context(width: W, height: H, like: img) else { return nil }
        drawBackdrop(style, in: CGRect(x: 0, y: 0, width: W, height: H), ctx: ctx)
        let r = CGRect(x: pad, y: pad, width: size.width, height: size.height)
        let radius = 10 * pixelScale
        let path = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10 * pixelScale), blur: 30 * pixelScale,
                      color: NSColor.black.withAlphaComponent(0.4).cgColor)
        ctx.addPath(path)
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.interpolationQuality = .none
        ctx.draw(img, in: r)
        return ctx.makeImage()
    }

    static func drawBackdrop(_ style: Backdrop, in rect: CGRect, ctx: CGContext) {
        let (a, b) = style.colors
        guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                 colors: [a.cgColor, b.cgColor] as CFArray, locations: [0, 1]) else { return }
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.drawLinearGradient(g, start: CGPoint(x: rect.minX, y: rect.minY),
                               end: CGPoint(x: rect.maxX, y: rect.maxY), options: [])
        ctx.restoreGState()
    }

    // MARK: Helpers

    /// Draws a CGImage right-side-up into a y-down context.
    static func drawUpright(_ img: CGImage, in r: CGRect, _ ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: r.minX, y: r.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(origin: .zero, size: r.size))
        ctx.restoreGState()
    }

    static func stepRadius(_ fontSize: CGFloat) -> CGFloat { fontSize * 0.85 }

    static func textAttributes(fontSize: CGFloat, color: NSColor) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: fontSize, weight: .bold), .foregroundColor: color]
    }

    static func textPadding(_ fontSize: CGFloat) -> CGSize { CGSize(width: fontSize * 0.45, height: fontSize * 0.22) }

    static func textBoxSize(text: String, fontSize: CGFloat) -> CGSize {
        let s = NSAttributedString(string: text.isEmpty ? " " : text,
                                   attributes: textAttributes(fontSize: fontSize, color: .white))
        let size = s.boundingRect(with: CGSize(width: 100_000, height: 100_000),
                                  options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        let pad = textPadding(fontSize)
        return CGSize(width: ceil(size.width) + pad.width * 2, height: ceil(size.height) + pad.height * 2)
    }

    /// Black or white, whichever reads better on `color`.
    static func contrasting(_ color: NSColor) -> NSColor {
        guard let c = color.usingColorSpace(.sRGB) else { return .white }
        let lum = 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
        return lum > 0.62 ? NSColor(white: 0.08, alpha: 1) : .white
    }

    private static func setShadow(_ ctx: CGContext, env: Env, strength: CGFloat = 1) {
        let u = env.pixelScale * env.deviceScale
        ctx.setShadow(offset: CGSize(width: 0, height: -1 * u), blur: 3 * u * strength,
                      color: NSColor.black.withAlphaComponent(0.35).cgColor)
    }

    // MARK: Effects

    private static func drawEffect(_ a: Annotation, env: Env, imageRect: CGRect, in ctx: CGContext) {
        let r = a.rect.integral.intersection(imageRect)
        guard !r.isNull, r.width >= 2, r.height >= 2 else { return }

        let img = env.cache.image(for: a.id, rect: r) {
            switch a.tool {
            case .pixelate:
                guard let crop = env.base.cropping(to: r) else { return nil }
                let block = max(4, (9 * env.pixelScale).rounded())
                let w = max(1, Int((r.width / block).rounded(.up)))
                let h = max(1, Int((r.height / block).rounded(.up)))
                guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                c.interpolationQuality = .medium
                c.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
                return c.makeImage()
            case .blur:
                guard let crop = env.base.cropping(to: r) else { return nil }
                let extent = CGRect(x: 0, y: 0, width: crop.width, height: crop.height)
                let blurred = CIImage(cgImage: crop)
                    .clampedToExtent()
                    .applyingGaussianBlur(sigma: Double(10 * env.pixelScale))
                    .cropped(to: extent)
                return ciContext.createCGImage(blurred, from: extent)
            default: // eraser: a 1×1 image of the surrounding color, stretched over the area
                return ImageUtil.solidImage(ImageUtil.surroundingColor(of: env.base, rect: r))
            }
        }
        guard let img else { return }
        ctx.saveGState()
        ctx.interpolationQuality = a.tool == .blur ? .high : .none
        drawUpright(img, in: r, ctx)
        ctx.restoreGState()
    }

    private static func drawMagnifier(_ a: Annotation, env: Env, in ctx: CGContext) {
        let r = a.radius
        guard r > 4 else { return }
        let c = a.start
        let circle = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
        let zoom: CGFloat = 2.5
        ctx.saveGState()
        setShadow(ctx, env: env, strength: 3)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillEllipse(in: circle)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addEllipse(in: circle)
        ctx.clip()
        ctx.translateBy(x: c.x, y: c.y)
        ctx.scaleBy(x: zoom, y: zoom)
        ctx.translateBy(x: -c.x, y: -c.y)
        ctx.interpolationQuality = .none
        drawUpright(env.base, in: CGRect(x: 0, y: 0, width: env.base.width, height: env.base.height), ctx)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(a.color.cgColor)
        ctx.setLineWidth(max(2, a.width * 0.8))
        ctx.strokeEllipse(in: circle)
        ctx.restoreGState()
    }

    // MARK: Vector shapes

    private static func draw(_ a: Annotation, env: Env, in ctx: CGContext) {
        let color = a.color.cgColor
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.setLineWidth(a.width)
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)

        switch a.tool {
        case .arrow:
            guard let path = arrowPath(from: a.start, to: a.end, width: a.width) else { return }
            setShadow(ctx, env: env)
            ctx.addPath(path)
            ctx.fillPath()

        case .rect:
            guard a.rect.width > 0 || a.rect.height > 0 else { return }
            setShadow(ctx, env: env)
            let r = a.rect
            let radius = min(a.width * 1.2, min(r.width, r.height) / 2)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
            if a.filled { ctx.fillPath() } else { ctx.strokePath() }

        case .ellipse:
            setShadow(ctx, env: env)
            if a.filled { ctx.fillEllipse(in: a.rect) } else { ctx.strokeEllipse(in: a.rect) }

        case .line:
            setShadow(ctx, env: env)
            ctx.move(to: a.start)
            ctx.addLine(to: a.end)
            ctx.strokePath()

        case .measure:
            drawMeasure(a, env: env, in: ctx)

        case .pen:
            setShadow(ctx, env: env)
            ctx.addPath(smoothPath(a.points))
            ctx.strokePath()

        case .highlighter:
            ctx.setBlendMode(.multiply)
            ctx.setStrokeColor(a.color.withAlphaComponent(0.42).cgColor)
            ctx.setLineWidth(a.width * 3)
            ctx.setLineCap(.butt)
            ctx.addPath(smoothPath(a.points))
            ctx.strokePath()

        case .text:
            drawText(a, env: env, in: ctx)

        case .step:
            let r = stepRadius(a.fontSize)
            let circle = CGRect(x: a.start.x - r, y: a.start.y - r, width: r * 2, height: r * 2)
            ctx.saveGState()
            setShadow(ctx, env: env)
            ctx.fillEllipse(in: circle)
            ctx.restoreGState()
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(max(1, r * 0.1))
            ctx.strokeEllipse(in: circle.insetBy(dx: r * 0.05, dy: r * 0.05))
            let str = NSAttributedString(string: "\(a.number)", attributes: [
                .font: NSFont.systemFont(ofSize: a.fontSize, weight: .bold),
                .foregroundColor: contrasting(a.color),
            ])
            let ts = str.size()
            str.draw(at: CGPoint(x: a.start.x - ts.width / 2, y: a.start.y - ts.height / 2))

        default:
            break
        }
    }

    private static func drawText(_ a: Annotation, env: Env, in ctx: CGContext) {
        let size = textBoxSize(text: a.text, fontSize: a.fontSize)
        let box = CGRect(origin: a.start, size: size)
        let pad = textPadding(a.fontSize)
        let textRect = CGRect(x: box.minX + pad.width, y: box.minY + pad.height,
                              width: size.width - pad.width * 2 + 1, height: size.height - pad.height * 2 + 1)
        if a.filled {
            // Label style: colored rounded box, contrasting text.
            let radius = a.fontSize * 0.3
            ctx.saveGState()
            setShadow(ctx, env: env)
            ctx.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
            ctx.restoreGState()
            NSAttributedString(string: a.text, attributes: textAttributes(fontSize: a.fontSize, color: contrasting(a.color)))
                .draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
        } else {
            // Outline style: colored text with a contrasting halo, readable on any background.
            var halo = textAttributes(fontSize: a.fontSize, color: contrasting(a.color))
            halo[.strokeColor] = contrasting(a.color)
            halo[.strokeWidth] = 22.0   // positive = stroke only, % of font size
            NSAttributedString(string: a.text, attributes: halo)
                .draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            NSAttributedString(string: a.text, attributes: textAttributes(fontSize: a.fontSize, color: a.color))
                .draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
    }

    private static func drawMeasure(_ a: Annotation, env: Env, in ctx: CGContext) {
        let p0 = a.start, p1 = a.end
        let len = hypot(p1.x - p0.x, p1.y - p0.y)
        guard len > 1 else { return }
        let w = max(1.5, a.width * 0.6)
        let nx = -(p1.y - p0.y) / len, ny = (p1.x - p0.x) / len
        let tick = w * 4 + 4
        ctx.setLineWidth(w)
        ctx.setLineCap(.butt)
        setShadow(ctx, env: env)
        ctx.move(to: p0); ctx.addLine(to: p1)
        for p in [p0, p1] {
            ctx.move(to: CGPoint(x: p.x - nx * tick, y: p.y - ny * tick))
            ctx.addLine(to: CGPoint(x: p.x + nx * tick, y: p.y + ny * tick))
        }
        ctx.strokePath()

        let dx = Int(abs(p1.x - p0.x).rounded()), dy = Int(abs(p1.y - p0.y).rounded())
        let label: String
        if dx == 0 || dy == 0 { label = "\(Int(len.rounded())) px" } else { label = "\(Int(len.rounded())) px  (\(dx) × \(dy))" }
        let fs = max(10 * env.pixelScale, a.fontSize * 0.6)
        let str = NSAttributedString(string: label, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: fs, weight: .semibold),
            .foregroundColor: contrasting(a.color),
        ])
        let ts = str.size()
        let mid = CGPoint(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2)
        let off = tick + fs * 0.9
        let box = CGRect(x: mid.x + nx * off - ts.width / 2 - fs * 0.4, y: mid.y + ny * off - ts.height / 2 - fs * 0.15,
                         width: ts.width + fs * 0.8, height: ts.height + fs * 0.3)
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: fs * 0.3, cornerHeight: fs * 0.3, transform: nil))
        ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        str.draw(at: CGPoint(x: box.minX + fs * 0.4, y: box.minY + fs * 0.15))
    }

    /// Tapered arrow with swept-back head.
    static func arrowPath(from p0: CGPoint, to p1: CGPoint, width w: CGFloat) -> CGPath? {
        let dx = p1.x - p0.x, dy = p1.y - p0.y
        let len = hypot(dx, dy)
        guard len > 1 else { return nil }
        let head = min(max(w * 4.2, 10), len * 0.75)
        let headHalf = head * 0.52
        let neck = w * 0.62
        let tail = w * 0.22
        let shaftEnd = len - head * 0.78
        let pts: [CGPoint] = [
            CGPoint(x: 0, y: -tail),
            CGPoint(x: shaftEnd, y: -neck),
            CGPoint(x: len - head, y: -headHalf),
            CGPoint(x: len, y: 0),
            CGPoint(x: len - head, y: headHalf),
            CGPoint(x: shaftEnd, y: neck),
            CGPoint(x: 0, y: tail),
        ]
        let t = CGAffineTransform(translationX: p0.x, y: p0.y).rotated(by: atan2(dy, dx))
        let path = CGMutablePath()
        path.addLines(between: pts, transform: t)
        path.closeSubpath()
        return path
    }

    static func smoothPath(_ pts: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = pts.first else { return path }
        path.move(to: first)
        if pts.count == 1 {
            path.addLine(to: CGPoint(x: first.x + 0.01, y: first.y))
            return path
        }
        if pts.count == 2 {
            path.addLine(to: pts[1])
            return path
        }
        for i in 1..<(pts.count - 1) {
            let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: pts[i])
        }
        path.addLine(to: pts[pts.count - 1])
        return path
    }
}

/// Small, allocation-conscious image helpers.
enum ImageUtil {
    static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

    static func context(width: Int, height: Int, like img: CGImage) -> CGContext? {
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let space = (img.colorSpace?.model == .rgb) ? img.colorSpace! : srgb
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: space, bitmapInfo: info)
            ?? CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: srgb, bitmapInfo: info)
    }

    /// `CGImage.cropping(to:)` keeps the *whole* parent bitmap alive. A deep copy lets the
    /// full-screen capture (30–100 MB on Retina) be freed as soon as the overlay closes.
    static func detachedCrop(_ img: CGImage, to rect: CGRect) -> CGImage? {
        guard let crop = img.cropping(to: rect),
              let ctx = context(width: crop.width, height: crop.height, like: img) else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        return ctx.makeImage()
    }

    /// sRGB color of one pixel (top-left origin, image pixels).
    static func color(at p: CGPoint, in img: CGImage) -> NSColor? {
        let px = CGRect(x: floor(p.x), y: floor(p.y), width: 1, height: 1)
        guard px.minX >= 0, px.minY >= 0, px.minX < CGFloat(img.width), px.minY < CGFloat(img.height),
              let one = img.cropping(to: px) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 4)
        let ok = bytes.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard ok else { return nil }
        return NSColor(srgbRed: CGFloat(bytes[0]) / 255, green: CGFloat(bytes[1]) / 255,
                       blue: CGFloat(bytes[2]) / 255, alpha: 1)
    }

    static func hex(_ c: NSColor) -> String {
        guard let s = c.usingColorSpace(.sRGB) else { return "#000000" }
        return String(format: "#%02X%02X%02X", Int((s.redComponent * 255).rounded()),
                      Int((s.greenComponent * 255).rounded()), Int((s.blueComponent * 255).rounded()))
    }

    /// Average color of the 1-px ring just outside `rect` — what the eraser paints with.
    static func surroundingColor(of img: CGImage, rect: CGRect) -> CGColor {
        let bounds = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        let outer = rect.insetBy(dx: -3, dy: -3).integral.intersection(bounds)
        let n = 24
        guard let crop = img.cropping(to: outer),
              let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return NSColor.white.cgColor }
        ctx.interpolationQuality = .low
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: n, height: n))
        let p = data.bindMemory(to: UInt8.self, capacity: n * n * 4)
        var r = 0, g = 0, b = 0, count = 0
        for y in 0..<n {
            for x in 0..<n where x == 0 || y == 0 || x == n - 1 || y == n - 1 {
                let i = (y * n + x) * 4
                r += Int(p[i]); g += Int(p[i + 1]); b += Int(p[i + 2]); count += 1
            }
        }
        guard count > 0 else { return NSColor.white.cgColor }
        return CGColor(srgbRed: CGFloat(r) / CGFloat(count * 255), green: CGFloat(g) / CGFloat(count * 255),
                       blue: CGFloat(b) / CGFloat(count * 255), alpha: 1)
    }

    static func solidImage(_ color: CGColor) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(color)
        ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return ctx.makeImage()
    }
}
