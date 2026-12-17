import AppKit

/// Turns what you type into a clipboard search.
///
/// Stage 1 (instant, every keystroke): rules understand time ("yesterday", "2 days ago", "last
/// week", "this morning", "monday"), kinds ("code", "link", "screenshot", "email"…), languages
/// ("python", "sql"…), apps ("from slack", "vscode") and "pinned". The rest are words, matched with
/// full-text search (prefix matching, ranked by relevance + recency).
/// Stage 2 (after you pause, if Apple's on-device model is available): `ClipAI.understand` adds
/// synonyms and anything the rules missed. Stage 3: if still nothing, similarity by meaning.
enum ClipSearch {
    struct Parsed: Equatable {
        var filter = ClipStore.Filter()
        var words: [String] = []
        /// Human-readable chips describing what was understood ("Code", "2 days ago", "from Slack").
        var understood: [String] = []
        static func == (a: Parsed, b: Parsed) -> Bool { a.words == b.words && a.understood == b.understood }
    }

    // MARK: Vocabulary

    static let kindWords: [String: [ClipKind]] = [
        "code": [.code, .json], "snippet": [.code, .json], "function": [.code], "script": [.code], "command": [.code],
        "commands": [.code], "query": [.code], "json": [.json], "config": [.code, .json],
        "link": [.link], "links": [.link], "url": [.link], "urls": [.link], "website": [.link], "site": [.link], "webpage": [.link], "page": [.link],
        "image": [.image], "images": [.image], "screenshot": [.image], "screenshots": [.image], "photo": [.image], "picture": [.image], "pic": [.image],
        "email": [.email], "emails": [.email], "phone": [.phone], "number": [.number, .phone], "color": [.color], "colour": [.color], "hex": [.color],
        "markdown": [.markdown], "readme": [.markdown, .file],
        "file": [.file], "files": [.file], "folder": [.file, .path], "document": [.file], "pdf": [.file], "path": [.path],
    ]

    /// Query word → language name as stored by `ClipClassifier`.
    static let languageWords: [String: String] = [
        "swift": "Swift", "python": "Python", "py": "Python", "javascript": "JavaScript", "js": "JavaScript", "node": "JavaScript",
        "typescript": "TypeScript", "ts": "TypeScript", "html": "HTML", "css": "CSS", "sql": "SQL", "bash": "Shell", "shell": "Shell",
        "zsh": "Shell", "terminal": "Shell", "go": "Go", "golang": "Go", "rust": "Rust", "java": "Java/Kotlin", "kotlin": "Java/Kotlin",
        "c++": "C/C++", "cpp": "C/C++", "yaml": "YAML", "yml": "YAML", "ruby": "Ruby", "php": "PHP",
    ]

    /// Common nicknames for apps (matched against the app names actually seen in your history).
    static let appAliases: [String: [String]] = [
        "vscode": ["code", "visual studio code"], "vs code": ["code", "visual studio code"], "chrome": ["google chrome"],
        "iterm": ["iterm2"], "word": ["microsoft word"], "excel": ["microsoft excel"], "outlook": ["microsoft outlook"],
        "teams": ["microsoft teams"], "whatsapp": ["whatsapp"], "notes": ["notes"], "mail": ["mail"], "messages": ["messages"],
    ]

    static let stopWords: Set<String> = [
        "the", "a", "an", "that", "this", "which", "i", "me", "my", "we", "our", "copied", "copy", "pasted", "paste", "from", "in",
        "on", "at", "ago", "some", "about", "with", "was", "were", "earlier", "before", "thing", "stuff", "find", "show", "get", "of",
        "for", "to", "it", "is", "and", "or", "had", "have", "where", "what", "when", "did", "something", "one", "those", "these",
        "recent", "recently", "last", "past", "previous", "like", "please", "us", "you", "your", "there", "back", "around",
    ]

    /// Everyday concepts → words that appear in such items (or that copy-time facts add).
    /// Kept small and precise: each query word matches itself OR these.
    static let concepts: [String: [String]] = [
        "address": ["address", "street", "road", "flat", "apartment", "floor", "nagar", "lane", "avenue"],
        "location": ["address", "street", "road"], "delivery": ["address", "ship"], "shipping": ["address", "ship"], "home": ["address"],
        "office": ["address", "floor"], "bill": ["amount", "invoice", "total"], "cost": ["amount", "price", "total"],
        "price": ["amount", "price"], "total": ["amount", "total"], "payment": ["amount", "paid", "invoice"], "money": ["amount"],
        "otp": ["otp", "passcode"], "2fa": ["otp"], "verification": ["otp", "verification"], "pin": ["otp", "pin"],
        "meeting": ["zoom", "meet", "teams", "webex", "calendly"], "call": ["zoom", "meet", "teams", "phone"],
        "zoom": ["zoom"], "flight": ["flight", "pnr", "airline", "boarding"], "ticket": ["flight", "pnr", "booking", "ticket"],
        "booking": ["booking", "pnr", "reservation", "flight"], "error": ["error", "exception", "traceback", "failed"],
        "crash": ["error", "exception", "fatal"], "receipt": ["invoice", "receipt"], "invoice": ["invoice", "receipt"],
        "wifi": ["wifi", "wi-fi", "ssid", "password"], "password": ["password"], "token": ["token", "key", "secret"],
        "apikey": ["key", "token", "sk"], "phone": ["phone"], "mobile": ["phone"], "number": ["phone"],
    ]

