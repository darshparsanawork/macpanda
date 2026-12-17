// macpanda-statusline
//
// A tiny bridge that Claude Code runs as its status line command (only if you turn on "live limits"
// for an account in MacPanda → AI Usage). Claude Code passes session data on stdin, including the
// official plan-usage fields `rate_limits.five_hour` / `rate_limits.seven_day` (used_percentage,
// resets_at) for Pro/Max/Ultra, plus `cost.total_cost_usd` (Claude Code's own estimate).
//
// It does three things, then exits (a few milliseconds):
//   1. saves the latest numbers to ~/Library/Application Support/MacPanda/AIUsage/live/<account>.json
//   2. keeps a per-session cost record for the daily history
//   3. prints a status line: your previous status line command's output if you had one
//      (so MacPanda never replaces what you set up), otherwise "5h 23% · 7d 41%".
//
// Nothing is sent anywhere. Docs for the fields: https://code.claude.com/docs/en/statusline

import CryptoKit
import Foundation

let input = FileHandle.standardInput.readDataToEndOfFile()
let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser.path
let configDir = (ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { ($0 as NSString).expandingTildeInPath } ?? home + "/.claude")
    .replacingOccurrences(of: "//", with: "/")
let key = SHA256.hash(data: Data(configDir.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
let base = home + "/Library/Application Support/MacPanda/AIUsage/live"
try? fm.createDirectory(atPath: base, withIntermediateDirectories: true)

let obj = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] ?? [:]
let now = Date().timeIntervalSince1970
let rate = obj["rate_limits"] as? [String: Any]
let cost = (obj["cost"] as? [String: Any])?["total_cost_usd"] as? Double
let model = (obj["model"] as? [String: Any])?["display_name"] as? String
let session = obj["session_id"] as? String

func writeJSON(_ o: Any, _ path: String) {
    guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return }
    let tmp = path + ".tmp\(getpid())"
    if fm.createFile(atPath: tmp, contents: d) { _ = try? fm.replaceItemAt(URL(fileURLWithPath: path), withItemAt: URL(fileURLWithPath: tmp)) }
}

// 1. Latest snapshot (keep the last known limits if this update has none).
let livePath = "\(base)/\(key).json"
var live = ((try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: livePath)))) as? [String: Any]) ?? [:]
live["configDir"] = configDir
live["updated"] = now
if let rate { live["rate_limits"] = rate; live["limitsUpdated"] = now }
if let model { live["model"] = model }
writeJSON(live, livePath)

// 2. Session costs by day (Claude Code's own estimate), pruned after 60 days.
if let session, let cost {
    let sessPath = "\(base)/\(key)-sessions.json"
    var sessions = ((try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: sessPath)))) as? [String: [String: Any]]) ?? [:]
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
    var s = sessions[session] ?? ["first": now]
    s["cost"] = cost; s["updated"] = now; s["day"] = f.string(from: Date())
    sessions[session] = s
    sessions = sessions.filter { (($0.value["updated"] as? Double) ?? 0) > now - 60 * 86400 }
    writeJSON(sessions, sessPath)
}

// 3. Status line output: chain to the user's previous command if any.
let chainPath = configDir + "/.macpanda-statusline-chain"
if let chained = try? String(contentsOfFile: chainPath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !chained.isEmpty {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", chained]
    let inPipe = Pipe()
    p.standardInput = inPipe
    p.standardOutput = FileHandle.standardOutput
    p.standardError = FileHandle.standardError
    if (try? p.run()) != nil {
        inPipe.fileHandleForWriting.write(input)
        try? inPipe.fileHandleForWriting.close()
        p.waitUntilExit()
        exit(p.terminationStatus)
    }
}
var parts: [String] = []
for (label, k) in [("5h", "five_hour"), ("7d", "seven_day")] {
    if let w = rate?[k] as? [String: Any], let pct = (w["used_percentage"] as? NSNumber)?.doubleValue { parts.append("\(label) \(Int(pct.rounded()))%") }
}
if let model { parts.append(model) }
print(parts.isEmpty ? "🐼" : "🐼 " + parts.joined(separator: " · "))
