// MacPanda Battery Helper
//
// A tiny root daemon (LaunchDaemon `com.macpanda.battery-helper`) that holds a MacBook's battery
// at a charge limit *below* macOS's own 80% minimum (limits of 80% and above are handled by macOS
// itself, through the MacPanda app, with no helper at all).
//
// How it holds the limit depends on what the Mac's firmware allows (detected at start-up):
//   firmware  bfF0/bfD0/bfE0   macOS 27-era firmware enforces lower/upper limits itself
//   inhibit   CH0B+CH0C / CHTE  charging switched off at the limit; the Mac runs from the adapter
//   adapter   CH0I / CH0J / CHIE  the adapter is switched off at the limit (Mac runs on battery
//                                 for a few %), then back on 3% lower — used on macOS 27 Macs whose
//                                 charging keys are locked by Apple
//
// Safety rules (all backends):
//   - Nothing happens unless the app's config says enabled and limit < 100.
//   - Before sleep: adapter back on (never drain a sleeping Mac). Charging is held off in
//     inhibit mode, which is safe because the Mac stays on wall power.
//   - At 10% or below: adapter and charging always restored.
//   - On quit (SIGTERM from launchd, uninstall) everything is restored.
//   - Every 30 s the actual controller state is re-read and repaired if it drifted.
//
// Config (written by the app):  /Users/Shared/MacPanda/battery-limit.json  {"enabled":true,"limit":50}
// Status (written here):        /Library/Application Support/MacPanda/battery-helper.json

import CSMC
import Foundation
import IOKit.ps
import IOKit
import IOKit.pwr_mgt

let helperVersion = 1
let configPath = "/Users/Shared/MacPanda/battery-limit.json"
let statusDir = "/Library/Application Support/MacPanda"
let statusPath = statusDir + "/battery-helper.json"

// MARK: - Backends

enum Backend: String { case firmware, inhibit, adapter, none }

struct Keys {
    var backend: Backend = .none
    var chargeKeys: [String] = []      // inhibit backend
    var adapterKey: String?            // adapter backend (also used for restore on any backend)

    static func detect() -> Keys {
        func has(_ k: String) -> Bool { smc_key_size(k) > 0 }
        var k = Keys()
        k.adapterKey = ["CH0I", "CH0J", "CHIE"].first(where: has)
        if has("bfF0") && has("bfD0") && has("bfE0") { k.backend = .firmware }
        else if has("CH0B") && has("CH0C") { k.backend = .inhibit; k.chargeKeys = ["CH0B", "CH0C"] }
        else if has("CHTE") { k.backend = .inhibit; k.chargeKeys = ["CHTE"] }
        else if k.adapterKey != nil { k.backend = .adapter }
        return k
    }
}

// MARK: - Pure decision logic (unit-tested with --test-logic)

struct State: Equatable {
    var inhibitCharging = false
    var cutAdapter = false
}

/// What the controller should be doing right now.
func decide(percent: Int, limit: Int, enabled: Bool, backend: Backend, current: State, asleep: Bool) -> State {
    guard enabled, limit < 100, backend == .inhibit || backend == .adapter else { return State() }
    if percent <= 10 { return State() }                                  // safety floor
    switch backend {
    case .inhibit:
        if asleep { return State(inhibitCharging: true, cutAdapter: false) }   // on wall power, no drain
        if percent >= limit { return State(inhibitCharging: true, cutAdapter: false) }
        if percent <= limit - 2 { return State() }
        return State(inhibitCharging: current.inhibitCharging, cutAdapter: false)  // inside the band: keep
    case .adapter:
        if asleep { return State() }                                     // never drain while asleep
        if percent >= limit { return State(inhibitCharging: false, cutAdapter: true) }
        if percent <= limit - 3 { return State() }
        return State(inhibitCharging: false, cutAdapter: current.cutAdapter)
    default:
        return State()
    }
}

// MARK: - Controller I/O