    static let numberWords: [String: Int] = ["one": 1, "a": 1, "an": 1, "two": 2, "couple": 2, "three": 3, "few": 3, "four": 4, "five": 5,
                                             "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10]

    // MARK: Parsing

    static func parse(_ raw: String, knownApps: [String], now: Date = Date(), calendar: Calendar = .current) -> Parsed {
        var p = Parsed()
        var q = " " + raw.lowercased().replacingOccurrences(of: "\u{2019}", with: "'") + " "
        let startOfToday = calendar.startOfDay(for: now)
        func day(_ n: Int) -> Date { calendar.date(byAdding: .day, value: -n, to: startOfToday)! }
        func eat(_ pattern: String) -> [String]? {
            guard let rx = try? NSRegularExpression(pattern: pattern),
                  let m = rx.firstMatch(in: q, range: NSRange(q.startIndex..., in: q)) else { return nil }
            let groups = (0..<m.numberOfRanges).map { i -> String in
                guard let r = Range(m.range(at: i), in: q) else { return "" }
                return String(q[r])
            }
            if let r = Range(m.range, in: q) { q.replaceSubrange(r, with: " ") }
            return groups
        }

        // --- Time ---
        let num = #"(\d+|one|a|an|two|couple|three|few|four|five|six|seven|eight|nine|ten)"#
        func n(_ s: String) -> Int { Int(s) ?? numberWords[s] ?? 1 }
        if eat(#"\b(just now|a moment ago|minutes? ago)\b"#) != nil {
            p.filter.from = now.addingTimeInterval(-3600); p.understood.append("last hour")
        } else if let g = eat(#"\b"# + num + #"\s+(?:of\s+)?(minutes?|mins?|hours?|hrs?)\s+ago\b"#) {
            let k = n(g[1]), secs = g[2].hasPrefix("m") ? 60.0 : 3600.0
            p.filter.from = now.addingTimeInterval(-Double(k + 1) * secs)
            p.understood.append("\(k) \(secs == 60 ? "min" : "h") ago")
        } else if let g = eat(#"\b"# + num + #"\s+(?:of\s+)?days?\s+ago\b"#) {
            let k = n(g[1])
            p.filter.from = day(k + 1); p.filter.to = day(max(0, k - 1)).addingTimeInterval(86400)
            p.understood.append(k == 1 ? "yesterday-ish" : "\(k) days ago")
        } else if let g = eat(#"\b"# + num + #"\s+weeks?\s+ago\b"#) {
            let k = n(g[1])
            p.filter.from = day(7 * k + 4); p.filter.to = day(max(0, 7 * k - 4))
            p.understood.append("\(k) week\(k == 1 ? "" : "s") ago")
        } else if eat(#"\byesterday\b"#) != nil {
            p.filter.from = day(1); p.filter.to = startOfToday; p.understood.append("yesterday")
        } else if eat(#"\b(this morning)\b"#) != nil {
            p.filter.from = startOfToday; p.filter.to = startOfToday.addingTimeInterval(12 * 3600); p.understood.append("this morning")
        } else if eat(#"\b(today|tonight|this evening|this afternoon)\b"#) != nil {
            p.filter.from = startOfToday; p.understood.append("today")
        } else if eat(#"\b(last|past|this|previous)\s+week\b"#) != nil {
            p.filter.from = day(7); p.understood.append("past week")
        } else if eat(#"\b(last|past|this|previous)\s+month\b"#) != nil {
            p.filter.from = day(31); p.understood.append("past month")
        } else if let g = eat(#"\b(?:on\s+|last\s+)?(monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b"#) {
            let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
            if let target = names.firstIndex(of: g[1]) {
                let today = calendar.component(.weekday, from: now) - 1
                var back = (today - target + 7) % 7
                if back == 0 { back = 7 }
                p.filter.from = day(back); p.filter.to = day(back - 1)
                p.understood.append(g[1].capitalized)
            }
        }

        // --- Pinned ---
        if eat(#"\b(pinned|pins|pin|saved|favourites?|favorites?)\b"#) != nil { p.filter.pinnedOnly = true; p.understood.append("Pinned") }

        // --- Apps: "from X" / "in X", or any known app name or alias ---
        let apps = knownApps.map { ($0, $0.lowercased()) }.sorted { $0.1.count > $1.1.count }
        for (alias, targets) in appAliases where q.contains(" \(alias) ") {
            if let hit = apps.first(where: { a in targets.contains(a.1) || a.1.contains(alias) }) {
                p.filter.apps.append(hit.0); p.understood.append("from \(hit.0)")
                q = q.replacingOccurrences(of: " \(alias) ", with: " ")
            }
        }
        for (name, lower) in apps where lower.count >= 3 && q.contains(" \(lower) ") && !p.filter.apps.contains(name) {
            p.filter.apps.append(name); p.understood.append("from \(name)")
            q = q.replacingOccurrences(of: " \(lower) ", with: " ")
        }

        // --- Words: languages, kinds, the rest ---
        var kinds: [ClipKind] = []
        for token in q.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "?" || $0 == "!" }).map(String.init) {
            let t = token.trimmingCharacters(in: .punctuationCharacters.subtracting(CharacterSet(charactersIn: "+#@.")))
            guard !t.isEmpty else { continue }
            if let lang = languageWords[t] {
                p.filter.language = lang
                if !kinds.contains(.code) { kinds.append(.code) }
                p.understood.append(lang)
                continue
            }
            if let ks = kindWords[t] {
                for k in ks where !kinds.contains(k) { kinds.append(k) }
                p.understood.append(ks[0].label)
                continue
            }
            if stopWords.contains(t) || numberWords[t] != nil { continue }
            p.words.append(t)
        }
        p.filter.kinds = kinds
        p.understood = p.understood.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        p.filter.fts = ftsExpression(p.words, any: false)
        return p
    }

