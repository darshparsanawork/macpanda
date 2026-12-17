import AppKit
import IOKit
import IOKit.ps

/// Read-only battery status for the Battery tool. Nothing here changes how the Mac charges:
/// the charge limit itself is macOS's own (System Settings → Battery → Charging, macOS 26.4+),
/// which MacPanda reads and links to.
struct BatteryStatus {
    var percent: Int
    var isCharging: Bool
    var onAdapter: Bool
    var fullyCharged: Bool
    var adapterWatts: Int?
    var adapterName: String?
    var cycles: Int?
    var designMAh: Int?
    var maxMAh: Int?
    var temperatureC: Double?
    var minutesToFull: Int?
    var minutesToEmpty: Int?
    var chargeLimit: Int?
    var notChargingReason: Int?

    /// Maximum capacity vs. new, like System Settings' "Maximum Capacity".
    var healthPercent: Int? {
        guard let d = designMAh, let m = maxMAh, d > 0 else { return nil }
        return min(100, Int((Double(m) / Double(d) * 100).rounded()))
    }

    /// Plugged in, not charging, at (or near) the limit: the Mac runs straight from the adapter.
    var runningOnAdapter: Bool { onAdapter && !isCharging }

    var stateText: String {
        if isCharging {
            if let m = minutesToFull, m > 0, m < 1000 { return "Charging · full in \(Battery.duration(m))" }
            return "Charging"
        }
        if onAdapter {
            if let l = chargeLimit, l < 100, percent >= l - 5 { return "Held at \(l)% limit · running on the adapter" }
            return fullyCharged ? "Fully charged · running on the adapter" : "Plugged in, not charging · running on the adapter"
        }
        if let m = minutesToEmpty, m > 0, m < 6000 { return "On battery · \(Battery.duration(m)) left" }
        return "On battery"
    }

    var symbol: String {
        if isCharging { return "battery.100percent.bolt" }
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

@MainActor
enum Battery {
    /// Deep link to System Settings → Battery.
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!

    static let hasBattery: Bool = {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        defer { if s != 0 { IOObjectRelease(s) } }
        return s != 0
    }()

    nonisolated static func duration(_ minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }

    static func read() -> BatteryStatus? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var cfProps: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &cfProps, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = cfProps?.takeRetainedValue() as? [String: Any],
              (props["BatteryInstalled"] as? Bool) ?? true else { return nil }

        func int(_ key: String, in d: [String: Any] = props) -> Int? { (d[key] as? NSNumber)?.intValue }
        let data = props["BatteryData"] as? [String: Any] ?? [:]
        let charger = props["ChargerData"] as? [String: Any] ?? [:]
        let adapter = props["AdapterDetails"] as? [String: Any] ?? [:]

        let current = int("CurrentCapacity") ?? 0
        let max = int("MaxCapacity") ?? 100
        let percent = max > 0 && max != 100 ? Int(Double(current) / Double(max) * 100) : current

        var s = BatteryStatus(percent: min(100, percent),
                              isCharging: props["IsCharging"] as? Bool ?? false,
                              onAdapter: props["ExternalConnected"] as? Bool ?? false,
                              fullyCharged: props["FullyCharged"] as? Bool ?? false)
        s.cycles = int("CycleCount")
        s.designMAh = int("DesignCapacity") ?? int("DesignCapacity", in: data)
        s.maxMAh = int("NominalChargeCapacity") ?? int("NominalChargeCapacity", in: data) ?? int("AppleRawMaxCapacity")
        if let t = int("Temperature") { s.temperatureC = Double(t) / 100 }
        if let w = int("Watts", in: adapter), w > 0 { s.adapterWatts = w }
        s.adapterName = adapter["Name"] as? String
        if let m = int("AvgTimeToFull") ?? int("TimeRemaining"), s.isCharging { s.minutesToFull = m }
        if let m = int("AvgTimeToEmpty"), !s.onAdapter { s.minutesToEmpty = m }
        s.notChargingReason = int("NotChargingReason", in: charger)
        // MacPanda's own limit (helper or macOS manual limit) wins; otherwise whatever macOS is holding.
        s.chargeLimit = ChargeLimit.effective ?? chargeLimit()
        return s
    }

    /// macOS 26.4+ stores its charge limit as a powerd policy ("soclimit"). The file is world-readable;
    /// we read it without depending on private classes by walking the keyed archive's objects.
    static func chargeLimit() -> Int? {
        let path = "/Library/Preferences/com.apple.powerd.charging.plist"
        guard let root = NSDictionary(contentsOfFile: path) as? [String: Any],
              let blob = root["policies"] as? Data,
              let archive = try? PropertyListSerialization.propertyList(from: blob, format: nil) as? [String: Any],
              let objects = archive["$objects"] as? [Any] else { return nil }
        let limits = objects.compactMap { o -> Int? in
            guard let d = o as? [String: Any], (d["terminated"] as? Bool) != true else { return nil }
            return (d["soclimit"] as? NSNumber)?.intValue
        }
        return limits.min()
    }
}