func readBytes(_ key: String) -> [UInt8]? {
    var buf = [UInt8](repeating: 0, count: 32)
    let n = smc_read(key, &buf, 32)
    return n > 0 ? Array(buf[0..<Int(n)]) : nil
}

@discardableResult
func writeBytes(_ key: String, _ bytes: [UInt8]) -> Bool {
    var b = bytes
    let ok = smc_write(key, &b, Int32(b.count)) == 0
    if !ok { log("write \(key) failed") }
    return ok
}

func chargeBytes(_ key: String, inhibit: Bool) -> [UInt8] {
    key == "CHTE" ? (inhibit ? [1, 0, 0, 0] : [0, 0, 0, 0]) : [inhibit ? 0x02 : 0x00]
}

func adapterBytes(_ key: String, cut: Bool) -> [UInt8] {
    key == "CHIE" ? [cut ? 0x08 : 0x00] : [cut ? 0x01 : 0x00]
}

/// Reads what the controller is actually doing.
func actualState(_ k: Keys) -> State {
    var s = State()
    if let key = k.chargeKeys.first, let b = readBytes(key) { s.inhibitCharging = b != chargeBytes(key, inhibit: false) }
    if let key = k.adapterKey, let b = readBytes(key) { s.cutAdapter = b != adapterBytes(key, cut: false) }
    return s
}

/// Makes the controller match `target` (only writes keys that differ).
func apply(_ target: State, _ k: Keys) {
    let now = actualState(k)
    if now.inhibitCharging != target.inhibitCharging {
        for key in k.chargeKeys { writeBytes(key, chargeBytes(key, inhibit: target.inhibitCharging)) }
    }
    if now.cutAdapter != target.cutAdapter, let key = k.adapterKey {
        writeBytes(key, adapterBytes(key, cut: target.cutAdapter))
    }
}

/// Firmware-managed limit (order of writes required by the firmware). Little-endian percentages.
func applyFirmware(enabled: Bool, limit: Int) {
    func le(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), 0, 0, 0] }
    if !enabled || limit >= 100 {
        if readBytes("bfF0") != [0x00] { writeBytes("bfF0", [0x00]) }
        return
    }
    let upper = limit, lower = max(10, limit - 5)
    if readBytes("bfF0") == [0x02], readBytes("bfD0") == le(upper), readBytes("bfE0") == le(lower) { return }
    writeBytes("bfF0", [0x00]); writeBytes("bfD0", le(upper)); writeBytes("bfE0", le(lower)); writeBytes("bfF0", [0x02])
}

/// Puts everything back to factory behaviour (charging on, adapter on, firmware limit off).
func restoreAll(_ k: Keys) {
    for key in k.chargeKeys { writeBytes(key, chargeBytes(key, inhibit: false)) }
    if let key = k.adapterKey { writeBytes(key, adapterBytes(key, cut: false)) }
    if k.backend == .firmware { writeBytes("bfF0", [0x00]) }
}

// MARK: - Battery & config

struct Battery { var percent: Int; var onAC: Bool }

func readBattery() -> Battery? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
    for ps in list {
        guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
              (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
        let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0, max = d[kIOPSMaxCapacityKey] as? Int ?? 100
        return Battery(percent: max > 0 ? cur * 100 / max : cur,
                       onAC: (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue)
    }
    return nil
}

struct Config { var enabled = false; var limit = 100 }

func readConfig() -> Config {
    guard let data = FileManager.default.contents(atPath: configPath),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return Config() }
    let limit = (obj["limit"] as? Int).map { min(100, max(20, $0)) } ?? 100   // never below 20%
    return Config(enabled: obj["enabled"] as? Bool ?? false, limit: limit)
}

func log(_ s: String) {
    FileHandle.standardError.write("[\(ISO8601DateFormatter().string(from: Date()))] \(s)\n".data(using: .utf8)!)
}

