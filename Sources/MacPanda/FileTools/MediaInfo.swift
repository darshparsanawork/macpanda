import AVFoundation
import CoreMedia

/// What's inside a video or audio file, read from its headers (fast, no decoding). Lets File Tools
/// take shortcuts: copy streams that are already right instead of re-encoding them.
struct MediaInfo: Sendable {
    var duration: Double = 0
    var hasAudio = false
    var videoCodec: FourCharCode = 0
    var audioCodec: FourCharCode = 0
    var videoRate: Double = 0       // bits per second
    var audioRate: Double = 0
    var width: CGFloat = 0
    var height: CGFloat = 0

    var longSide: CGFloat { max(width, height) }
    var pixels: Int { Int(width * height) }
    var videoIsH264: Bool { videoCodec == kCMVideoCodecType_H264 }
    var videoIsHEVC: Bool { videoCodec == kCMVideoCodecType_HEVC || videoCodec == kCMVideoCodecType_HEVCWithAlpha }
    var audioIsAAC: Bool { audioCodec == kAudioFormatMPEG4AAC || audioCodec == kAudioFormatMPEG4AAC_HE }

    static func load(_ url: URL) async -> MediaInfo {
        let asset = AVURLAsset(url: url)
        var m = MediaInfo()
        if let d = try? await asset.load(.duration), d.seconds.isFinite { m.duration = d.seconds }
        if let v = try? await asset.loadTracks(withMediaType: .video).first {
            m.videoRate = Double((try? await v.load(.estimatedDataRate)) ?? 0)
            let size = (try? await v.load(.naturalSize)) ?? .zero
            let t = (try? await v.load(.preferredTransform)) ?? .identity
            let r = CGRect(origin: .zero, size: size).applying(t)
            m.width = abs(r.width); m.height = abs(r.height)
            if let f = try? await v.load(.formatDescriptions).first { m.videoCodec = CMFormatDescriptionGetMediaSubType(f) }
        }
        if let a = try? await asset.loadTracks(withMediaType: .audio).first {
            m.hasAudio = true
            m.audioRate = Double((try? await a.load(.estimatedDataRate)) ?? 0)
            if let f = try? await a.load(.formatDescriptions).first { m.audioCodec = CMFormatDescriptionGetMediaSubType(f) }
        }
        return m
    }
}
