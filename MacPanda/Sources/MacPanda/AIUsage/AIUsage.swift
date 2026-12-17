import AppKit
import CryptoKit
import Security

/// AI Usage: Claude plan limits and daily token usage for any number of accounts.
///
/// Two kinds of account:
/// - **Claude (Pro / Max) via Claude Code.** Each Claude Code sign-in lives in its own config folder
///   (`~/.claude` by default; more with `CLAUDE_CONFIG_DIR=~/.claude-work`). MacPanda finds them all.
///   - *Live limits* (5-hour and weekly %, reset times) come from the official status-line fields
///     Claude Code provides, through the `macpanda-statusline` bridge (opt-in per account).
///   - *Daily usage* (tokens by model) is added up from Claude Code's local session files.
/// - **Anthropic API organization**, through the official Usage API with an Admin API key
///   (kept in your Keychain): tokens per day and model for the whole organization.
@MainActor
final class AIUsage {
    static let shared = AIUsage()
    static let didChange = Notification.Name("MacPandaAIUsageDidChange")

    // MARK: Accounts

    struct Account: Codable, Equatable, Identifiable {
        enum Kind: String, Codable { case claudeCode, apiOrg }
        var id: String
        var kind: Kind
        var name: String
        /// Claude Code config folder (claudeCode accounts).
        var configDir: String?
        var hidden = false
    }

    struct Window: Equatable {
        var percent: Double
        var resetsAt: Date?
        var expired: Bool { (resetsAt ?? .distantFuture) < Date() }
    }

    struct Live: Equatable {
        var fiveHour: Window?
        var sevenDay: Window?
        var updated: Date?
        var model: String?
    }

    struct Tokens: Equatable {
        var input = 0, output = 0, cacheWrite = 0, cacheRead = 0
        var total: Int { input + output + cacheWrite + cacheRead }
        static func + (a: Tokens, b: Tokens) -> Tokens {
            Tokens(input: a.input + b.input, output: a.output + b.output, cacheWrite: a.cacheWrite + b.cacheWrite, cacheRead: a.cacheRead + b.cacheRead)
        }
    }

    /// One day of usage: tokens per model, and (Claude Code) estimated cost and session count.
    struct Day: Equatable {
        var date: String               // yyyy-MM-dd (local time)
        var byModel: [String: Tokens] = [:]
        var cost: Double?
        var sessions = 0
        var total: Tokens { byModel.values.reduce(Tokens(), +) }
    }

    private(set) var accounts: [Account] = []
    private(set) var history: [String: [Day]] = [:]      // account id → days (oldest first)
    private(set) var historyError: [String: String] = [:]
    private(set) var lastHistoryRefresh: Date?
    private var refreshing = false

    private init() { if !Demo.isRunning { load(); discover() } }

    // MARK: Demo (README recordings only; nothing is saved)

    private(set) var demo = false
    private var demoLive: [String: Live] = [:]
    nonisolated(unsafe) static var demoInfo: [String: AccountInfo] = [:]

