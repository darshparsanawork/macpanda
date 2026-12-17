import Foundation
import SQLite3

/// Clipboard history on disk: one SQLite database with a full-text index (FTS5), plus image files.
///
/// Location: ~/Library/Application Support/MacPanda/Clipboard/
///   clips.sqlite   items, pins, metadata, search index
///   images/        PNGs of copied images (and small thumbnails)
///
/// Everything stays on this Mac. Writes are tiny and synchronous (well under a millisecond);
/// the database runs in WAL mode so reads never wait on writes.
@MainActor
final class ClipStore {
    static let shared = ClipStore()

    nonisolated static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacPanda/Clipboard", isDirectory: true)
    }
    nonisolated static var imagesFolder: URL { folder.appendingPathComponent("images", isDirectory: true) }

    private var db: OpaquePointer?
    /// Bumped on every change so open UIs can refresh.
    static let didChange = Notification.Name("MacPandaClipsDidChange")

    /// Test hook: use a throwaway database.
    static var overridePath: URL?

    private init() { open() }

    // MARK: Schema

    private func open() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.imagesFolder, withIntermediateDirectories: true)
        let path = (Self.overridePath ?? Self.folder.appendingPathComponent("clips.sqlite")).path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            Log.event("clipboard db open failed"); db = nil; return
        }
        exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON;")
        exec("""
        CREATE TABLE IF NOT EXISTS clips(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          kind TEXT NOT NULL, text TEXT NOT NULL DEFAULT '', title TEXT NOT NULL DEFAULT '', custom_title TEXT,
          app TEXT, bundle TEXT, source_url TEXT,
          created REAL NOT NULL, first_copied REAL NOT NULL, use_count INTEGER NOT NULL DEFAULT 1,
          pinned INTEGER NOT NULL DEFAULT 0, pin_order REAL NOT NULL DEFAULT 0, sensitive INTEGER NOT NULL DEFAULT 0,
          language TEXT, tags TEXT, image TEXT, img_w INTEGER NOT NULL DEFAULT 0, img_h INTEGER NOT NULL DEFAULT 0,
          bytes INTEGER NOT NULL DEFAULT 0, hash TEXT NOT NULL UNIQUE);
        CREATE INDEX IF NOT EXISTS clips_created ON clips(created DESC);
        CREATE INDEX IF NOT EXISTS clips_pinned ON clips(pinned, pin_order);
        CREATE VIRTUAL TABLE IF NOT EXISTS clips_fts USING fts5(body, title, tags, app, language, tokenize='unicode61 remove_diacritics 2');
        """)
        // v1.7 columns (added in place; existing rows keep working).
        for col in ["facts TEXT", "otp TEXT", "rich BLOB", "rich_type TEXT", "markdown TEXT"] { exec("ALTER TABLE clips ADD COLUMN \(col)", quiet: true) }
        // Substring index (trigram): finds "9876" inside a phone number or "voice" inside "invoice".
        let hadTrigram = tableExists("clips_tri")
        exec("CREATE VIRTUAL TABLE IF NOT EXISTS clips_tri USING fts5(body, tokenize='trigram')")
        // Triggers keep both indexes in step (re-created so older databases pick up new columns).
        let ftsRow = "coalesce(new.custom_title, '') || ' ' || new.title, coalesce(new.tags, '') || ' ' || coalesce(new.facts, ''), coalesce(new.app, '') || ' ' || coalesce(new.source_url, ''), coalesce(new.language, '')"
        let triRow = "substr(new.text || CASE WHEN new.kind = 'file' THEN ' ' || coalesce(new.markdown, '') ELSE '' END, 1, 20000) || ' ' || coalesce(new.custom_title, '') || ' ' || new.title"
        // A text or Markdown file copied in Finder is searchable by what's inside it.
        let ftsBody = "substr(new.text || CASE WHEN new.kind = 'file' THEN ' ' || coalesce(new.markdown, '') ELSE '' END, 1, 50000)"
        exec("""
        DROP TRIGGER IF EXISTS clips_ai; DROP TRIGGER IF EXISTS clips_ad; DROP TRIGGER IF EXISTS clips_au;
        CREATE TRIGGER clips_ai AFTER INSERT ON clips BEGIN
          INSERT INTO clips_fts(rowid, body, title, tags, app, language) VALUES (new.id, \(ftsBody), \(ftsRow));
          INSERT INTO clips_tri(rowid, body) VALUES (new.id, \(triRow));
        END;
        CREATE TRIGGER clips_ad AFTER DELETE ON clips BEGIN
          DELETE FROM clips_fts WHERE rowid = old.id;
          DELETE FROM clips_tri WHERE rowid = old.id;
        END;
        CREATE TRIGGER clips_au AFTER UPDATE OF text, title, custom_title, tags, facts, app, source_url, language, markdown ON clips BEGIN
          DELETE FROM clips_fts WHERE rowid = old.id;
          INSERT INTO clips_fts(rowid, body, title, tags, app, language) VALUES (new.id, \(ftsBody), \(ftsRow));
          DELETE FROM clips_tri WHERE rowid = old.id;
          INSERT INTO clips_tri(rowid, body) VALUES (new.id, \(triRow));
        END;
        """)
        if !hadTrigram {
            exec("INSERT INTO clips_tri(rowid, body) SELECT id, substr(text, 1, 20000) || ' ' || coalesce(custom_title, '') || ' ' || title FROM clips")
        }
    }

    private func tableExists(_ name: String) -> Bool {
        guard let st = Stmt(db, "SELECT 1 FROM sqlite_master WHERE name = ?") else { return false }
        st.bindAll([name])
        return st.step()
    }

    @discardableResult
    private func exec(_ sql: String, quiet: Bool = false) -> Bool {
        var err: UnsafeMutablePointer<CChar>?
        let ok = sqlite3_exec(db, sql, nil, nil, &err) == SQLITE_OK
        if !ok, let err { if !quiet { Log.event("sqlite: \(String(cString: err))") }; sqlite3_free(err) }
        return ok
    }

    // MARK: Statement helpers

    private final class Stmt {
        let s: OpaquePointer
        init?(_ db: OpaquePointer?, _ sql: String) {
            var p: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &p, nil) == SQLITE_OK, let p else { return nil }
            s = p
        }
        deinit { sqlite3_finalize(s) }
        private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        func bind(_ i: Int32, _ v: Any?) {
            switch v {
            case nil: sqlite3_bind_null(s, i)
            case let x as String: sqlite3_bind_text(s, i, x, -1, Stmt.transient)
            case let x as Int: sqlite3_bind_int64(s, i, Int64(x))
            case let x as Int64: sqlite3_bind_int64(s, i, x)
            case let x as Double: sqlite3_bind_double(s, i, x)
            case let x as Bool: sqlite3_bind_int(s, i, x ? 1 : 0)
            case let x as Data: _ = x.withUnsafeBytes { sqlite3_bind_blob(s, i, $0.baseAddress, Int32(x.count), Stmt.transient) }
            default: sqlite3_bind_null(s, i)
            }
        }
        func bindAll(_ values: [Any?]) { for (i, v) in values.enumerated() { bind(Int32(i + 1), v) } }
        func step() -> Bool { sqlite3_step(s) == SQLITE_ROW }
        func run() -> Bool { let r = sqlite3_step(s); return r == SQLITE_DONE || r == SQLITE_ROW }
        func str(_ i: Int32) -> String? { sqlite3_column_text(s, i).map { String(cString: $0) } }
        func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(s, i)) }
        func dbl(_ i: Int32) -> Double { sqlite3_column_double(s, i) }
        func blob(_ i: Int32) -> Data? {
            guard let p = sqlite3_column_blob(s, i) else { return nil }
            return Data(bytes: p, count: Int(sqlite3_column_bytes(s, i)))
        }
    }

    private static let columns = "id, kind, text, title, custom_title, app, bundle, source_url, created, first_copied, use_count, pinned, pin_order, sensitive, language, tags, image, img_w, img_h, bytes, hash, facts, otp, rich_type, markdown"

    private func row(_ st: Stmt) -> Clip {
        Clip(id: Int64(st.int(0)), kind: ClipKind(rawValue: st.str(1) ?? "text") ?? .text, text: st.str(2) ?? "",
             title: st.str(3) ?? "", customTitle: st.str(4), appName: st.str(5), appBundleID: st.str(6), sourceURL: st.str(7),
             created: Date(timeIntervalSince1970: st.dbl(8)), firstCopied: Date(timeIntervalSince1970: st.dbl(9)),
             useCount: st.int(10), pinned: st.int(11) != 0, pinOrder: st.dbl(12), sensitive: st.int(13) != 0,
             language: st.str(14), tags: st.str(15), imageFile: st.str(16), imageWidth: st.int(17), imageHeight: st.int(18),
             bytes: st.int(19), hash: st.str(20) ?? "", facts: st.str(21), code: st.str(22), richType: st.str(23), markdown: st.str(24))
    }

    private func query(_ sql: String, _ args: [Any?] = []) -> [Clip] {
        guard let st = Stmt(db, sql) else { return [] }
        st.bindAll(args)
        var out: [Clip] = []
        while st.step() { out.append(row(st)) }
        return out
    }

    private func notify() { NotificationCenter.default.post(name: Self.didChange, object: nil) }

    // MARK: Writes

    /// Adds a new item, or moves an identical earlier one to the top. Returns the item's id.
    @discardableResult
    func upsert(_ c: Clip) -> Int64? {
        let now = c.created.timeIntervalSince1970
        if let st = Stmt(db, "UPDATE clips SET created = ?, use_count = use_count + 1, app = coalesce(?, app), bundle = coalesce(?, bundle), source_url = coalesce(?, source_url), markdown = coalesce(markdown, ?) WHERE hash = ?") {
            st.bindAll([now, c.appName, c.appBundleID, c.sourceURL, c.markdown, c.hash])
            _ = st.run()
            if sqlite3_changes(db) > 0 {
                notify()
                return id(forHash: c.hash)
            }
        }
        guard let st = Stmt(db, "INSERT INTO clips(kind, text, title, custom_title, app, bundle, source_url, created, first_copied, use_count, pinned, pin_order, sensitive, language, tags, image, img_w, img_h, bytes, hash, facts, otp, rich_type, markdown, rich) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)") else { return nil }
        st.bindAll([c.kind.rawValue, c.text, c.title, c.customTitle, c.appName, c.appBundleID, c.sourceURL, now,
                    c.firstCopied.timeIntervalSince1970, c.useCount, c.pinned, c.pinOrder,
                    c.sensitive, c.language, c.tags, c.imageFile, c.imageWidth, c.imageHeight, c.bytes, c.hash,
                    c.facts, c.code, c.richType, c.markdown, pendingRich])
        pendingRich = nil
        guard st.run() else { return nil }
        notify()
        return sqlite3_last_insert_rowid(db)
    }

    func id(forHash h: String) -> Int64? {
        guard let st = Stmt(db, "SELECT id FROM clips WHERE hash = ?") else { return nil }
        st.bindAll([h])
        return st.step() ? Int64(st.int(0)) : nil
    }

    /// Marks an item as just used (picked from the history): moves it to the top.
    func touch(_ id: Int64) {
        guard let st = Stmt(db, "UPDATE clips SET created = ?, use_count = use_count + 1 WHERE id = ?") else { return }
        st.bindAll([Date().timeIntervalSince1970, id]); _ = st.run(); notify()
    }

    func setPinned(_ id: Int64, _ on: Bool) {
        let order = on ? (maxPinOrder() + 1) : 0
        guard let st = Stmt(db, "UPDATE clips SET pinned = ?, pin_order = ? WHERE id = ?") else { return }
        st.bindAll([on, order, id]); _ = st.run(); notify()
    }

    /// Moves a pinned item up (-1) or down (+1) in the pinned list.
    func movePin(_ id: Int64, by delta: Int) {
        var pins = pinned()
        guard let i = pins.firstIndex(where: { $0.id == id }) else { return }
        let j = min(max(0, i + delta), pins.count - 1)
        guard i != j else { return }
        pins.swapAt(i, j)
        exec("BEGIN")
        for (n, p) in pins.enumerated() {
            if let st = Stmt(db, "UPDATE clips SET pin_order = ? WHERE id = ?") { st.bindAll([Double(n), p.id]); _ = st.run() }
        }
        exec("COMMIT")
        notify()
    }

    private func maxPinOrder() -> Double {
        guard let st = Stmt(db, "SELECT coalesce(max(pin_order), 0) FROM clips WHERE pinned = 1"), st.step() else { return 0 }
        return st.dbl(0)
    }

    func rename(_ id: Int64, _ title: String?) {
        guard let st = Stmt(db, "UPDATE clips SET custom_title = ? WHERE id = ?") else { return }
        st.bindAll([title?.isEmpty == true ? nil : title, id]); _ = st.run(); notify()
    }

    func setTags(_ id: Int64, _ tags: String) {
        guard let st = Stmt(db, "UPDATE clips SET tags = ? WHERE id = ?") else { return }
        st.bindAll([tags, id]); _ = st.run()
    }

    func setText(_ id: Int64, _ text: String) {
        guard let st = Stmt(db, "UPDATE clips SET text = ? WHERE id = ?") else { return }
        st.bindAll([text, id]); _ = st.run(); notify()
    }

    func delete(_ id: Int64) {
        if let c = clip(id), let f = c.imageFile { removeImage(f) }
        guard let st = Stmt(db, "DELETE FROM clips WHERE id = ?") else { return }
        st.bindAll([id]); _ = st.run(); notify()
    }

    /// Deletes all history except pins.
    func clearUnpinned() {
        for c in query("SELECT \(Self.columns) FROM clips WHERE pinned = 0 AND image IS NOT NULL") { if let f = c.imageFile { removeImage(f) } }
        exec("DELETE FROM clips WHERE pinned = 0")
        exec("INSERT INTO clips_fts(clips_fts) VALUES('optimize')")
        exec("INSERT INTO clips_tri(clips_tri) VALUES('optimize')")
        notify()
    }

    /// Keeps history within limits: at most `maxItems` unpinned items, none older than `maxDays`.
    /// Passwords and keys follow the same rules as everything else. Pins are never pruned.
    func prune(maxItems: Int, maxDays: Int) {
        let cutoff = Date().addingTimeInterval(-Double(maxDays) * 86400).timeIntervalSince1970
        let doomed = query("SELECT \(Self.columns) FROM clips WHERE pinned = 0 AND (created < ? OR id NOT IN (SELECT id FROM clips WHERE pinned = 0 ORDER BY created DESC LIMIT ?))",
                           [cutoff, maxItems])
        guard !doomed.isEmpty else { return }
        exec("BEGIN")
        for c in doomed {
            if let f = c.imageFile { removeImage(f) }
            if let st = Stmt(db, "DELETE FROM clips WHERE id = ?") { st.bindAll([c.id]); _ = st.run() }
        }
        exec("COMMIT")
        notify()
    }

    /// Formatting (RTF/HTML) to store with the next `upsert` (kept out of `Clip` to keep lists light).
    var pendingRich: Data?

    func richData(_ id: Int64) -> Data? {
        guard let st = Stmt(db, "SELECT rich FROM clips WHERE id = ?") else { return nil }
        st.bindAll([id])
        return st.step() ? st.blob(0) : nil
    }

    /// Puts back items deleted a moment ago (Undo). Keeps their ids, pins and dates.
    func restore(_ clips: [Clip], rich: [Int64: Data]) {
        exec("BEGIN")
        for c in clips {
            guard let st = Stmt(db, "INSERT OR IGNORE INTO clips(id, kind, text, title, custom_title, app, bundle, source_url, created, first_copied, use_count, pinned, pin_order, sensitive, language, tags, image, img_w, img_h, bytes, hash, facts, otp, rich_type, markdown, rich) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)") else { continue }
            st.bindAll([c.id, c.kind.rawValue, c.text, c.title, c.customTitle, c.appName, c.appBundleID, c.sourceURL,
                        c.created.timeIntervalSince1970, c.firstCopied.timeIntervalSince1970, c.useCount, c.pinned, c.pinOrder,
                        c.sensitive, c.language, c.tags, c.imageFile, c.imageWidth, c.imageHeight, c.bytes, c.hash,
                        c.facts, c.code, c.richType, c.markdown, rich[c.id]])
            _ = st.run()
        }
        exec("COMMIT")
        notify()
    }

    /// Deletes rows but keeps image files for a possible Undo; `purgeImages` removes them later.
    func deleteKeepingFiles(_ ids: [Int64]) {
        exec("BEGIN")
        for id in ids { if let st = Stmt(db, "DELETE FROM clips WHERE id = ?") { st.bindAll([id]); _ = st.run() } }
        exec("COMMIT")
        notify()
    }

    func purgeImages(_ files: [String]) { files.forEach(removeImage) }

    func clips(_ ids: [Int64]) -> [Clip] {
        guard !ids.isEmpty else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: query("SELECT \(Self.columns) FROM clips WHERE id IN (" + ids.map(String.init).joined(separator: ",") + ")").map { ($0.id, $0) })
        return ids.compactMap { byID[$0] }
    }

    /// Substring search (trigram index), each part ≥ 3 characters, all must appear.
    func searchSubstrings(_ parts: [String], filter f: Filter) -> [Clip] {
        let terms = parts.filter { $0.count >= 3 }.map { "\"" + $0.replacingOccurrences(of: "\"", with: "") + "\"" }
        guard !terms.isEmpty, let st = Stmt(db, "SELECT rowid FROM clips_tri WHERE clips_tri MATCH ? LIMIT 400") else { return [] }
        st.bindAll([terms.joined(separator: " AND ")])
        var ids: [Int64] = []
        while st.step() { ids.append(Int64(st.int(0))) }
        guard !ids.isEmpty else { return [] }
        var g = f
        g.fts = nil
        g.ids = ids
        return search(g)
    }

    // MARK: Reads

    func clip(_ id: Int64) -> Clip? { query("SELECT \(Self.columns) FROM clips WHERE id = ?", [id]).first }

    func pinned() -> [Clip] { query("SELECT \(Self.columns) FROM clips WHERE pinned = 1 ORDER BY pin_order") }

    func recent(limit: Int = 200, kinds: [ClipKind]? = nil, includePinned: Bool = false) -> [Clip] {
        var sql = "SELECT \(Self.columns) FROM clips WHERE 1=1"
        if !includePinned { sql += " AND pinned = 0" }
        if let kinds, !kinds.isEmpty { sql += " AND kind IN (" + kinds.map { "'\($0.rawValue)'" }.joined(separator: ",") + ")" }
        sql += " ORDER BY created DESC LIMIT \(limit)"
        return query(sql)
    }

    var count: Int {
        guard let st = Stmt(db, "SELECT count(*) FROM clips"), st.step() else { return 0 }
        return st.int(0)
    }

    /// Filtered + ranked search. `fts` is an FTS5 MATCH expression (may be nil for filter-only queries).
    struct Filter {
        var fts: String?
        var kinds: [ClipKind] = []
        var from: Date?
        var to: Date?
        var apps: [String] = []          // matched case-insensitively against app name
        var language: String?
        var pinnedOnly = false
        var limit = 200
        /// Restrict to these ids (from another index).
        var ids: [Int64]? = nil
    }

    func search(_ f: Filter) -> [Clip] {
        var sql: String
        var args: [Any?] = []
        if let fts = f.fts, !fts.isEmpty {
            // bm25 weights: body, title, tags, app, language
            sql = "SELECT \(Self.columns.split(separator: ",").map { "c." + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")), bm25(clips_fts, 1.0, 4.0, 3.0, 2.0, 2.0) AS r FROM clips_fts JOIN clips c ON c.id = clips_fts.rowid WHERE clips_fts MATCH ?"
            args.append(fts)
        } else {
            sql = "SELECT \(Self.columns.split(separator: ",").map { "c." + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")), 0 AS r FROM clips c WHERE 1=1"
        }
        if !f.kinds.isEmpty { sql += " AND c.kind IN (" + f.kinds.map { "'\($0.rawValue)'" }.joined(separator: ",") + ")" }
        if let from = f.from { sql += " AND c.created >= ?"; args.append(from.timeIntervalSince1970) }
        if let to = f.to { sql += " AND c.created < ?"; args.append(to.timeIntervalSince1970) }
        if !f.apps.isEmpty {
            sql += " AND (" + f.apps.map { _ in "lower(coalesce(c.app,'')) LIKE ?" }.joined(separator: " OR ") + ")"
            args += f.apps.map { "%\($0.lowercased())%" }
        }
        if let lang = f.language { sql += " AND lower(coalesce(c.language,'')) = ?"; args.append(lang.lowercased()) }
        if f.pinnedOnly { sql += " AND c.pinned = 1" }
        if let ids = f.ids { sql += " AND c.id IN (" + (ids.isEmpty ? "-1" : ids.map(String.init).joined(separator: ",")) + ")" }
        // Rank: text relevance first, then recency (a match from today beats a same-score one from last month).
        sql += f.fts == nil ? " ORDER BY c.pinned DESC, c.created DESC" : " ORDER BY r + (julianday('now') - julianday(c.created, 'unixepoch')) * 0.02 ASC"
        sql += " LIMIT \(f.limit)"
        return query(sql, args)
    }

    /// Distinct app names seen in history (for "from Slack" style queries).
    func knownApps() -> [String] {
        guard let st = Stmt(db, "SELECT DISTINCT app FROM clips WHERE app IS NOT NULL") else { return [] }
        var out: [String] = []
        while st.step() { if let a = st.str(0) { out.append(a) } }
        return out
    }

    /// Items without AI tags yet (newest first), for background tagging.
    func untagged(limit: Int) -> [Clip] {
        query("SELECT \(Self.columns) FROM clips WHERE tags IS NULL AND kind IN ('text','code','json','link','image','email','path') ORDER BY created DESC LIMIT ?", [limit])
    }

    // MARK: Images

    nonisolated static func imageURL(_ file: String) -> URL { imagesFolder.appendingPathComponent(file) }
    nonisolated static func thumbURL(_ file: String) -> URL { imagesFolder.appendingPathComponent("t_" + file) }

    private func removeImage(_ file: String) {
        try? FileManager.default.removeItem(at: Self.imageURL(file))
        try? FileManager.default.removeItem(at: Self.thumbURL(file))
    }

    /// Bytes used on disk by the history (database + images).
    func diskUsage() -> Int {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: Self.folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total = 0
        for case let u as URL in e { total += (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        return total
    }
}