func writeStatus(_ fields: [String: Any]) {
    try? FileManager.default.createDirectory(atPath: statusDir, withIntermediateDirectories: true)
    var all = fields
    all["version"] = helperVersion
    all["updated"] = ISO8601DateFormatter().string(from: Date())
    guard let data = try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys]) else { return }
    let tmp = statusPath + ".tmp"
    FileManager.default.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: 0o644])
    _ = try? FileManager.default.replaceItemAt(URL(fileURLWithPath: statusPath), withItemAt: URL(fileURLWithPath: tmp))
}

// MARK: - Daemon

// IOKit power messages (C macros that Swift doesn't import).
let msgCanSystemSleep: UInt32 = 0xE000_0270
let msgSystemWillSleep: UInt32 = 0xE000_0280
let msgSystemHasPoweredOn: UInt32 = 0xE000_0300

final class Daemon {
    let keys: Keys
    var asleep = false
    var lastTarget = State()
    var rootPort: io_connect_t = 0
    var notifier: io_object_t = 0
    var notifyPort: IONotificationPortRef?

    init(keys: Keys) { self.keys = keys }

    func tick(reason: String) {
        let cfg = readConfig()
        guard let b = readBattery() else { return }
        switch keys.backend {
        case .firmware:
            applyFirmware(enabled: cfg.enabled, limit: cfg.limit)
        case .inhibit, .adapter:
            let target = decide(percent: b.percent, limit: cfg.limit, enabled: cfg.enabled, backend: keys.backend,
                                current: lastTarget, asleep: asleep)
            apply(target, keys)
            if target != lastTarget { log("\(reason): \(b.percent)% limit \(cfg.limit) → inhibit \(target.inhibitCharging) cut \(target.cutAdapter)") }
            lastTarget = target
        case .none:
            break
        }
        let actual = actualState(keys)
        writeStatus(["backend": keys.backend.rawValue, "enabled": cfg.enabled, "limit": cfg.limit, "percent": b.percent,
                     "onAC": b.onAC, "chargingInhibited": actual.inhibitCharging, "adapterCut": actual.cutAdapter,
                     "asleep": asleep])
    }

    func run() -> Never {
        log("started v\(helperVersion), backend \(keys.backend.rawValue)")
        tick(reason: "start")

        // Re-check every 30 s (repairs drift after wake / SMC resets).
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in self?.tick(reason: "timer") }
        RunLoop.main.add(timer, forMode: .common)

        // React immediately when the app writes a new limit (atomic writes touch the directory).
        let dir = (configPath as NSString).deletingLastPathComponent
        // (The app creates this folder as the user before installing us; root must not own it.)
        let fd = open(dir, O_EVTONLY)
        if fd >= 0 {
            let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
            watch.setEventHandler { [weak self] in self?.tick(reason: "config") }
            watch.resume()
            Daemon.watchers.append(watch)
        }

        // React immediately to battery / power-source changes.
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            Unmanaged<Daemon>.fromOpaque(ctx).takeUnretainedValue().tick(reason: "power")
        }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
        }

        // Sleep / wake.
        rootPort = IORegisterForSystemPower(ctx, &notifyPort, { ctx, _, messageType, argument in
            guard let ctx else { return }
            let d = Unmanaged<Daemon>.fromOpaque(ctx).takeUnretainedValue()
            switch messageType {
            case msgCanSystemSleep:
                IOAllowPowerChange(d.rootPort, Int(bitPattern: argument))
            case msgSystemWillSleep:
                d.asleep = true
                d.tick(reason: "sleep")
                IOAllowPowerChange(d.rootPort, Int(bitPattern: argument))
            case msgSystemHasPoweredOn:
                d.asleep = false
                d.tick(reason: "wake")
            default: break
            }
        }, &notifier)
        if let notifyPort { CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(notifyPort).takeUnretainedValue(), .defaultMode) }

        // Restore everything when launchd stops us (uninstall, shutdown).
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            s.setEventHandler { [keys] in
                restoreAll(keys)
                writeStatus(["backend": keys.backend.rawValue, "stopped": true])
                log("stopped (signal \(sig)), charging and adapter restored")
                exit(0)
            }
            s.resume()
            Daemon.signalSources.append(s)
        }
        RunLoop.main.run()
        exit(0)
    }

    static var signalSources: [DispatchSourceSignal] = []
    static var watchers: [DispatchSourceFileSystemObject] = []
}

