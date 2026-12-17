import AppKit
import ImageIO
import NaturalLanguage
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
/// - **Similarity fallback**: when nothing matches by words, Apple's sentence embeddings rank by meaning.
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
                let r = try await session.respond(to: query)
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
            try? await Task.sleep(nanoseconds: 400_000_000)   // spread work out
            self.pump()
        }
    }

    private func enrich(_ id: Int64) async {
        guard let clip = ClipStore.shared.clip(id), !clip.sensitive else { return }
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
        var tags = ""
        if Prefs.clipboardAI, modelAvailable, !ProcessInfo.processInfo.isLowPowerModeEnabled, text.count >= 24,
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
                let r = try await session.respond(to: prompt)
                let words = r.content.lowercased().components(separatedBy: CharacterSet(charactersIn: ",\n"))
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) }
                    .filter { !$0.isEmpty && $0.count < 30 }
                return words.prefix(6).joined(separator: " ")
            } catch { return nil }
        }
        #endif
        return nil
    }

    // MARK: Meaning-based fallback

    private lazy var embedding = NLEmbedding.sentenceEmbedding(for: .english)

    /// Ranks recent items by meaning when no words match. Cheap: ~0.1 ms per item.
    func similar(to query: String, among clips: [Clip], limit: Int = 20) -> [Clip] {
        guard let e = embedding, let q = e.vector(for: query.lowercased()) else { return [] }
        func cos(_ a: [Double], _ b: [Double]) -> Double {
            var d = 0.0, na = 0.0, nb = 0.0
            for i in 0..<min(a.count, b.count) { d += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
            return d / max(1e-9, sqrt(na) * sqrt(nb))
        }
        let scored: [(Clip, Double)] = clips.compactMap { c in
            guard !c.sensitive else { return nil }
            let s = [c.displayTitle, c.tags ?? "", String(c.text.prefix(300))].joined(separator: " ").lowercased()
            guard let v = e.vector(for: s) else { return nil }
            return (c, cos(q, v))
        }
        return scored.filter { $0.1 > 0.35 }.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }
}