    /// FTS5 MATCH expression: each word as a quoted prefix ("word"*), widened with its everyday
    /// concept words ("delivery" → ("delivery"* OR "address"* OR "ship"*)), all AND-ed (or OR-ed).
    static func ftsExpression(_ words: [String], any: Bool) -> String? {
        func q(_ w: String) -> String? {
            let c = w.replacingOccurrences(of: "\"", with: "")
            return c.isEmpty ? nil : "\"\(c)\"*"
        }
        let groups: [String] = words.compactMap { w in
            guard let own = q(w) else { return nil }
            // Concept words only count inside the item (body, title, labels), never the app's name
            // ("code" must not match everything copied from VS Code, which is called "Code").
            let extra = (concepts[w] ?? []).filter { $0 != w }.compactMap(q).map { "{body title tags}: " + $0 }
            return extra.isEmpty ? own : "(" + ([own] + extra).joined(separator: " OR ") + ")"
        }
        // Explicit AND: FTS5 doesn't allow an implicit AND next to a parenthesised group.
        return groups.isEmpty ? nil : groups.joined(separator: any ? " OR " : " AND ")
    }

    /// Merges what the on-device model understood into a rule-parsed query (rules win on conflicts).
    static func merge(_ p: Parsed, _ u: ClipAI.Understanding, knownApps: [String], now: Date = Date(), calendar: Calendar = .current) -> Parsed {
        var m = p
        if m.filter.kinds.isEmpty, !u.kinds.isEmpty { m.filter.kinds = u.kinds; m.understood += u.kinds.map(\.label) }
        if m.filter.language == nil, let l = u.language, let mapped = languageWords[l.lowercased()] {
            m.filter.language = mapped; m.understood.append(mapped)
            if !m.filter.kinds.contains(.code) { m.filter.kinds.append(.code) }
        }
        if m.filter.apps.isEmpty, let a = u.app?.lowercased(),
           let hit = knownApps.first(where: { $0.lowercased().contains(a) || a.contains($0.lowercased()) || (appAliases[a]?.contains($0.lowercased()) ?? false) }) {
            m.filter.apps = [hit]; m.understood.append("from \(hit)")
        }
        if m.filter.from == nil, let from = u.daysAgoFrom {
            let start = calendar.startOfDay(for: now)
            m.filter.from = calendar.date(byAdding: .day, value: -(from + 1), to: start)
            // days_ago_to is the newest day included: the window ends at the end of that day.
            if let to = u.daysAgoTo { m.filter.to = calendar.date(byAdding: .day, value: -max(0, to) + 1, to: start) }
            m.understood.append(from == 0 ? "today" : "\(from) day\(from == 1 ? "" : "s") ago")
        }
        let extra = u.keywords.filter { !m.words.contains($0) && !stopWords.contains($0) }
        if !extra.isEmpty || !m.words.isEmpty {
            // Original words OR the model's synonyms: broadens recall, ranking keeps exact hits on top.
            m.filter.fts = ftsExpression(m.words + extra, any: true)
        }
        m.understood = m.understood.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        return m
    }

