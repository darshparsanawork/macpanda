import AppKit

/// Keeps the structure of copied text: numbered lists, bullets, headings, code blocks, quotes,
/// tables, bold/italic and links.
///
/// Why: when you copy from a web page (a chat answer, a doc, a prompt), list numbers and bullets
/// are drawn by the page, not part of the text, so the plain text on the clipboard loses them.
/// The HTML (or RTF) next to it still has the structure; this rebuilds it:
/// - `plain`: what you'd see, as text — "1. First", "   • nested", blank lines between paragraphs.
/// - `markdown`: the same as Markdown, to paste into editors, prompts, READMEs.
/// It also recognises Markdown you copy, and turns Markdown into HTML to paste it formatted.
enum MarkdownKit {
    struct Converted: Equatable {
        var plain: String
        var markdown: String
        /// Lists, headings, tables or code blocks were found (worth keeping over the bare text).
        var hasStructure: Bool
        var hasLists: Bool
    }

    // MARK: HTML → plain + Markdown

    static func fromHTML(_ html: String) -> Converted? {
        guard html.count <= 3_000_000 else { return nil }
        var b = Builder()
        var skipDepth = 0                     // inside <head>, <style>, <script>, <title>
        var inPre = 0
        var inline: [(tag: String, md: String)] = []
        var linkStarts: [(offset: Int, href: String)] = []   // UTF-8 offsets: indices don't survive appending
        var tableRow: [String] = []
        var cell: String?
        var rowsInTable = 0

        let scanner = HTMLScanner(html)
        while let tok = scanner.next() {
            switch tok {
            case let .text(raw):
                guard skipDepth == 0 else { continue }
                let t = decodeEntities(raw)
                if cell != nil { cell! += t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression); continue }
                b.text(t, preserve: inPre > 0)
            case let .open(name, attrs, selfClosing):
                if ["head", "style", "script", "title", "template", "noscript"].contains(name) { if !selfClosing { skipDepth += 1 }; continue }
                guard skipDepth == 0 else { continue }
                switch name {
                case "br": b.lineBreak()
                case "hr": b.block(); b.raw(md: "---", plain: "———"); b.block()
                case "p", "div", "section", "article", "header", "footer", "main", "aside", "figure", "dl", "dt", "dd": b.block()
                case "h1", "h2", "h3", "h4", "h5", "h6":
                    b.block(blank: true); b.structure = true
                    b.raw(md: String(repeating: "#", count: Int(String(name.last!)) ?? 1) + " ", plain: "")
                case "ul": b.lists.append(.init(ordered: false, next: 1)); b.block(); b.structure = true; b.listsSeen = true
                case "ol":
                    let start = Int(attrs["start"] ?? "") ?? 1
                    b.lists.append(.init(ordered: true, next: start)); b.block(); b.structure = true; b.listsSeen = true
                case "li": b.listItem()
                case "pre":
                    inPre += 1; b.block(blank: true); b.structure = true
                    let lang = (attrs["class"] ?? attrs["data-language"] ?? "").components(separatedBy: CharacterSet(charactersIn: " -")).first { !$0.isEmpty && $0 != "language" && $0 != "lang" && $0 != "code" } ?? ""
                    b.raw(md: "```" + lang + "\n", plain: "")
                case "blockquote": b.quote += 1; b.block()
                case "table": rowsInTable = 0; b.block(blank: true); b.structure = true
                case "tr": tableRow = []
                case "td", "th": cell = ""
                case "img":
                    if let alt = attrs["alt"], !alt.isEmpty { b.raw(md: "![\(alt)](\(attrs["src"] ?? ""))", plain: "") }
                case "a":
                    let href = attrs["href"].flatMap { $0.hasPrefix("javascript:") ? nil : $0 } ?? ""
                    linkStarts.append((b.md.utf8.count, href))
                case "strong", "b", "em", "i", "code", "s", "del", "span":
                    if inPre > 0 {
                        if name == "code", b.md.hasSuffix("```\n"),
                           let cls = attrs["class"], let r = cls.range(of: #"(?:language|lang)-([A-Za-z0-9+#_.]+)"#, options: .regularExpression) {
                            let lang = cls[r].split(separator: "-", maxSplits: 1).last.map(String.init) ?? ""
                            b.md.removeLast(); b.md += lang + "\n"
                        }
                        continue
                    }
                    let style = (attrs["style"] ?? "").lowercased().replacingOccurrences(of: " ", with: "")
                    var md = ""
                    switch name {
                    case "strong": md = "**"
                    case "b": md = style.contains("font-weight:normal") || style.contains("font-weight:400") ? "" : "**"  // Google Docs wraps everything in <b style=normal>
                    case "em", "i": md = "*"
                    case "code": md = "`"
                    case "s", "del": md = "~~"
                    default:
                        if style.contains("font-weight:700") || style.contains("font-weight:bold") || style.contains("font-weight:600") { md = "**" }
                        else if style.contains("font-style:italic") { md = "*" }
                    }
                    if !selfClosing { inline.append((name, md)); if !md.isEmpty { b.raw(md: md, plain: "") } }
                default: break
                }
            case let .close(name):
                if ["head", "style", "script", "title", "template", "noscript"].contains(name) { skipDepth = max(0, skipDepth - 1); continue }
                guard skipDepth == 0 else { continue }
                switch name {
                case "p", "div", "section", "article", "header", "footer", "main", "aside", "figure":
                    b.block(blank: b.lists.isEmpty)
                case "h1", "h2", "h3", "h4", "h5", "h6": b.block(blank: true)
                case "ul", "ol": if !b.lists.isEmpty { b.lists.removeLast() }; b.block(blank: b.lists.isEmpty)
                case "li": b.endItem()
                case "pre":
                    inPre = max(0, inPre - 1)
                    b.trimTrailingNewlines(); b.raw(md: "\n```", plain: ""); b.block(blank: true)
                case "blockquote": b.quote = max(0, b.quote - 1); b.block(blank: true)
                case "td", "th":
                    tableRow.append((cell ?? "").trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "|", with: "\\|")); cell = nil
                case "tr":
                    guard !tableRow.isEmpty else { continue }
                    b.raw(md: "| " + tableRow.joined(separator: " | ") + " |", plain: tableRow.joined(separator: "\t"))
                    b.lineBreak()
                    if rowsInTable == 0 { b.raw(md: "|" + String(repeating: " --- |", count: tableRow.count), plain: ""); b.lineBreak(mdOnly: true) }
                    rowsInTable += 1
                case "table": b.block(blank: true)
                case "a":
                    guard let start = linkStarts.popLast() else { continue }
                    let at = b.md.utf8.index(b.md.utf8.startIndex, offsetBy: min(start.offset, b.md.utf8.count))
                    let text = String(b.md[at...])
                    if !start.href.isEmpty, !start.href.hasPrefix("#"), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text != start.href, !text.contains("\n") {
                        b.md.replaceSubrange(at..., with: "[\(text)](\(start.href))")
                    }
                case "strong", "b", "em", "i", "code", "s", "del", "span":
                    guard inPre == 0, let i = inline.lastIndex(where: { $0.tag == name }) else { continue }
                    let md = inline[i].md
                    inline.remove(at: i)
                    if !md.isEmpty {
                        // Move closing markers before trailing spaces ("**word** " not "**word **").
                        let trail = b.md.reversed().prefix { $0 == " " }.count
                        b.md.removeLast(trail)
                        if b.md.hasSuffix(md) { b.md.removeLast(md.count) }   // empty element: drop both markers
                        else { b.md += md }
                        b.md += String(repeating: " ", count: trail)
                    }
                default: break
                }
            }
        }
        return b.finish()
    }

    // MARK: RTF → plain + Markdown (TextEdit, Pages, Notes, Word…)

    static func fromRTF(_ data: Data) -> Converted? {
        guard data.count <= 3_000_000,
              let a = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        else { return nil }
        let ns = a.string as NSString
        var plain: [String] = [], md: [String] = []
        var structure = false, lists = false
        var loc = 0
        while loc < ns.length {
            let pr = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            loc = pr.location + max(pr.length, 1)
            var line = ns.substring(with: pr).trimmingCharacters(in: .newlines)
            let style = a.attribute(.paragraphStyle, at: pr.location, effectiveRange: nil) as? NSParagraphStyle
            // Inline bold/italic for the Markdown copy.
            var mdLine = ""
            a.enumerateAttribute(.font, in: pr, options: []) { v, r, _ in
                var piece = ns.substring(with: r).replacingOccurrences(of: "\n", with: "")
                guard !piece.isEmpty else { return }
                let traits = (v as? NSFont).map { NSFontManager.shared.traits(of: $0) } ?? []
                if traits.contains(.boldFontMask), !piece.trimmingCharacters(in: .whitespaces).isEmpty { piece = "**\(piece)**" }
                else if traits.contains(.italicFontMask), !piece.trimmingCharacters(in: .whitespaces).isEmpty { piece = "*\(piece)*" }
                mdLine += piece
            }
            if let lists_ = style?.textLists, let list = lists_.last {
                structure = true; lists = true
                let depth = lists_.count - 1
                let n = a.itemNumber(in: list, at: pr.location)
                let ordered = !list.markerFormat.rawValue.contains("disc") && !list.markerFormat.rawValue.contains("circle")
                    && !list.markerFormat.rawValue.contains("square") && !list.markerFormat.rawValue.contains("hyphen")
                    && !list.markerFormat.rawValue.contains("check")
                // TextEdit puts "\t•\t" / "\t1.\t" in the text itself: take it off and write a clean marker.
                let markerRx = #"^\t?[^\t]{1,6}\t"#
                line = line.replacingOccurrences(of: markerRx, with: "", options: .regularExpression)
                mdLine = mdLine.replacingOccurrences(of: markerRx, with: "", options: .regularExpression)
                let indent = String(repeating: "   ", count: depth)
                plain.append(indent + (ordered ? "\(n). " : "• ") + line)
                md.append(indent + (ordered ? "\(n). " : "- ") + mdLine)
            } else {
                plain.append(line)
                md.append(mdLine)
            }
        }
        let p = plain.joined(separator: "\n"), m = md.joined(separator: "\n")
        return Converted(plain: p, markdown: m, hasStructure: structure || m != p, hasLists: lists)
    }

    // MARK: Recognising Markdown

    /// True when text reads as Markdown (at least two kinds of Markdown structure, or a fenced block).
    static func looksLikeMarkdown(_ s: String) -> Bool {
        guard s.count >= 12, s.count <= 2_000_000, s.contains("\n") else { return false }
        let lines = s.split(separator: "\n", omittingEmptySubsequences: false).prefix(400).map(String.init)
        var signals = Set<String>()
        for l in lines {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.range(of: #"^#{1,6} \S"#, options: .regularExpression) != nil { signals.insert("heading") }
            if t.range(of: #"^([-*+]|\d{1,3}[.)]) \S"#, options: .regularExpression) != nil { signals.insert("list") }
            if t.hasPrefix("```") || t.hasPrefix("~~~") { signals.insert("fence") }
            if t.hasPrefix("> ") { signals.insert("quote") }
            if t.range(of: #"^\|.*\|$"#, options: .regularExpression) != nil, lines.contains(where: { $0.contains("---") && $0.contains("|") }) { signals.insert("table") }
            if t.range(of: #"\*\*[^*\n]+\*\*|__[^_\n]+__"#, options: .regularExpression) != nil { signals.insert("bold") }
            if t.range(of: #"\[[^\]\n]+\]\([^)\s]+\)"#, options: .regularExpression) != nil { signals.insert("link") }
            if t.range(of: #"`[^`\n]+`"#, options: .regularExpression) != nil { signals.insert("code") }
        }
        if signals.contains("fence") && (signals.count >= 2 || s.hasPrefix("```")) { return true }
        if signals.contains("heading") && signals.count >= 2 { return true }
        return signals.count >= 3
    }

    // MARK: Markdown → HTML (to paste Markdown as formatted text)

    static func toHTML(_ md: String) -> String {
        var out = ""
        var listStack: [(ordered: Bool, indent: Int)] = []
        var inCode = false
        var para: [String] = []
        var table: [[String]] = []
        func flushPara() { if !para.isEmpty { out += "<p>" + inlineHTML(para.joined(separator: " ")) + "</p>\n"; para = [] } }
        func closeLists(to indent: Int) {
            while let l = listStack.last, l.indent > indent { out += l.ordered ? "</ol>\n" : "</ul>\n"; listStack.removeLast() }
        }
        func flushTable() {
            guard !table.isEmpty else { return }
            out += "<table>\n"
            for (i, r) in table.enumerated() {
                let tag = i == 0 ? "th" : "td"
                out += "<tr>" + r.map { "<\(tag)>\(inlineHTML($0))</\(tag)>" }.joined() + "</tr>\n"
            }
            out += "</table>\n"; table = []
        }
        for line in md.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                flushPara(); flushTable(); closeLists(to: -1)
                out += inCode ? "</code></pre>\n" : "<pre><code>"
                inCode.toggle(); continue
            }
            if inCode { out += esc(line) + "\n"; continue }
            let indent = line.prefix { $0 == " " }.count
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { flushPara(); flushTable(); closeLists(to: -1); continue }
            if t.hasPrefix("|"), t.hasSuffix("|") {
                flushPara()
                let cells = t.dropFirst().dropLast().components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                if !cells.allSatisfy({ $0.allSatisfy { "-:".contains($0) } && !$0.isEmpty }) { table.append(cells) }
                continue
            }
            flushTable()
            if let m = t.range(of: #"^#{1,6} "#, options: .regularExpression) {
                flushPara(); closeLists(to: -1)
                let level = t[m].filter { $0 == "#" }.count
                out += "<h\(level)>" + inlineHTML(String(t[m.upperBound...])) + "</h\(level)>\n"; continue
            }
            if t == "---" || t == "***" || t == "___" { flushPara(); closeLists(to: -1); out += "<hr>\n"; continue }
            if t.hasPrefix("> ") { flushPara(); closeLists(to: -1); out += "<blockquote>" + inlineHTML(String(t.dropFirst(2))) + "</blockquote>\n"; continue }
            if let m = t.range(of: #"^([-*+]|\d{1,3}[.)]) "#, options: .regularExpression) {
                flushPara()
                let ordered = t[m].first?.isNumber == true
                closeLists(to: indent)
                if listStack.last.map({ $0.indent < indent }) ?? true || listStack.last?.ordered != ordered {
                    if let l = listStack.last, l.indent == indent { out += l.ordered ? "</ol>\n" : "</ul>\n"; listStack.removeLast() }
                    let start = ordered ? (Int(t[m].filter(\.isNumber)) ?? 1) : 1
                    out += ordered ? (start == 1 ? "<ol>\n" : "<ol start=\"\(start)\">\n") : "<ul>\n"
                    listStack.append((ordered, indent))
                }
                out += "<li>" + inlineHTML(String(t[m.upperBound...])) + "</li>\n"; continue
            }
            if !listStack.isEmpty && indent > 0 { out += "<li>" + inlineHTML(t) + "</li>\n"; continue }
            closeLists(to: -1)
            para.append(t)
        }
        flushPara(); flushTable(); closeLists(to: -1)
        if inCode { out += "</code></pre>\n" }
        return "<meta charset=\"utf-8\">" + out
    }

    /// Markdown with its symbols taken out (headings, emphasis, link syntax), lists kept as text.
    static func stripMarkdown(_ md: String) -> String {
        var s = md
        for (p, r) in [(#"(?m)^#{1,6} "#, ""), (#"\*\*([^*\n]+)\*\*"#, "$1"), (#"__([^_\n]+)__"#, "$1"),
                       (#"(?<![*\w])\*([^*\n]+)\*(?!\*)"#, "$1"), (#"`([^`\n]+)`"#, "$1"), (#"!\[([^\]]*)\]\([^)]*\)"#, "$1"),
                       (#"\[([^\]]+)\]\(([^)]+)\)"#, "$1 ($2)"), (#"(?m)^```.*$\n?"#, ""), (#"(?m)^> "#, ""), (#"~~([^~\n]+)~~"#, "$1"),
                       (#"(?m)^(\s*)[-*+] "#, "$1• ")] {
            s = s.replacingOccurrences(of: p, with: r, options: .regularExpression)
        }
        return s
    }

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func inlineHTML(_ s: String) -> String {
        var t = esc(s)
        for (p, r) in [(#"`([^`]+)`"#, "<code>$1</code>"), (#"\*\*([^*]+)\*\*"#, "<strong>$1</strong>"), (#"__([^_]+)__"#, "<strong>$1</strong>"),
                       (#"(?<![*\w])\*([^*]+)\*(?!\*)"#, "<em>$1</em>"), (#"~~([^~]+)~~"#, "<del>$1</del>"),
                       (#"!\[([^\]]*)\]\(([^)\s]+)\)"#, "<img alt=\"$1\" src=\"$2\">"), (#"\[([^\]]+)\]\(([^)\s]+)\)"#, "<a href=\"$2\">$1</a>")] {
            t = t.replacingOccurrences(of: p, with: r, options: .regularExpression)
        }
        return t
    }

    // MARK: Pieces

    /// Two parallel outputs built line by line.
    private struct Builder {
        struct List { var ordered: Bool; var next: Int }
        var plain = ""
        var md = ""
        var lists: [List] = []
        var quote = 0
        var structure = false
        var listsSeen = false
        private var atLineStart = true
        /// Just wrote "1. " / "- ": a <p> inside the <li> must not move its text to the next line.
        private var markerPending = false

        mutating func raw(md m: String, plain p: String) {
            if !m.isEmpty || !p.isEmpty { markerPending = false }
            if atLineStart { prefixLine() }
            md += m; plain += p
            atLineStart = false
        }

        private mutating func prefixLine() {
            if quote > 0 { let q = String(repeating: "> ", count: quote); md += q; plain += q }
            atLineStart = false
        }

        mutating func text(_ t: String, preserve: Bool) {
            if preserve {
                for (i, part) in t.components(separatedBy: "\n").enumerated() {
                    if i > 0 { md += "\n"; plain += "\n"; atLineStart = true }
                    if !part.isEmpty { if atLineStart { atLineStart = false }; md += part; plain += part }
                }
                return
            }
            var s = t.replacingOccurrences(of: #"[ \t\r\n\x{00A0}]+"#, with: " ", options: .regularExpression)
            if atLineStart { s = String(s.drop { $0 == " " }) }
            if markerPending { s = String(s.drop { $0 == " " }) }
            guard !s.isEmpty else { return }
            markerPending = false
            if atLineStart { prefixLine() }
            md += s; plain += s
        }

        mutating func lineBreak(mdOnly: Bool = false) {
            md += "\n"; if !mdOnly { plain += "\n" }
            atLineStart = true
        }

        /// Ends the current line (and leaves a blank line before the next block when `blank`).
        mutating func block(blank: Bool = false) {
            if markerPending { return }
            trimTrailingSpaces()
            if !md.isEmpty && !md.hasSuffix("\n") { md += "\n"; plain += "\n" }
            if blank && !md.isEmpty && !md.hasSuffix("\n\n") { md += "\n"; plain += "\n" }
            atLineStart = true
        }

        mutating func listItem() {
            block()
            guard !lists.isEmpty else { raw(md: "- ", plain: "• "); return }
            let depth = lists.count - 1
            let indent = String(repeating: "   ", count: depth)
            var l = lists[lists.count - 1]
            let marker = l.ordered ? "\(l.next). " : nil
            if l.ordered { l.next += 1; lists[lists.count - 1] = l }
            prefixLine()
            md += indent + (marker ?? "- ")
            plain += indent + (marker ?? (depth == 0 ? "• " : "◦ "))
            atLineStart = false
            markerPending = true
        }

        mutating func endItem() { markerPending = false; block() }

        mutating func trimTrailingNewlines() {
            while md.hasSuffix("\n") { md.removeLast() }
            while plain.hasSuffix("\n") { plain.removeLast() }
        }

        private mutating func trimTrailingSpaces() {
            while md.hasSuffix(" ") { md.removeLast() }
            while plain.hasSuffix(" ") { plain.removeLast() }
        }

        func finish() -> Converted {
            func tidy(_ s: String) -> String {
                s.components(separatedBy: "\n").map { l in
                    var x = l; while x.hasSuffix(" ") { x.removeLast() }; return x
                }.joined(separator: "\n")
                .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let m = tidy(md), p = tidy(plain)
            return Converted(plain: p, markdown: m, hasStructure: structure || m != p, hasLists: listsSeen)
        }
    }

    // MARK: HTML scanning & entities

    private enum Token { case text(String), open(String, [String: String], Bool), close(String) }

    /// A forgiving HTML tokenizer: tags, text, comments skipped. Good for clipboard HTML.
    private final class HTMLScanner {
        private let s: [Character]
        private var i = 0
        init(_ html: String) { s = Array(html) }

        func next() -> Token? {
            guard i < s.count else { return nil }
            if s[i] == "<" {
                // Comment
                if i + 3 < s.count, s[i + 1] == "!", s[i + 2] == "-", s[i + 3] == "-" {
                    var j = i + 4
                    while j + 2 < s.count, !(s[j] == "-" && s[j + 1] == "-" && s[j + 2] == ">") { j += 1 }
                    i = min(s.count, j + 3)
                    return next()
                }
                var j = i + 1
                var quote: Character?
                while j < s.count {
                    let c = s[j]
                    if let q = quote { if c == q { quote = nil } }
                    else if c == "\"" || c == "'" { quote = c }
                    else if c == ">" { break }
                    j += 1
                }
                guard j < s.count else { let t = String(s[i...]); i = s.count; return .text(t) }
                let inner = String(s[(i + 1)..<j]).trimmingCharacters(in: .whitespacesAndNewlines)
                i = j + 1
                if inner.hasPrefix("!") || inner.hasPrefix("?") { return next() }   // <!DOCTYPE>, <?xml>
                if inner.hasPrefix("/") {
                    return .close(String(inner.dropFirst()).trimmingCharacters(in: .whitespaces).lowercased().split(separator: " ").first.map(String.init) ?? "")
                }
                let selfClosing = inner.hasSuffix("/")
                let body = selfClosing ? String(inner.dropLast()) : inner
                let name = body.prefix { !$0.isWhitespace }.lowercased()
                return .open(name, attributes(String(body.dropFirst(name.count))), selfClosing || ["br", "hr", "img", "meta", "link", "input"].contains(name))
            }
            var j = i
            while j < s.count, s[j] != "<" { j += 1 }
            let t = String(s[i..<j])
            i = j
            return .text(t)
        }

        private func attributes(_ s: String) -> [String: String] {
            var out: [String: String] = [:]
            let rx = try! NSRegularExpression(pattern: #"([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*(?:=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?"#)
            let ns = s as NSString
            for m in rx.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                let key = ns.substring(with: m.range(at: 1)).lowercased()
                var val = ""
                for g in 2...4 where m.range(at: g).location != NSNotFound { val = ns.substring(with: m.range(at: g)); break }
                out[key] = MarkdownKit.decodeEntities(val)
            }
            return out
        }
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—", "hellip": "…",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "bull": "•", "middot": "·", "copy": "©", "reg": "®", "trade": "™",
        "deg": "°", "times": "×", "divide": "÷", "rarr": "→", "larr": "←", "uarr": "↑", "darr": "↓", "euro": "€", "pound": "£",
        "rupee": "₹", "inr": "₹", "check": "✓", "zwj": "", "zwnj": "", "shy": "",
    ]

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let rx = try! NSRegularExpression(pattern: #"&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);"#)
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in rx.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let e = ns.substring(with: m.range(at: 1))
            var rep: String?
            if e.hasPrefix("#x"), let v = UInt32(e.dropFirst(2), radix: 16), let u = Unicode.Scalar(v) { rep = String(Character(u)) }
            else if e.hasPrefix("#"), let v = UInt32(e.dropFirst()), let u = Unicode.Scalar(v) { rep = String(Character(u)) }
            else { rep = named[e.lowercased()] }
            out += rep ?? ns.substring(with: m.range)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }
}
