import Foundation

/// Decides what a piece of copied text is (code, link, email, color…), which language code is in,
/// whether it looks like a secret, and a one-line title. Pure functions; fast enough to run on
/// every copy (well under a millisecond for normal text).
enum ClipClassifier {
    struct Result: Equatable {
        var kind: ClipKind
        var language: String?
        var sensitive: Bool
        var title: String
    }

    static func classify(_ raw: String) -> Result {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let sensitive = looksSecret(s)
        let title = makeTitle(s)
        let single = !s.contains("\n")

        if single, let k = singleLineKind(s) { return Result(kind: k, language: nil, sensitive: sensitive, title: title) }
        if looksJSON(s) { return Result(kind: .json, language: "JSON", sensitive: sensitive, title: title) }
        if MarkdownKit.looksLikeMarkdown(s) { return Result(kind: .markdown, language: "Markdown", sensitive: sensitive, title: title) }
        if let lang = codeLanguage(s) { return Result(kind: .code, language: lang, sensitive: sensitive, title: title) }
        return Result(kind: .text, language: nil, sensitive: sensitive, title: title)
    }

    // MARK: Single-line kinds

    private static let emailRx = try! NSRegularExpression(pattern: #"^[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}$"#, options: .caseInsensitive)
    private static let phoneRx = try! NSRegularExpression(pattern: #"^\+?[0-9][0-9 ()\-.]{6,18}[0-9]$"#)
    private static let hexColorRx = try! NSRegularExpression(pattern: #"^#?([0-9a-f]{3}|[0-9a-f]{6}|[0-9a-f]{8})$"#, options: .caseInsensitive)
    private static let fnColorRx = try! NSRegularExpression(pattern: #"^(rgb|rgba|hsl|hsla)\(\s*[0-9.%,\s/]+\)$"#, options: .caseInsensitive)
    private static let numberRx = try! NSRegularExpression(pattern: #"^[-+]?[$€£₹]?\s?[0-9][0-9,]*(\.[0-9]+)?\s?%?$"#)

    private static func matches(_ rx: NSRegularExpression, _ s: String) -> Bool {
        rx.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    private static func singleLineKind(_ s: String) -> ClipKind? {
        if s.count > 2048 { return nil }
        if let u = URL(string: s), let scheme = u.scheme?.lowercased(), ["http", "https", "ftp", "mailto"].contains(scheme), u.host != nil || scheme == "mailto" {
            return .link
        }
        if matches(emailRx, s) { return .email }
        if matches(hexColorRx, s), s.hasPrefix("#") || s.count == 6 && s.range(of: "[a-f]", options: [.regularExpression, .caseInsensitive]) != nil { return .color }
        if matches(fnColorRx, s) { return .color }
        if matches(phoneRx, s), s.filter(\.isNumber).count >= 7 { return .phone }
        if matches(numberRx, s) { return .number }
        if s.hasPrefix("/") || s.hasPrefix("~/"), !s.contains(" ") || FileManager.default.fileExists(atPath: (s as NSString).expandingTildeInPath),
           s.split(separator: "/").count >= 1, !s.contains("//") { return .path }
        return nil
    }

    private static func looksJSON(_ s: String) -> Bool {
        guard let f = s.first, f == "{" || f == "[", let l = s.last, l == "}" || l == "]", s.count < 2_000_000 else { return false }
        return (try? JSONSerialization.jsonObject(with: Data(s.utf8), options: [.fragmentsAllowed])) != nil
    }

    // MARK: Code detection

    /// Scored signals per language. A text is code when its best score clears a threshold that
    /// grows with length, so a sentence with one "{" doesn't count, but 3 lines of Swift do.
    private static let signals: [(lang: String, patterns: [String])] = [
        ("Swift", [#"\b(func|let|var|guard|struct|enum|extension|protocol)\s"#, #"\bimport (SwiftUI|Foundation|AppKit|UIKit)\b"#, #"@(MainActor|State|Published|objc)\b"#, #"->\s*[A-Z]\w*"#]),
        ("Python", [#"^\s*def \w+\(.*\):"#, #":[ \t]*\n[ \t]+\S"#, #"\b(None|True|False|elif|lambda)\b"#, #"^\s*(import|from) [\w.]+( import)?"#, #"^\s*class \w+(\(.*\))?:"#, #"\bself\.\w+"#, #"^\s*(if|for|while|with|elif) .*:\s*$"#, #"\bprint\("#]),
        ("JavaScript", [#"\b(const|let) \w+ = "#, #"=>\s*[{(]"#, #"\bfunction\s*\w*\("#, #"console\.log\("#, #"\b(require|import)\(?['"]"#, #"\bexport (default|const|function)\b"#]),
        ("TypeScript", [#":\s*(string|number|boolean|any)\b"#, #"\binterface \w+\s*\{"#, #"\btype \w+ = "#, #"<[A-Z]\w*>"#]),
        ("HTML", [#"<(div|span|html|body|head|script|a|p|img)[\s>]"#, #"</\w+>"#]),
        ("CSS", [#"^\s*[.#]?[\w-]+\s*\{"#, #"^\s*[\w-]+:\s*[^;]+;\s*$"#]),
        ("SQL", [#"(?i)\bselect\b.+\bfrom\b"#, #"(?i)\b(insert into|update \w+ set|delete from|create table|alter table)\b"#, #"(?i)\b(where|join|group by|order by)\b"#]),
        ("Shell", [#"^\s*(sudo |brew |npm |git |cd |ls |curl |echo |export |chmod |mkdir |docker |kubectl |pip )"#, #"\|\s*(grep|awk|sed|xargs|jq)\b"#, #"^#!/bin/(ba|z)?sh"#, #"\$\{?\w+\}?"#]),
        ("Go", [#"\bfunc \w+\(.*\)\s*[\w*\[\]]*\s*\{"#, #"\bpackage \w+"#, #":= "#, #"\bfmt\.\w+\("#]),
        ("Rust", [#"\bfn \w+\("#, #"\blet mut \w+"#, #"\bimpl\b"#, #"::\w+"#, #"\bpub (fn|struct|enum)\b"#]),
        ("Java/Kotlin", [#"\b(public|private|protected) (static )?(class|void|fun|val)\b"#, #"System\.out\.print"#, #"\bfun \w+\("#]),
        ("C/C++", [#"#include\s*[<"]"#, #"\bint main\("#, #"\bstd::\w+"#, #"\bprintf\("#]),
        ("YAML", [#"^\s*[\w-]+:\s*$"#, #"^\s*- [\w-]+:\s"#, #"^(apiVersion|kind|services|name):"#]),
        ("Ruby", [#"^\s*def \w+"#, #"^\s*end\s*$"#, #"\bputs\b"#, #"do \|\w+\|"#]),
        ("PHP", [#"<\?php"#, #"\$\w+\s*="#, #"->\w+\("#]),
    ]

    private static let compiled: [(String, [NSRegularExpression])] = signals.map { s in
        (s.lang, s.patterns.compactMap { try? NSRegularExpression(pattern: $0, options: [.anchorsMatchLines]) })
    }

    /// One-line terminal commands ("brew install ffmpeg", "git push origin main").
    private static let commandRx = try! NSRegularExpression(pattern: #"^\s*(\$ )?(sudo|brew|npm|npx|yarn|pnpm|bun|git|cd|ls|curl|wget|echo|export|chmod|chown|mkdir|docker|kubectl|pip3?|python3?|node|swift|make|ssh|scp|rsync|rm|cp|mv|cat|grep|ffmpeg|open|defaults|launchctl|xcode-select|gh|terraform|aws|gcloud)\s+\S"#)

    static func codeLanguage(_ s: String) -> String? {
        let sample = String(s.prefix(6000))
        if !sample.contains("\n"), sample.count < 400, matches(commandRx, sample) { return "Shell" }
        let lines = sample.split(separator: "\n", omittingEmptySubsequences: true)
        let range = NSRange(sample.startIndex..., in: sample)
        var best: (String, Int) = ("", 0)
        for (lang, rxs) in compiled {
            var score = 0
            for rx in rxs { score += min(3, rx.numberOfMatches(in: sample, range: range)) }
            if score > best.1 { best = (lang, score) }
        }
        // Generic code shape: brackets/semicolons at line ends, indentation.
        let shaped = lines.filter { l in
            let t = l.trimmingCharacters(in: .whitespaces)
            return t.hasSuffix(";") || t.hasSuffix("{") || t.hasSuffix("}") || t.hasSuffix(")") || l.hasPrefix("    ") || l.hasPrefix("\t")
        }.count
        let shapeScore = lines.isEmpty ? 0 : Int(Double(shaped) / Double(lines.count) * 4)
        let proseWords = sample.split(whereSeparator: { $0 == " " || $0 == "\n" }).count
        let threshold = lines.count <= 1 ? 3 : 2
        guard best.1 + shapeScore >= threshold else { return nil }
        // Mostly-prose texts (long sentences, few symbols) aren't code even with a keyword or two.
        let symbols = sample.filter { "{}();=<>[]$#:".contains($0) }.count
        if proseWords > 40 && Double(symbols) / Double(max(1, sample.count)) < 0.01 && best.1 < 4 { return nil }
        return best.1 >= 2 ? best.0 : "Code"
    }

    // MARK: Secrets

    private static let secretRx: [NSRegularExpression] = [
        #"\bsk-(ant-|proj-|live_|test_)?[A-Za-z0-9_\-]{20,}"#,      // OpenAI / Anthropic / Stripe style keys
        #"\bgh[pousr]_[A-Za-z0-9]{30,}"#,                         // GitHub tokens
        #"\bxox[abpr]-[A-Za-z0-9-]{10,}"#,                        // Slack
        #"\bAKIA[0-9A-Z]{16}\b"#,                                 // AWS access key
        #"\bAIza[0-9A-Za-z_\-]{35}\b"#,                           // Google API key
        #"\beyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}"#,  // JWT
        #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
        #"(?i)\b(password|passwd|secret|api[_-]?key|token)\s*[:=]\s*\S{6,}"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    static func looksSecret(_ s: String) -> Bool {
        let sample = String(s.prefix(4000))
        let r = NSRange(sample.startIndex..., in: sample)
        if secretRx.contains(where: { $0.firstMatch(in: sample, range: r) != nil }) { return true }
        // A single random-looking token (high entropy, mixed classes, no spaces), e.g. a generated password.
        if !sample.contains(" "), !sample.contains("\n"), (12...128).contains(sample.count), !sample.contains("/"), !sample.contains(".") {
            let classes = [sample.contains(where: \.isUppercase), sample.contains(where: \.isLowercase),
                           sample.contains(where: \.isNumber), sample.contains(where: { !$0.isLetter && !$0.isNumber })].filter { $0 }.count
            if classes >= 3 && entropy(sample) > 3.5 { return true }
        }
        return false
    }

    private static func entropy(_ s: String) -> Double {
        var counts: [Character: Int] = [:]
        for c in s { counts[c, default: 0] += 1 }
        let n = Double(s.count)
        return counts.values.reduce(0) { $0 - (Double($1) / n) * log2(Double($1) / n) }
    }

    // MARK: Title

    static func makeTitle(_ s: String) -> String {
        let first = s.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? s
        let t = first.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\t", with: " ")
        return t.count > 140 ? String(t.prefix(140)) + "…" : t
    }
}
