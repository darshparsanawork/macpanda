import AppKit

/// Editor tools and the annotation model: every arrow, box, text, step number, blur… is an
/// `Annotation` value drawn by `Renderer`, so undo/redo is just keeping old arrays around.
enum Tool: String, CaseIterable {
    case select, crop, arrow, line, rect, ellipse, text, step, pen, highlighter
    case pixelate, blur, eraser, spotlight, magnifier, measure, colorPicker

    var title: String {
        switch self {
        case .select: "Select & Move"
        case .crop: "Crop"
        case .arrow: "Arrow"
        case .line: "Line"
        case .rect: "Rectangle"
        case .ellipse: "Oval"
        case .text: "Text"
        case .step: "Step Counter"
        case .pen: "Pen"
        case .highlighter: "Highlighter"
        case .pixelate: "Pixelate"
        case .blur: "Blur"
        case .eraser: "Eraser (fills with surrounding color)"
        case .spotlight: "Spotlight"
        case .magnifier: "Magnifier"
        case .measure: "Ruler"
        case .colorPicker: "Color Picker"
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .crop: "crop"
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .rect: "rectangle"
        case .ellipse: "circle"
        case .text: "textformat"
        case .step: "1.circle"
        case .pen: "scribble"
        case .highlighter: "highlighter"
        case .pixelate: "square.grid.3x3"
        case .blur: "drop.halffull"
        case .eraser: "eraser"
        case .spotlight: "light.max"
        case .magnifier: "plus.magnifyingglass"
        case .measure: "ruler"
        case .colorPicker: "eyedropper"
        }
    }

    var shortcut: Character {
        switch self {
        case .select: "v"
        case .crop: "c"
        case .arrow: "a"
        case .line: "l"
        case .rect: "r"
        case .ellipse: "o"
        case .text: "t"
        case .step: "n"
        case .pen: "p"
        case .highlighter: "h"
        case .pixelate: "x"
        case .blur: "b"
        case .eraser: "e"
        case .spotlight: "s"
        case .magnifier: "m"
        case .measure: "u"
        case .colorPicker: "i"
        }
    }

    /// Shapes defined by two points (start, end).
    var isTwoPoint: Bool {
        switch self {
        case .arrow, .rect, .ellipse, .line, .pixelate, .blur, .eraser, .spotlight, .magnifier, .measure: true
        default: false
        }
    }

    var isFreehand: Bool { self == .pen || self == .highlighter }

    /// Rendered beneath vector shapes because they read/alter the screenshot pixels.
    var isAreaEffect: Bool {
        switch self {
        case .pixelate, .blur, .eraser, .spotlight, .magnifier: true
        default: false
        }
    }

    /// Tools that are an action rather than a mode; never remembered as the default tool.
    var isOneShot: Bool { self == .crop || self == .colorPicker }

    /// Tools that respond to the Fill toggle.
    var supportsFill: Bool { self == .rect || self == .ellipse || self == .text }
}

/// One annotation. All geometry is in *image pixel* coordinates with a top-left origin,
/// so the same data renders identically on screen and in the exported image.
struct Annotation {
    var id = UUID()
    var tool: Tool
    var points: [CGPoint]
    var color: NSColor
    var width: CGFloat        // stroke width in image pixels
    var fontSize: CGFloat     // text / step / label size in image pixels
    var text: String = ""
    var number: Int = 0
    var filled: Bool = false

    var start: CGPoint { points.first ?? .zero }
    var end: CGPoint { points.last ?? .zero }

    var rect: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    var radius: CGFloat { hypot(end.x - start.x, end.y - start.y) }

    /// Approximate bounds used for hit-testing and selection chrome.
    var bounds: CGRect {
        switch tool {
        case .text:
            return CGRect(origin: start, size: Renderer.textBoxSize(text: text, fontSize: fontSize))
        case .step:
            let r = Renderer.stepRadius(fontSize)
            return CGRect(x: start.x - r, y: start.y - r, width: r * 2, height: r * 2)
        case .magnifier:
            let r = radius
            return CGRect(x: start.x - r, y: start.y - r, width: r * 2, height: r * 2)
        case .pen, .highlighter:
            guard let f = points.first else { return .zero }
            var minX = f.x, minY = f.y, maxX = f.x, maxY = f.y
            for p in points { minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y) }
            let pad = (tool == .highlighter ? width * 3 : width) / 2
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).insetBy(dx: -pad, dy: -pad)
        default:
            return rect
        }
    }

    mutating func translate(dx: CGFloat, dy: CGFloat) {
        points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
    }

    /// Hit test. `strict` = only the visible stroke counts (used while a drawing tool is
    /// active, so you can still draw a new shape on top of a filled region).
    func hit(_ p: CGPoint, tolerance t: CGFloat, strict: Bool) -> Bool {
        switch tool {
        case .arrow, .line, .measure:
            return distance(p, toSegment: start, end) <= max(t, width)
        case .rect:
            let r = rect
            if (!strict || filled) && r.contains(p) { return true }
            return r.insetBy(dx: -t, dy: -t).contains(p) && !r.insetBy(dx: t, dy: t).contains(p)
        case .ellipse:
            let r = rect
            guard r.width > 0, r.height > 0 else { return false }
            let nx = (p.x - r.midX) / (r.width / 2), ny = (p.y - r.midY) / (r.height / 2)
            let d = sqrt(nx * nx + ny * ny)
            if (!strict || filled) && d <= 1 { return true }
            return abs(d - 1) * min(r.width, r.height) / 2 <= t
        case .magnifier:
            let d = hypot(p.x - start.x, p.y - start.y)
            return strict ? abs(d - radius) <= max(t, width) : d <= radius
        case .pen, .highlighter:
            let w = (tool == .highlighter ? width * 3 : width) / 2 + t
            for i in 1..<max(points.count, 1) where distance(p, toSegment: points[i - 1], points[i]) <= w { return true }
            return points.count == 1 && hypot(p.x - start.x, p.y - start.y) <= w
        case .text, .step:
            return bounds.insetBy(dx: -t / 2, dy: -t / 2).contains(p)
        case .pixelate, .blur, .eraser, .spotlight:
            return !strict && rect.contains(p)
        case .select, .crop, .colorPicker:
            return false
        }
    }
}

func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
    let dx = b.x - a.x, dy = b.y - a.y
    let len2 = dx * dx + dy * dy
    guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
    let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
    return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
}