    // MARK: Running a search

    struct Outcome {
        var clips: [Clip]
        var understood: [String]
        var usedAI = false
        /// Items with only some of the words, when none has them all (shown under "Close matches").
        var related: [Clip] = []
        /// The single best item (and the value to paste from it), when one stands out.
        var answer: ClipAI.Answer?
        /// Spelling the search was corrected to, if it was ("pyhton" → "python").
        var corrected: String?
    }

    private static let codeRequest = try! NSRegularExpression(pattern: #"(?i)\b(otp|code|passcode|verification|2fa)\b"#)

    /// Instant search (rules + full text), with fallbacks so a reasonable query never comes back empty:
    /// whole words → any language → substrings → spelling fixed → any word → meaning.
    @MainActor
    static func run(_ query: String) -> Outcome {
        let store = ClipStore.shared
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return Outcome(clips: store.recent(limit: 300), understood: []) }
        let p = parse(trimmed, knownApps: store.knownApps())
        var clips = store.search(p.filter)
        var corrected: String?
        if clips.isEmpty, p.filter.language != nil {
            // The language guess on a short snippet can be wrong: fall back to all code.
            var f = p.filter; f.language = nil
            clips = store.search(f)
        }
        if clips.isEmpty, !p.words.isEmpty {
            // Inside words and numbers: "9876" in a phone number, "voice" in "invoice".
            clips = store.searchSubstrings(p.words, filter: p.filter)
        }
        if clips.isEmpty, !p.words.isEmpty {
            let fixed = p.words.map { spellingFix($0) ?? $0 }
            if fixed != p.words {
                var f = p.filter; f.fts = ftsExpression(fixed, any: false)
                clips = store.search(f)
                if !clips.isEmpty { corrected = fixed.joined(separator: " ") }
            }
        }
        var out = Outcome(clips: clips, understood: p.understood, corrected: corrected)
        if clips.isEmpty, p.words.count > 1 {
            // No item has every word: show items with some of them, clearly labelled as close matches.
            var f = p.filter; f.fts = ftsExpression(p.words, any: true)
            out.related = store.search(f)
        }
        if let c = corrected { out.understood.insert("“\(c)”", at: 0) }
        // "otp", "the code from the bank": the newest one-time code, instantly.
        if codeRequest.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil,
           let c = (clips + store.recent(limit: 60)).first(where: { $0.code != nil }) {
            out.answer = ClipAI.Answer(clipID: c.id, value: c.code)
            if !out.clips.contains(where: { $0.id == c.id }) { out.clips.insert(c, at: 0) }
        }
        return out
    }

    /// A likely spelling for a word that matches nothing (system dictionary, English).
    @MainActor
    static func spellingFix(_ w: String) -> String? {
        guard w.count >= 4, w.allSatisfy(\.isLetter) else { return nil }
        let r = NSSpellChecker.shared.correction(forWordRange: NSRange(location: 0, length: (w as NSString).length), in: w,
                                                 language: "en", inSpellDocumentWithTag: 0)
        return r.map { $0.lowercased() }.flatMap { $0 == w ? nil : $0 }
    }

    /// The same search refined by the on-device model (call after the user pauses typing),
    /// then the model's pick of the single best item.
    @MainActor
    static func runWithAI(_ query: String) async -> Outcome? {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard trimmed.split(separator: " ").count >= 2, let u = await ClipAI.shared.understand(trimmed) else { return nil }
        let store = ClipStore.shared
        let apps = store.knownApps()
        let m = merge(parse(trimmed, knownApps: apps), u, knownApps: apps)
        var clips = store.search(m.filter)
        if clips.isEmpty, !(m.words + u.keywords).isEmpty {
            clips = store.searchSubstrings(m.words, filter: m.filter)
        }
        var out = Outcome(clips: clips, understood: m.understood, usedAI: true)
        // Candidates for the model's pick: what the AI search found, else what the instant search found.
        let instant = clips.isEmpty ? run(trimmed) : nil
        let pool = Array((instant.map { $0.clips + $0.related } ?? clips).prefix(8))
        out.answer = await ClipAI.shared.answer(trimmed, candidates: pool)
        if let a = out.answer, !out.clips.contains(where: { $0.id == a.clipID }), let c = store.clip(a.clipID) {
            out.clips.insert(c, at: 0)
            out.related.removeAll { $0.id == a.clipID }
        }
        return out
    }
}
