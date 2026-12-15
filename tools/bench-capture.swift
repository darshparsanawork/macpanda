// Benchmarks screen-grab paths on this Mac: swiftc -O tools/bench-capture.swift -o build/bench && build/bench
import AppKit
import ScreenCaptureKit

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

typealias DisplayCreateImage = @convention(c) (CGDirectDisplayID) -> Unmanaged<CGImage>?
let legacy: DisplayCreateImage? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGDisplayCreateImage")
    .map { unsafeBitCast($0, to: DisplayCreateImage.self) }

@MainActor
func run() async {
    let screen = NSScreen.main!
    let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
    print("display \(id), \(screen.frame.size) @\(screen.backingScaleFactor)x")

    var t = now()
    let content = try! await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    print(String(format: "SCShareableContent (cold)      %6.1f ms", now() - t))
    t = now()
    _ = try! await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    print(String(format: "SCShareableContent (warm)      %6.1f ms", now() - t))

    let display = content.displays.first { $0.displayID == id }!
    let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
    let cfg = SCStreamConfiguration()
    let s = CGFloat(filter.pointPixelScale)
    cfg.width = Int(filter.contentRect.width * s); cfg.height = Int(filter.contentRect.height * s)
    cfg.showsCursor = false
    cfg.captureResolution = .best
    for i in 0..<5 {
        t = now()
        let img = try! await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        print(String(format: "SCScreenshotManager #%d          %6.1f ms  (%dx%d)", i, now() - t, img.width, img.height))
    }
    if #available(macOS 15.2, *) {
        for i in 0..<3 {
            t = now()
            let img = try? await SCScreenshotManager.captureImage(in: screen.frame)
            print(String(format: "SCScreenshotManager(in:rect) #%d %6.1f ms  (%dx%d)", i, now() - t, img?.width ?? 0, img?.height ?? 0))
        }
    }
    if let legacy {
        for i in 0..<5 {
            t = now()
            let img = legacy(id)?.takeRetainedValue()
            print(String(format: "CGDisplayCreateImage #%d         %6.1f ms  (%dx%d)", i, now() - t, img?.width ?? 0, img?.height ?? 0))
        }
    } else {
        print("CGDisplayCreateImage: not present")
    }
    exit(0)
}

Task { @MainActor in await run() }
RunLoop.main.run()
