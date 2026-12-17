import Foundation
import os

/// Lightweight performance log. View live with:
///   log stream --predicate 'subsystem == "com.macpanda.app"' --level info
enum Log {
    static let perf = Logger(subsystem: "com.macpanda.app", category: "perf")

    static func ms(since t: UInt64) -> String {
        String(format: "%.1f ms", Double(DispatchTime.now().uptimeNanoseconds - t) / 1_000_000)
    }

    static func event(_ s: String) {
        perf.notice("\(s, privacy: .public) | footprint \(String(format: "%.1f", Memory.footprintMB()), privacy: .public) MB")
    }
}
