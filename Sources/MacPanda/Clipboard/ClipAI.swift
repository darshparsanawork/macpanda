import AppKit
import ImageIO
#if canImport(FoundationModels)
import FoundationModels
#endif

/// On-device intelligence for the clipboard. Nothing leaves the Mac.
///
/// - **Understanding searches**: Apple's on-device language model (Apple Intelligence, macOS 26+)
///   turns "that python thing from vscode two days ago" into filters + keywords. ~1 s, so it only
///   runs after you pause typing, and only adds to the instant rule-based results.
/// - **Background labels**: a few search keywords per item ("invoice, address, api"), made when the
///   Mac is idle-ish, so a search for "invoice" finds a copied block that never says "invoice".
/// - **Text in images**: copied images are read with Vision (OCR) so you can search for words in them.
/// - **Best match**: for a request like "the otp from my bank" or "my wifi password", the model picks the
///   right item among the top candidates and, if asked for a value inside it, extracts that value
///   (checked to really appear in the item, so nothing is ever made up).
///
/// Every part degrades gracefully: without Apple Intelligence, search uses rules + full-text + embeddings.
@MainActor
final class ClipAI {
    static let shared = ClipAI()

    private var queue: [Int64] = []
    private var working = false

    // MARK: Availability

    /// Apple's on-device model is installed, enabled and ready.
    nonisolated var modelAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    /// Plain-words reason when the model isn't usable.
    var modelStatus: String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return "Apple on-device model ready"
            case .unavailable(let reason): return "Apple Intelligence unavailable (\(reason)). Using rules and full-text search."
            @unknown default: return "Using rules and full-text search"
            }
        }
        #endif
        return "Needs macOS 26 with Apple Intelligence. Using rules and full-text search."
    }

    /// Loads the on-device model ahead of the first search (called when the panel opens), so the
    /// first answer takes ~1 s instead of ~3 s. Cheap if it's already loaded.
    nonisolated func prewarm() {
        #if canImport(FoundationModels)
        guard Prefs.clipboardAI, modelAvailable else { return }
        if #available(macOS 26.0, *) { LanguageModelSession(instructions: "Clipboard search").prewarm() }
        #endif
    }

    // MARK: Query understanding

    struct Understanding: Equatable {
        var kinds: [ClipKind] = []
        var language: String?
        var app: String?
        var daysAgoFrom: Int?
        var daysAgoTo: Int?
        var keywords: [String] = []
    }

    /// Asks the on-device model what a natural-language search means. Returns nil if unavailable or unsure.
    nonisolated func understand(_ query: String) async -> Understanding? {
        #if canImport(FoundationModels)
        guard Prefs.clipboardAI, modelAvailable else { return nil }
        if #available(macOS 26.0, *) {
            let instructions = """
            You turn a person's description of something they copied earlier into a search for their clipboard history.
            Reply with one JSON object and nothing else, with these keys:
            "kinds": array of zero or more of "text","code","link","email","phone","color","number","json","path","image","file";
            "language": programming language name or null; "app": app name it was copied from or null;
            "days_ago_from": integer or null (oldest day, 0 = today); "days_ago_to": integer or null (newest day);
            "keywords": up to 6 lowercase words likely to appear IN the copied content, including synonyms
            (e.g. for "my office address" use ["street","road","floor","address"]).
            Code means source code, commands, config. Do not invent apps or dates that were not mentioned.
            """
            do {
                let session = LanguageModelSession(instructions: instructions)
                let r = try await session.respond(to: query, options: GenerationOptions(sampling: .greedy, maximumResponseTokens: 160))
                return Self.parse(r.content)
            } catch {
                Log.event("clip AI understand failed: \(error.localizedDescription)")
            }
        }
        #endif
        return nil
    }

    /// Extracts the JSON object from a model reply (which may be wrapped in ``` fences).
    nonisolated static func parse(_ reply: String) -> Understanding? {
        guard let a = reply.firstIndex(of: "{"), let b = reply.lastIndex(of: "}") else { return nil }
        guard let o = try? JSONSerialization.jsonObject(with: Data(reply[a...b].utf8)) as? [String: Any] else { return nil }
        var u = Understanding()
        u.kinds = (o["kinds"] as? [String] ?? (o["kind"] as? String).map { [$0] } ?? []).compactMap { ClipKind(rawValue: $0.lowercased()) }
        u.language = (o["language"] as? String).flatMap { $0.isEmpty || $0.lowercased() == "null" ? nil : $0 }
        u.app = (o["app"] as? String).flatMap { $0.isEmpty || $0.lowercased() == "null" ? nil : $0 }
        u.daysAgoFrom = o["days_ago_from"] as? Int ?? o["days_ago"] as? Int
        u.daysAgoTo = o["days_ago_to"] as? Int ?? o["days_ago"] as? Int
        u.keywords = ((o["keywords"] as? [String]) ?? (o["keywords"] as? String).map { $0.components(separatedBy: CharacterSet(charactersIn: ", ")) } ?? [])
            .map { $0.lowercased().trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 2 }
        return u
    }

    // MARK: Background enrichment (OCR for images, keywords for text)

    func enqueue(_ id: Int64) {
        guard !queue.contains(id) else { return }
        queue.append(id)
        if queue.count > 200 { queue.removeFirst(queue.count - 200) }
        pump()
    }

    /// Picks up older items that were never labelled (e.g. after enabling AI), a few at a time.
    func backfill() {
        for c in ClipStore.shared.untagged(limit: 40) { enqueue(c.id) }
    }

    private func pump() {
        guard !working, !queue.isEmpty else { return }
        // Be gentle with the battery: skip AI labels in Low Power Mode (OCR still runs).
        working = true
        let id = queue.removeFirst()
        Task { @MainActor in
            await self.enrich(id)
            self.working = false
            try? await Task.sleep(nanoseconds: self.modelAvailable && Prefs.clipboardAI ? 400_000_000 : 30_000_000)   // spread work out
            self.pump()
        }
    }

    private func enrich(_ id: Int64) async {
        guard let clip = ClipStore.shared.clip(id) else { return }
        if clip.sensitive {   // passwords: searchable by words, but never sent to the model or embedded
            ClipStore.shared.setTags(id, "")
            return
        }
        var text = clip.text
        if clip.kind == .image, text.isEmpty, let f = clip.imageFile,
           let src = CGImageSourceCreateWithURL(ClipStore.imageURL(f) as CFURL, nil),
           let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            let r = await OCR.recognize(img)
            text = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                ClipStore.shared.setText(id, text)
                Log.event("clip \(id): read \(text.count) characters from image")
            }
        }
        var tags = clip.tags ?? ""
        if clip.tags == nil, Prefs.clipboardAI, modelAvailable, !ProcessInfo.processInfo.isLowPowerModeEnabled, text.count >= 24,
           let t = await keywords(for: text, kind: clip.kind, app: clip.appName) {
            tags = t
        }
        ClipStore.shared.setTags(id, tags)   // "" marks "done" so it isn't retried
    }

    nonisolated private func keywords(for text: String, kind: ClipKind, app: String?) async -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let prompt = """
            Clipboard item (\(kind.label)\(app.map { ", copied from \($0)" } ?? "")):
            \(text.prefix(1500))
            """
            do {
                let session = LanguageModelSession(instructions: "Give 3 to 6 lowercase search keywords for this clipboard item: what it is, its topic and purpose (e.g. invoice, address, sql query, error log, otp, meeting link). Reply with the words separated by commas, nothing else.")
                let r = try await session.respond(to: prompt, options: GenerationOptions(sampling: .greedy, maximumResponseTokens: 60))
                let words = r.content.lowercased().components(separatedBy: CharacterSet(charactersIn: ",\n"))
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) }
                    .filter { !$0.isEmpty && $0.count < 30 }
                return words.prefix(6).joined(separator: " ")
            } catch { return nil }
        }
        #endif
        return nil
    }

    // MARK: Best match

    struct Answer: Equatable {
        var clipID: Int64
        /// The exact value to paste (a code, number, address line…), verified to appear in the item.
        var value: String?
    }

    /// Picks the item that best answers the request among `candidates`, and extracts the value asked
    /// for when the request is for something inside an item. Returns nil if unsure or unavailable.
    nonisolated func answer(_ request: String, candidates: [Clip]) async -> Answer? {
        guard !candidates.isEmpty else { return nil }
        // One-time codes need no model: the newest code wins for "otp"/"code" requests.
        let r = request.lowercased()
        if r.range(of: #"\b(otp|code|passcode|verification|2fa|pin)\b"#, options: .regularExpression) != nil,
           let c = candidates.first(where: { $0.code != nil }) {
            return Answer(clipID: c.id, value: c.code)
        }
        #if canImport(FoundationModels)
        guard Prefs.clipboardAI, modelAvailable else { return nil }
        if #available(macOS 26.0, *) {
            let list = candidates.prefix(8).enumerated().map { i, c in
                let body = c.kind == .image ? (c.text.isEmpty ? "(image)" : "image text: " + c.text) : c.text
                let mins = Int(-c.created.timeIntervalSinceNow / 60)
                let when = mins < 60 ? "\(mins) min ago" : mins < 1440 ? "\(mins / 60) h ago" : "\(mins / 1440) days ago"
                let meta = [c.kind.label, c.appName.map { "from \($0)" }, when].compactMap { $0 }.joined(separator: ", ")
                return "[\(i + 1)] (\(meta)) \(String(body.prefix(400)).replacingOccurrences(of: "\n", with: " ⏎ "))"
            }.joined(separator: "\n")
            let instructions = """
            You pick the clipboard item that best matches what the person is looking for.
            Reply with one JSON object and nothing else: {"item": number or null, "value": string or null}.
            "item" is the number of the best item, or null if none fits.
            "value": only if the request asks for a specific piece inside an item (a code, number, password, address,
            email, link, name, amount, ID), copy that piece EXACTLY as it appears in the item; otherwise null.
            Never invent text that is not in the item.
            """
            do {
                let session = LanguageModelSession(instructions: instructions)
                let reply = try await session.respond(to: "Request: \(request)\n\nItems:\n\(list)",
                                                      options: GenerationOptions(sampling: .greedy, maximumResponseTokens: 120))
                return Self.parseAnswer(reply.content, candidates: Array(candidates.prefix(8)))
            } catch {
                Log.event("clip AI answer failed: \(error.localizedDescription)")
            }
        }
        #endif
        return nil
    }

    /// Parses {"item": n, "value": "…"}; drops a value that isn't really in the item.
    nonisolated static func parseAnswer(_ reply: String, candidates: [Clip]) -> Answer? {
        guard let a = reply.firstIndex(of: "{"), let b = reply.lastIndex(of: "}"),
              let o = try? JSONSerialization.jsonObject(with: Data(reply[a...b].utf8)) as? [String: Any] else { return nil }
        let n = (o["item"] as? Int) ?? Int((o["item"] as? String) ?? "")
        guard let n, n >= 1, n <= candidates.count else { return nil }
        let c = candidates[n - 1]
        var value = (o["value"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let v = value {
            // Keep it only if it's really a piece of the item (and use the item's own spelling).
            if !v.isEmpty, v.count < c.text.count, let r = c.text.range(of: v, options: [.caseInsensitive]) { value = String(c.text[r]) }
            else { value = nil }
        }
        return Answer(clipID: c.id, value: value)
    }
}