    func loadDemo(accounts: [Account], info: [String: AccountInfo], live: [String: Live], history: [String: [Day]]) {
        demo = true
        self.accounts = accounts
        Self.demoInfo = info
        demoLive = live
        self.history = history
        lastHistoryRefresh = Date()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    private func load() {
        if let d = UserDefaults.standard.data(forKey: "aiAccounts"), let a = try? JSONDecoder().decode([Account].self, from: d) { accounts = a }
    }

    private func save() {
        if demo { NotificationCenter.default.post(name: Self.didChange, object: nil); return }
        if let d = try? JSONEncoder().encode(accounts) { UserDefaults.standard.set(d, forKey: "aiAccounts") }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    var visibleAccounts: [Account] { accounts.filter { !$0.hidden } }

    // MARK: Claude Code discovery

    nonisolated static var home: String { FileManager.default.homeDirectoryForCurrentUser.path }

    /// Finds every Claude Code sign-in on this Mac (~/.claude and any ~/.claude-*/ folder that holds one).
    func discover() {
        if demo { return }
        let fm = FileManager.default
        var dirs = [Self.home + "/.claude"]
        if let items = try? fm.contentsOfDirectory(atPath: Self.home) {
            for n in items where n.hasPrefix(".claude") && n != ".claude" && !n.hasSuffix(".json") && !n.contains("backup") {
                let p = Self.home + "/" + n
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue,
                   fm.fileExists(atPath: p + "/.claude.json") || fm.fileExists(atPath: p + "/projects") || fm.fileExists(atPath: p + "/.credentials.json") {
                    dirs.append(p)
                }
            }
        }
        var changed = false
        for d in dirs where fm.fileExists(atPath: d) && !accounts.contains(where: { $0.configDir == d }) {
            let info = Self.accountInfo(configDir: d)
            accounts.append(Account(id: "cc-" + Self.key(d), kind: .claudeCode, name: info.label, configDir: d))
            changed = true
        }
        // Refresh names (e.g. after signing in to another account in that folder).
        for i in accounts.indices where accounts[i].kind == .claudeCode {
            if let d = accounts[i].configDir {
                let n = Self.accountInfo(configDir: d).label
                if n != accounts[i].name && !UserDefaults.standard.bool(forKey: "aiRenamed.\(accounts[i].id)") { accounts[i].name = n; changed = true }
            }
        }
        if changed { save() }
    }

    nonisolated static func key(_ configDir: String) -> String {
        SHA256.hash(data: Data(configDir.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    struct AccountInfo { var email: String?; var org: String?; var label: String }

    /// Reads who is signed in from Claude Code's own file (only the account name, never tokens).
    nonisolated static func accountInfo(configDir: String) -> AccountInfo {
        if let d = demoInfo[configDir] { return d }
        let file = configDir == home + "/.claude" ? home + "/.claude.json" : configDir + "/.claude.json"
        let folder = (configDir as NSString).lastPathComponent
        guard let d = FileManager.default.contents(atPath: file),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let a = o["oauthAccount"] as? [String: Any] else {
            return AccountInfo(email: nil, org: nil, label: folder == ".claude" ? "Claude Code" : "Claude Code (\(folder))")
        }
        let email = a["emailAddress"] as? String
        let org = a["organizationName"] as? String
        return AccountInfo(email: email, org: org, label: email ?? org ?? "Claude Code")
    }

    func rename(_ id: String, _ name: String) {
        guard let i = accounts.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        accounts[i].name = name
        UserDefaults.standard.set(true, forKey: "aiRenamed.\(id)")
        save()
    }

    func remove(_ id: String) {
        guard let i = accounts.firstIndex(where: { $0.id == id }) else { return }
        let a = accounts[i]
        if a.kind == .claudeCode {
            if let d = a.configDir { _ = StatusBridge.uninstall(configDir: d) }
            accounts[i].hidden = true      // keep a tombstone so discovery doesn't re-add it
        } else {
            Keychain.delete(account: a.id)
            accounts.remove(at: i)
        }
        history[a.id] = nil
        save()
    }

    func unhide(_ id: String) {
        if let i = accounts.firstIndex(where: { $0.id == id }) { accounts[i].hidden = false; save() }
    }

    // MARK: Live limits

    nonisolated static var liveFolder: String { home + "/Library/Application Support/MacPanda/AIUsage/live" }

    func live(_ a: Account) -> Live? {
        if demo { return demoLive[a.id] }
        guard a.kind == .claudeCode, let d = a.configDir,
              let data = FileManager.default.contents(atPath: "\(Self.liveFolder)/\(Self.key(d)).json"),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var l = Live()
        l.updated = (o["limitsUpdated"] as? Double ?? o["updated"] as? Double).map { Date(timeIntervalSince1970: $0) }
        l.model = o["model"] as? String
        if let r = o["rate_limits"] as? [String: Any] {
            func w(_ k: String) -> Window? {
                guard let x = r[k] as? [String: Any], let p = (x["used_percentage"] as? NSNumber)?.doubleValue else { return nil }
                let reset = (x["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
                var win = Window(percent: p, resetsAt: reset)
                if win.expired { win.percent = 0 }       // the window has reset since Claude Code last reported
                return win
            }
            l.fiveHour = w("five_hour"); l.sevenDay = w("seven_day")
        }
        return l
    }

    /// The account + number shown in the menu bar: the highest live % across accounts.
    func headline() -> (account: Account, window: String, percent: Double)? {
        var best: (Account, String, Double)?
        for a in visibleAccounts {
            guard let l = live(a) else { continue }
            for (n, w) in [("5h", l.fiveHour), ("7d", l.sevenDay)] {
                if let w, best == nil || w.percent > best!.2 { best = (a, n, w.percent) }
            }
        }
        return best.map { (account: $0.0, window: $0.1, percent: $0.2) }
    }

    // MARK: History

    /// Recomputes daily history for every account in the background (cheap; at most every 5 minutes unless forced).
    func refreshHistory(force: Bool = false) {
        if refreshing || demo { return }
        if !force, let l = lastHistoryRefresh, Date().timeIntervalSince(l) < 300 { return }
        refreshing = true
        let accts = visibleAccounts
        Task {
            var out: [String: [Day]] = [:]
            var errs: [String: String] = [:]
            for a in accts {
                switch a.kind {
                case .claudeCode:
                    if let d = a.configDir {
                        out[a.id] = await Task.detached(priority: .utility) { Transcripts.days(configDir: d, lastDays: 35) }.value
                    }
                case .apiOrg:
                    do { out[a.id] = try await AdminAPI.days(account: a.id, lastDays: 30) }
                    catch { errs[a.id] = error.localizedDescription }
                }
            }
            self.history = out
            self.historyError = errs
            self.lastHistoryRefresh = Date()
            self.refreshing = false
            NotificationCenter.default.post(name: Self.didChange, object: nil)
            Log.event("AI usage history refreshed for \(accts.count) account(s)")
        }
    }

    // MARK: API organizations

    /// Validates the key with a 1-day usage request, then stores it in the Keychain.
    func addAPIOrg(name: String, adminKey: String) async -> String? {
        let id = "api-" + UUID().uuidString.prefix(8).lowercased()
        Keychain.set(adminKey, account: id)
        do {
            _ = try await AdminAPI.days(account: id, lastDays: 1)
        } catch {
            Keychain.delete(account: id)
            return error.localizedDescription
        }
        accounts.append(Account(id: id, kind: .apiOrg, name: name.isEmpty ? "API organization" : name))
        save()
        refreshHistory(force: true)
        return nil
    }

    // MARK: Formatting

    nonisolated static func fmt(_ n: Int) -> String {
        switch n {
        case 1_000_000_000...: String(format: "%.1fB", Double(n) / 1e9)
        case 1_000_000...: String(format: "%.1fM", Double(n) / 1e6)
        case 10_000...: String(format: "%.0fK", Double(n) / 1e3)
        case 1_000...: String(format: "%.1fK", Double(n) / 1e3)
        default: "\(n)"
        }
    }

    nonisolated static func until(_ d: Date?) -> String {
        guard let d else { return "" }
        let s = d.timeIntervalSinceNow
        if s <= 0 { return "reset" }
        let h = Int(s) / 3600, m = (Int(s) % 3600) / 60
        if h >= 48 { return "resets in \(h / 24) d" }
        return h > 0 ? "resets in \(h) h \(m) min" : "resets in \(m) min"
    }
}

// MARK: - Claude Code session files → daily tokens

/// Adds up token usage per day and model from Claude Code's local session files
/// (`<config>/projects/**/<session>.jsonl`). The format is internal to Claude Code, so this reads
/// defensively: lines without the expected fields are skipped, and every API request is counted once.
enum Transcripts {
    static func days(configDir: String, lastDays: Int) -> [AIUsage.Day] {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: configDir + "/projects")
        let since = Date().addingTimeInterval(-Double(lastDays) * 86400)
        let dayF = DateFormatter(); dayF.dateFormat = "yyyy-MM-dd"
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let iso2 = ISO8601DateFormatter()
        var days: [String: AIUsage.Day] = [:]
        var seen = Set<String>()
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { return [] }
        for case let url as URL in e where url.pathExtension == "jsonl" {
            guard let mod = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, mod >= since,
                  let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { continue }
            data.withUnsafeBytes { raw in
                var start = 0
                let bytes = raw.bindMemory(to: UInt8.self)
                for i in 0..<bytes.count where bytes[i] == 10 || i == bytes.count - 1 {
                    let end = bytes[i] == 10 ? i : i + 1
                    defer { start = i + 1 }
                    guard end - start > 40 else { continue }
                    let line = Data(bytes: raw.baseAddress! + start, count: end - start)
                    guard line.range(of: Data("\"usage\"".utf8)) != nil,
                          let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          let msg = o["message"] as? [String: Any], let u = msg["usage"] as? [String: Any],
                          let ts = o["timestamp"] as? String, let date = iso.date(from: ts) ?? iso2.date(from: ts), date >= since else { continue }
                    let dedupe = "\(msg["id"] as? String ?? "")|\(o["requestId"] as? String ?? o["uuid"] as? String ?? "")"
                    guard seen.insert(dedupe).inserted else { continue }
                    func n(_ k: String) -> Int { (u[k] as? NSNumber)?.intValue ?? 0 }
                    let t = AIUsage.Tokens(input: n("input_tokens"), output: n("output_tokens"),
                                           cacheWrite: n("cache_creation_input_tokens"), cacheRead: n("cache_read_input_tokens"))
                    guard t.total > 0 else { continue }
                    let model = (msg["model"] as? String).map(prettyModel) ?? "Claude"
                    if model == "<synthetic>" { continue }
                    let key = dayF.string(from: date)
                    var d = days[key] ?? AIUsage.Day(date: key)
                    d.byModel[model] = (d.byModel[model] ?? AIUsage.Tokens()) + t
                    days[key] = d
                }
            }
        }
        // Claude Code's own cost estimate per session (recorded by the status-line bridge).
        let sessPath = "\(AIUsage.liveFolder)/\(AIUsage.key(configDir))-sessions.json"
        if let sd = fm.contents(atPath: sessPath), let sessions = try? JSONSerialization.jsonObject(with: sd) as? [String: [String: Any]] {
            for s in sessions.values {
                guard let day = s["day"] as? String, let cost = s["cost"] as? Double else { continue }
                var d = days[day] ?? AIUsage.Day(date: day)
                d.cost = (d.cost ?? 0) + cost
                d.sessions += 1
                days[day] = d
            }
        }
        return days.values.sorted { $0.date < $1.date }
    }

    /// "claude-opus-5-5-20261101" → "Opus 5.5"
    static func prettyModel(_ id: String) -> String {
        let s = id.lowercased()
        guard s.hasPrefix("claude") else { return id }
        let family = ["opus", "sonnet", "haiku", "fable", "mythos"].first { s.contains($0) }?.capitalized ?? "Claude"
        let parts: [String] = s.components(separatedBy: "-")
        let nums = Array(parts.filter { !$0.isEmpty && $0.allSatisfy(\.isNumber) && $0.count <= 2 }.prefix(2))
        return nums.isEmpty ? family : "\(family) \(nums.joined(separator: "."))"
    }
}

// MARK: - Anthropic Admin API (official Usage API)

enum AdminAPI {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// GET /v1/organizations/usage_report/messages, daily buckets grouped by model.
    /// Docs: https://platform.claude.com/docs/en/manage-claude/usage-cost-api
    static func days(account: String, lastDays: Int) async throws -> [AIUsage.Day] {
        guard let key = Keychain.get(account: account) else { throw Failure(message: "Admin API key missing from Keychain") }
        let cal = Calendar(identifier: .gregorian)
        var utc = cal; utc.timeZone = TimeZone(identifier: "UTC")!
        let end = utc.date(byAdding: .day, value: 1, to: utc.startOfDay(for: Date()))!
        let start = utc.date(byAdding: .day, value: -lastDays, to: end)!
        let iso = ISO8601DateFormatter()
        var days: [String: AIUsage.Day] = [:]
        var page: String?
        repeat {
            var c = URLComponents(string: "https://api.anthropic.com/v1/organizations/usage_report/messages")!
            var q = [URLQueryItem(name: "starting_at", value: iso.string(from: start)), URLQueryItem(name: "ending_at", value: iso.string(from: end)),
                     URLQueryItem(name: "bucket_width", value: "1d"), URLQueryItem(name: "group_by[]", value: "model"),
                     URLQueryItem(name: "limit", value: "31")]
            if let page { q.append(URLQueryItem(name: "page", value: page)) }
            c.queryItems = q
            var req = URLRequest(url: c.url!)
            req.setValue(key, forHTTPHeaderField: "x-api-key")
            req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            req.setValue("MacPanda/\(Config.version) (https://github.com/darshparsanawork/macpanda)", forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 20
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200, let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                let msg = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]).flatMap { ($0["error"] as? [String: Any])?["message"] as? String }
                throw Failure(message: code == 401 || code == 403 ? "The key was rejected. Use an Admin API key (sk-ant-admin…) from Console → Settings → Admin keys."
                                                                   : "Anthropic API error \(code)\(msg.map { ": \($0)" } ?? "")")
            }
            for bucket in o["data"] as? [[String: Any]] ?? [] {
                guard let s = bucket["starting_at"] as? String else { continue }
                let day = String(s.prefix(10))
                var d = days[day] ?? AIUsage.Day(date: day)
                for r in bucket["results"] as? [[String: Any]] ?? [] {
                    func n(_ k: String) -> Int { (r[k] as? NSNumber)?.intValue ?? 0 }
                    let cc = r["cache_creation"] as? [String: Any] ?? [:]
                    let write = ((cc["ephemeral_1h_input_tokens"] as? NSNumber)?.intValue ?? 0) + ((cc["ephemeral_5m_input_tokens"] as? NSNumber)?.intValue ?? 0)
                    let t = AIUsage.Tokens(input: n("uncached_input_tokens"), output: n("output_tokens"), cacheWrite: write, cacheRead: n("cache_read_input_tokens"))
                    let model = (r["model"] as? String).map(Transcripts.prettyModel) ?? "All models"
                    d.byModel[model] = (d.byModel[model] ?? AIUsage.Tokens()) + t
                }
                days[day] = d
            }
            page = (o["has_more"] as? Bool == true) ? o["next_page"] as? String : nil
        } while page != nil
        return days.values.sorted { $0.date < $1.date }
    }
}

// MARK: - Keychain (Admin API keys only)

enum Keychain {
    private static let service = "com.macpanda.ai-usage"

    static func set(_ value: String, account: String) {
        delete(account: account)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecValueData as String: Data(value.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        SecItemAdd(q as CFDictionary, nil)
    }

    static func get(account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete(account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}
