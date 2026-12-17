import AVFoundation
import Foundation
import ImageIO
import IOKit.ps

/// Decides how hard File Tools may work right now, so big batches finish fast without making
/// the Mac hot, slow or short on memory. Re-checked before every file starts, so a batch slows
/// down by itself if the Mac warms up, unplugs, or runs low on memory, and speeds back up after.
///
/// Inputs: performance-core count, thermal state, Low Power Mode, battery vs. adapter,
/// memory pressure, and a per-file memory estimate (a 48 MP photo needs far more than a 12 MP one).
enum WorkBudget {
    // MARK: Machine facts

    /// Performance cores (Apple silicon); all cores elsewhere.
    static let performanceCores: Int = {
        var n: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &n, &size, nil, 0) == 0, n > 0 { return Int(n) }
        return max(2, ProcessInfo.processInfo.activeProcessorCount)
    }()

    static let physicalMemory = ProcessInfo.processInfo.physicalMemory

    static var onBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return type == kIOPMBatteryPowerKey
    }

    /// Set by a memory-pressure watcher; cleared a minute after the last warning.
    nonisolated(unsafe) static var memoryWarningUntil = Date.distantPast
    nonisolated(unsafe) private static var pressureSource: DispatchSourceMemoryPressure?

    static func startWatchingMemory() {
        guard pressureSource == nil else { return }
        let s = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        s.setEventHandler { memoryWarningUntil = Date().addingTimeInterval(60) }
        s.resume()
        pressureSource = s
    }

    // MARK: How many at once

    enum Kind { case image, audio, video, hardwareVideo, ml, disk }

    static func kind(of actionID: String) -> Kind {
        switch actionID {
        case "png", "jpg", "heic", "resize", "compress", "pdf2png", "img2pdf": .image
        case "mp3", "wav", "m4a": .audio
        case "gif": .video
        case "mp4", "hevc": .hardwareVideo
        case "removebg": .ml
        default: .disk
        }
    }

    /// The most files to run side by side, given the work and the files (before live conditions).
    static func baseWidth(for actionID: String, inputs: [URL]) -> Int {
        let cores = performanceCores
        var width: Int
        switch kind(of: actionID) {
        case .image: width = min(cores, 8)
        case .audio: width = max(2, min(cores / 2, 6))           // one encoder thread each
        case .video: width = max(1, min(cores / 4, 3))           // GIF palette passes are heavy
        case .hardwareVideo: width = 2                          // the Mac's media engines
        case .ml: width = 2                                     // Neural Engine
        case .disk: width = 2
        }
        // Memory: keep the batch within ~20% of RAM for the largest file's working set.
        let perFile = inputs.prefix(64).map { memoryEstimate(for: $0, actionID: actionID) }.max() ?? 64_000_000
        let budget = Double(physicalMemory) * 0.20
        width = min(width, max(1, Int(budget / Double(max(perFile, 1)))))
        // Huge single files: one at a time is fastest (they saturate the encoder/disk anyway).
        if kind(of: actionID) == .hardwareVideo,
           inputs.contains(where: { fileSize($0) > 4_000_000_000 }) { width = 1 }
        return max(1, width)
    }

    /// Live limit right now, given the base width.
    static func width(base: Int, interactive: Bool) -> (Int, reason: String?) {
        let p = ProcessInfo.processInfo
        if p.isLowPowerModeEnabled { return (1, "Low Power Mode") }
        switch p.thermalState {
        case .critical: return (1, "Mac is hot: one at a time")
        case .serious: return (max(1, base / 3), "Mac is warm: going gently")
        case .fair: if base > 2 { return (base * 2 / 3, nil) }
        default: break
        }
        if Date() < memoryWarningUntil { return (1, "Memory is tight: one at a time") }
        if onBattery && !interactive { return (max(1, base / 2), "On battery: going gently") }
        return (base, nil)
    }

    /// Threads one ffmpeg may use so the batch as a whole uses the performance cores, not more.
    static func threads(width: Int) -> Int { max(1, performanceCores / max(1, width)) }

    // MARK: Estimates

    static func fileSize(_ u: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Rough peak memory to process one file (bytes).
    static func memoryEstimate(for u: URL, actionID: String) -> Int64 {
        switch kind(of: actionID) {
        case .image, .ml:
            guard let src = CGImageSourceCreateWithURL(u as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return 64_000_000 }
            let w = p[kCGImagePropertyPixelWidth] as? Int ?? 4000, h = p[kCGImagePropertyPixelHeight] as? Int ?? 3000
            // decoded RGBA + encoder/working copies (+ mask passes for background removal)
            return Int64(w * h * 4) * (actionID == "removebg" ? 4 : 3)
        case .audio: return 40_000_000
        case .video: return 400_000_000
        case .hardwareVideo: return 300_000_000
        case .disk: return 32_000_000
        }
    }

    /// Per-task values the jobs read (threads for ffmpeg, QoS for helper processes).
    @TaskLocal static var ffmpegThreads = 0
    @TaskLocal static var processQoS: QualityOfService = .utility
}
