import Foundation

/// Turns "live limits" on or off for one Claude Code sign-in by pointing its status line at the
/// `macpanda-statusline` bridge (see Sources/MacPandaStatusline).
///
/// Careful with your setup:
/// - `settings.json` is backed up first (`settings.json.macpanda-backup`).
/// - If you already had a status line command, it's saved and the bridge runs it for you, so your
///   status line looks exactly the same. Turning live limits off puts it back.
/// - The bridge is copied to ~/Library/Application Support/MacPanda/bin so it keeps working
///   if MacPanda.app moves.
@MainActor
enum StatusBridge {
    static var installedHelper: String { AIUsage.home + "/Library/Application Support/MacPanda/bin/macpanda-statusline" }

    static var bundledHelper: String {
        let inBundle = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/macpanda-statusline").path
        if FileManager.default.isExecutableFile(atPath: inBundle) { return inBundle }
        return Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("macpanda-statusline").path ?? inBundle
    }

    private static func settingsPath(_ dir: String) -> String { dir + "/settings.json" }
    private static func chainPath(_ dir: String) -> String { dir + "/.macpanda-statusline-chain" }

    private static func readSettings(_ dir: String) -> [String: Any] {
        guard let d = FileManager.default.contents(atPath: settingsPath(dir)),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return o
    }

    static func isInstalled(configDir: String) -> Bool {
        let cmd = (readSettings(configDir)["statusLine"] as? [String: Any])?["command"] as? String
        return cmd?.contains("macpanda-statusline") ?? false
    }

    /// Copies (or updates) the bridge into Application Support. Called at launch and before install.
    @discardableResult
    static func syncHelper() -> Bool {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: bundledHelper) else { return false }
        let dest = installedHelper
        try? fm.createDirectory(atPath: (dest as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let srcData = fm.contents(atPath: bundledHelper)
        if fm.contents(atPath: dest) != srcData {
            try? fm.removeItem(atPath: dest)
            do { try fm.copyItem(atPath: bundledHelper, toPath: dest) } catch { return false }
        }
        return fm.isExecutableFile(atPath: dest)
    }

    static func install(configDir dir: String) -> String? {
        guard syncHelper() else { return "The status-line bridge isn't included in this build." }
        let fm = FileManager.default
        var s = readSettings(dir)
        if fm.fileExists(atPath: settingsPath(dir)) {
            try? fm.removeItem(atPath: settingsPath(dir) + ".macpanda-backup")
            try? fm.copyItem(atPath: settingsPath(dir), toPath: settingsPath(dir) + ".macpanda-backup")
        }
        if let existing = s["statusLine"] as? [String: Any], let cmd = existing["command"] as? String, !cmd.contains("macpanda-statusline") {
            try? cmd.write(toFile: chainPath(dir), atomically: true, encoding: .utf8)
        }
        var line = (s["statusLine"] as? [String: Any]) ?? [:]
        line["type"] = "command"
        line["command"] = "'\(installedHelper)'"
        s["statusLine"] = line
        guard let data = try? JSONSerialization.data(withJSONObject: s, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
            return "Couldn't write Claude Code's settings."
        }
        do { try data.write(to: URL(fileURLWithPath: settingsPath(dir)), options: .atomic) } catch { return error.localizedDescription }
        Log.event("AI usage: live limits on for \(dir)")
        return nil
    }

    static func uninstall(configDir dir: String) -> String? {
        guard isInstalled(configDir: dir) else { return nil }
        var s = readSettings(dir)
        if let prev = try? String(contentsOfFile: chainPath(dir), encoding: .utf8), !prev.isEmpty {
            var line = (s["statusLine"] as? [String: Any]) ?? [:]
            line["command"] = prev
            s["statusLine"] = line
        } else {
            s["statusLine"] = nil
        }
        try? FileManager.default.removeItem(atPath: chainPath(dir))
        guard let data = try? JSONSerialization.data(withJSONObject: s, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "Couldn't write settings" }
        do { try data.write(to: URL(fileURLWithPath: settingsPath(dir)), options: .atomic) } catch { return error.localizedDescription }
        Log.event("AI usage: live limits off for \(dir)")
        return nil
    }
}