// MARK: - Logic self-test

func testLogic() -> Int32 {
    var fails = 0
    func t(_ name: String, _ got: State, _ want: State) {
        let ok = got == want
        if !ok { fails += 1 }
        print("\(ok ? "PASS" : "FAIL")  helper: \(name)")
    }
    let off = State(), hold = State(inhibitCharging: true, cutAdapter: false), cut = State(inhibitCharging: false, cutAdapter: true)
    t("disabled does nothing", decide(percent: 90, limit: 50, enabled: false, backend: .adapter, current: cut, asleep: false), off)
    t("limit 100 does nothing", decide(percent: 90, limit: 100, enabled: true, backend: .inhibit, current: hold, asleep: false), off)
    t("adapter: at limit → adapter off", decide(percent: 50, limit: 50, enabled: true, backend: .adapter, current: off, asleep: false), cut)
    t("adapter: inside band keeps state (draining)", decide(percent: 48, limit: 50, enabled: true, backend: .adapter, current: cut, asleep: false), cut)
    t("adapter: inside band keeps state (charging)", decide(percent: 48, limit: 50, enabled: true, backend: .adapter, current: off, asleep: false), off)
    t("adapter: 3% under → adapter back on", decide(percent: 47, limit: 50, enabled: true, backend: .adapter, current: cut, asleep: false), off)
    t("adapter: asleep → adapter on", decide(percent: 70, limit: 50, enabled: true, backend: .adapter, current: cut, asleep: true), off)
    t("adapter: 10% floor → adapter on", decide(percent: 10, limit: 20, enabled: true, backend: .adapter, current: cut, asleep: false), off)
    t("inhibit: at limit → hold", decide(percent: 60, limit: 60, enabled: true, backend: .inhibit, current: off, asleep: false), hold)
    t("inhibit: 2% under → charge", decide(percent: 58, limit: 60, enabled: true, backend: .inhibit, current: hold, asleep: false), off)
    t("inhibit: asleep → hold (on wall power)", decide(percent: 40, limit: 60, enabled: true, backend: .inhibit, current: off, asleep: true), hold)
    t("firmware/none: loop does nothing", decide(percent: 90, limit: 50, enabled: true, backend: .firmware, current: off, asleep: false), off)
    t("CHTE bytes", State(inhibitCharging: chargeBytes("CHTE", inhibit: true) == [1, 0, 0, 0], cutAdapter: adapterBytes("CHIE", cut: true) == [8]), State(inhibitCharging: true, cutAdapter: true))
    return fails == 0 ? 0 : 1
}

// MARK: - Entry point

let args = CommandLine.arguments
if args.contains("--test-logic") { exit(testLogic()) }
guard smc_open() == 0 else { print("{\"error\":\"cannot open SMC\"}"); exit(2) }
let keys = Keys.detect()

if args.contains("--status") {
    // Read-only; works without root. Used by the app to show what this Mac supports.
    let a = actualState(keys), b = readBattery()
    let out: [String: Any] = ["backend": keys.backend.rawValue, "chargeKeys": keys.chargeKeys, "adapterKey": keys.adapterKey ?? "",
                              "chargingInhibited": a.inhibitCharging, "adapterCut": a.cutAdapter,
                              "percent": b?.percent ?? -1, "onAC": b?.onAC ?? false, "version": helperVersion]
    print(String(data: try! JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]), encoding: .utf8)!)
    exit(0)
}

guard getuid() == 0 else { print("The battery helper must run as root (it's installed by MacPanda)."); exit(1) }
if args.contains("--restore") { restoreAll(keys); print("restored"); exit(0) }
if args.contains("--daemon") { Daemon(keys: keys).run() }
print("usage: macpanda-battery-helper --status | --daemon | --restore | --test-logic")
exit(64)
