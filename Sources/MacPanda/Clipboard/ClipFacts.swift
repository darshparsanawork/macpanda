import Foundation

/// Facts noticed the moment something is copied (no AI needed, well under a millisecond):
/// one-time codes, addresses, dates, flights, phone numbers, amounts, tracking-style IDs.
/// They become searchable words ("otp", "address", "flight", "amount"…) and, for codes,
/// a clear title ("Code 482913 · Messages") and the value to paste.
enum ClipFacts {
    struct Facts: Equatable {
        var words: [String] = []
        /// One-time code found in the text (paste just this with the Best-match row).
        var code: String?
        var title: String?
    }

    private static let codeRx = try! NSRegularExpression(
        pattern: #"(?i)(?:code|otp|passcode|pass code|verification|verify|pin|one[- ]time|security|login|2fa|token)[^0-9\n]{0,40}?\b([0-9]{4,8}|[0-9]{3}[- ][0-9]{3})\b"#)
    private static let reverseCodeRx = try! NSRegularExpression(
        pattern: #"(?i)\b([0-9]{4,8}|[0-9]{3}[- ][0-9]{3})\b[^0-9\n]{0,30}(?:is your|is the)\s+(?:\w+\s+){0,3}(?:code|otp|passcode|pin)"#)
    private static let bareCodeRx = try! NSRegularExpression(pattern: #"^[0-9]{4,8}$"#)
    private static let amountRx = try! NSRegularExpression(pattern: #"(?i)(?:[₹$€£¥]|rs\.?|inr|usd|eur)\s?[0-9][0-9,]*(?:\.[0-9]{1,2})?"#)
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue
        | NSTextCheckingResult.CheckingType.address.rawValue | NSTextCheckingResult.CheckingType.transitInformation.rawValue
        | NSTextCheckingResult.CheckingType.phoneNumber.rawValue)

    static func detect(_ raw: String, kind: ClipKind, app: String?) -> Facts {
        var f = Facts()
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 20_000, kind != .code, kind != .json else { return f }
        let ns = s as NSString
        let full = NSRange(location: 0, length: ns.length)

        // One-time codes: "Your code is 482913", "482913 is your verification code", or a bare
        // 4–8 digit number copied from Messages/Mail.
        if let m = codeRx.firstMatch(in: s, range: full) ?? reverseCodeRx.firstMatch(in: s, range: full) {
            f.code = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
        } else if bareCodeRx.firstMatch(in: s, range: full) != nil, let a = app?.lowercased(),
                  ["messages", "mail", "outlook", "whatsapp", "gmail", "authenticator"].contains(where: a.contains) {
            f.code = s
        }
        if let code = f.code {
            f.words += ["otp", "code", "verification", "passcode"]
            f.title = "Code \(code)" + (app.map { " · \($0)" } ?? "")
        }
        if amountRx.firstMatch(in: s, range: full) != nil { f.words += ["amount", "price", "money", "total"] }
        if s.count <= 5_000, let d = detector {
            var seen = Set<String>()
            for m in d.matches(in: s, range: full) {
                switch m.resultType {
                case .address: seen.insert("address")
                case .date: seen.insert("date")
                case .transitInformation: seen.formUnion(["flight", "travel"])
                case .phoneNumber where kind != .phone: seen.insert("phone")
                default: break
                }
            }
            f.words += seen.sorted()
        }
        if s.range(of: #"(?i)\b(invoice|receipt|bill|gst|tax)\b"#, options: .regularExpression) != nil { f.words += ["invoice", "receipt"] }
        if s.range(of: #"(?i)\b(error|exception|traceback|failed|fatal)\b"#, options: .regularExpression) != nil, s.contains("\n") { f.words += ["error", "log"] }
        f.words = f.words.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        return f
    }
}
