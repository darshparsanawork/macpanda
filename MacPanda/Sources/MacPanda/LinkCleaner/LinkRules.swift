import Foundation

/// The Link Cleaner's rules: a pure function from a URL string to a cleaner one.
///
/// Principles (in priority order):
/// 1. **Never break a link.** Unknown parameters are always kept. Only parameters on a curated
///    tracker list are removed, so anything a site needs to show the page survives.
/// 2. **Signed links are untouchable.** If a link carries a cryptographic signature
///    (pre-signed downloads, email-verification links signed by the sender…), removing *any*
///    parameter could invalidate it, so the link is left exactly as copied.
/// 3. **Auth links keep their auth.** Tokens, codes, states, OTPs, invites etc. are never
///    tracker-listed, so magic-login and email-confirmation links keep working; only marketing
///    tags around them (utm_*, gclid…) go.
/// 4. **Site-aware.** YouTube keeps `v`, `t` (timestamp), `list`, `index`; Google Search keeps the
///    query; Amazon product links collapse to /dp/ASIN (+ the variant); X/Twitter drops `s`/`t`.
/// 5. **Unwrap redirect wrappers** (google.com/url?q=, l.facebook.com, out.reddit.com,
///    youtube.com/redirect, LinkedIn safety links…) to the real destination, then clean that.
enum LinkRules {
    struct Result: Equatable {
        let original: String
        let cleaned: String
        /// Names of the parameters / pieces that were removed (for the toast and stats).
        let removed: [String]
        /// Host of the redirect wrapper that was unwrapped, if any.
        let unwrappedFrom: String?
        /// True when the link was recognised as signed and deliberately left untouched.
        let protected: Bool
        var changed: Bool { cleaned != original }
    }

    // MARK: Tracker lists

    /// Parameter-name prefixes that are always marketing/analytics tags.
    /// Kept deliberately narrow: a broad prefix could swallow a parameter a site really needs.
    static let trackerPrefixes = ["utm_", "pk_", "mtm_", "hsa_", "__hs", "vero_", "oly_"]

    /// Exact parameter names that are tracking on every site.
    static let trackerNames: Set<String> = [
        // Google / Microsoft / Yandex / ad networks
        "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "gad_source", "gad_campaignid", "srsltid", "_ga", "_gl", "_gac",
        "msclkid", "yclid", "ysclid", "ttclid", "twclid", "li_fat_id", "epik", "irclickid", "irgwc", "rb_clickid",
        "s_cid", "sc_cid", "ncid", "ocid", "cmpid", "zanpid", "wickedid", "mbid", "xtor", "obOrigUrl", "_openstat",
        // Meta / Instagram
        "fbclid", "fb_action_ids", "fb_action_types", "fb_source", "fb_ref", "igshid", "igsh", "mibextid",
        // Email marketing (Mailchimp, HubSpot, Marketo, Klaviyo, Braze…)
        "mkt_tok", "_kx", "mc_cid", "mc_eid", "_hsenc", "_hsmi", "hsctatracking", "at_medium", "at_campaign", "ml_subscriber", "ml_subscriber_hash", "sms_click", "sms_source", "sms_uph",
        // Branch / attribution SDKs
        "_branch_match_id", "_branch_referrer",
        // Yahoo consent redirects
        "guccounter", "guce_referrer", "guce_referrer_sig",
        // Misc share trackers
        "__twitter_impression", "share_id", "ref_src", "ref_url",
    ]

    /// Signature-style parameters: a link carrying any of these is left exactly as copied.
    static let signatureNames: Set<String> = [
        "signature", "sig", "x-amz-signature", "x-amz-credential", "x-goog-signature", "x-goog-credential",
        "hmac", "_signature", "key-pair-id", "policy", "upn", "verify_sig", "ss", "se",
    ]

    /// Per-site extra trackers (host suffix → parameter names).
    static let siteTrackers: [(host: String, names: Set<String>)] = [
        ("youtube.com", ["si", "pp", "feature", "ab_channel", "embeds_referring_euri", "source_ve_path", "app"]),
        ("youtu.be", ["si", "feature", "pp"]),
        ("x.com", ["s", "t"]),
        ("twitter.com", ["s", "t"]),
        ("instagram.com", ["igsh", "igshid", "img_index"]),
        ("spotify.com", ["si", "nd", "dl_branch"]),
        ("linkedin.com", ["trk", "trkemail", "trackingid", "lipi", "refid", "lici", "rcm"]),
        ("facebook.com", ["__cft__", "__tn__", "ref", "eav", "paipv", "rdid", "sfnsn", "extid", "mibextid"]),
        ("reddit.com", ["share_id", "rdt", "ref", "ref_source", "$deep_link", "correlation_id", "post_fullname"]),
        ("tiktok.com", ["is_from_webapp", "sender_device", "sender_web_id", "_r", "_t", "u_code", "preview_pb", "share_app_id", "share_link_id", "social_share_type", "tt_from"]),
        ("aliexpress.com", ["spm", "scm", "pvid", "algo_pvid", "algo_exp_id", "aff_fcid", "aff_fsk", "aff_platform", "aff_trace_key", "sk", "gatewayadapt"]),
        ("ebay.com", ["_trkparms", "_trksid", "amdata", "mkevt", "mkcid", "mkrid", "campid", "toolid", "customid"]),
        ("medium.com", ["source"]),
        ("bing.com", ["form", "pc", "cvid", "sk", "sc", "qs", "sp", "ghc", "lq", "ghsh", "ghacc", "ghpl"]),
    ]

    /// Redirect wrappers: (host suffix, path prefix, parameter holding the real URL).
    static let wrappers: [(host: String, path: String, param: String)] = [
        ("google.", "/url", "q"), ("google.", "/url", "url"),
        ("l.facebook.com", "/l.php", "u"), ("lm.facebook.com", "/l.php", "u"), ("l.instagram.com", "/", "u"),
        ("out.reddit.com", "/", "url"),
        ("youtube.com", "/redirect", "q"),
        ("linkedin.com", "/safety/go", "url"),
        ("away.vk.com", "/away.php", "to"),
        ("steamcommunity.com", "/linkfilter", "url"), ("steamcommunity.com", "/linkfilter", "u"),
        ("duckduckgo.com", "/l/", "uddg"),
        ("slack-redirect.slack.com", "/", "url"),
    ]

    // MARK: Entry point

    /// Cleans one copied URL. Returns nil when the text isn't a single http(s) link.
    static func clean(_ text: String) -> Result? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.count <= 8192, !input.contains(where: { $0 == " " || $0 == "\n" || $0 == "\t" }),
              let comps = URLComponents(string: input),
              let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = comps.host?.lowercased(), !host.isEmpty else { return nil }

        // 1. Unwrap redirect wrappers (up to 3 levels).
        var current = comps
        var unwrappedFrom: String?
        for _ in 0..<3 {
            guard let inner = unwrap(current) else { break }
            unwrappedFrom = unwrappedFrom ?? current.host?.lowercased()
            current = inner
        }
        let h = current.host?.lowercased() ?? host

        // 2. Signed links stay exactly as they are.
        let items = current.percentEncodedQueryItems ?? []
        if items.contains(where: { signatureNames.contains($0.name.lowercased()) }) {
            let out = unwrappedFrom == nil ? input : (current.string ?? input)
            return Result(original: input, cleaned: out, removed: unwrappedFrom == nil ? [] : ["redirect via \(unwrappedFrom!)"],
                          unwrappedFrom: unwrappedFrom, protected: true)
        }

        var removed: [String] = []

        // 3. Site-specific shapes.
        if isGoogleSearch(h, current.path) {
            // Keep only what defines the search; drop session/telemetry noise (ei, ved, oq, gs_lp, sxsrf…).
            let keep: Set<String> = ["q", "tbm", "udm", "start", "tbs", "hl", "gl", "num", "safe", "lr", "as_sitesearch"]
            let kept = items.filter { keep.contains($0.name.lowercased()) }
            removed += items.filter { !keep.contains($0.name.lowercased()) }.map(\.name)
            current.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        } else if h.contains("amazon."), let asin = amazonASIN(current.path) {
            let keep: Set<String> = ["th", "psc"]   // product variant selection
            let kept = items.filter { keep.contains($0.name.lowercased()) }
            removed += items.filter { !keep.contains($0.name.lowercased()) }.map(\.name)
            if current.path != "/dp/\(asin)" { removed.append("product slug & ref") }
            current.path = "/dp/\(asin)"
            current.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        } else {
            // 4. Generic: drop known trackers only.
            let site = siteTrackers.filter { h == $0.host || h.hasSuffix("." + $0.host) }.flatMap(\.names)
            let siteSet = Set(site.map { $0.lowercased() })
            var kept: [URLQueryItem] = []
            for item in items {
                let n = item.name.lowercased()
                if isTracker(n) || siteSet.contains(n) { removed.append(item.name) } else { kept.append(item) }
            }
            if kept.count != items.count { current.percentEncodedQueryItems = kept.isEmpty ? nil : kept }
            // Amazon-style "/ref=…" path tails on other shops.
            if h.contains("amazon."), let r = current.path.range(of: "/ref=") {
                current.path = String(current.path[..<r.lowerBound]); removed.append("ref path")
            }
        }

        // 5. Facebook's "#_=_" login artifact.
        if current.fragment == "_=_" { current.fragment = nil; removed.append("#_=_") }

        if let w = unwrappedFrom { removed.insert("redirect via \(w)", at: 0) }
        let out = current.string ?? input
        return Result(original: input, cleaned: removed.isEmpty ? input : out, removed: removed,
                      unwrappedFrom: unwrappedFrom, protected: false)
    }

    // MARK: Helpers

    static func isTracker(_ lowerName: String) -> Bool {
        trackerNames.contains(lowerName) || trackerPrefixes.contains { lowerName.hasPrefix($0) }
    }

    private static func isGoogleSearch(_ host: String, _ path: String) -> Bool {
        (host.hasPrefix("www.google.") || host.hasPrefix("google.")) && path == "/search"
    }

    /// Finds a 10-character ASIN in /dp/ASIN, /gp/product/ASIN or /gp/aw/d/ASIN paths.
    private static func amazonASIN(_ path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        for (i, p) in parts.enumerated() where (p == "dp" || p == "product" || p == "d") && i + 1 < parts.count {
            let c = parts[i + 1]
            if c.count == 10, c.allSatisfy({ $0.isLetter || $0.isNumber }) { return c.uppercased() }
        }
        return nil
    }

    /// If `c` is a known redirect wrapper, returns the real destination it points to.
    private static func unwrap(_ c: URLComponents) -> URLComponents? {
        guard let host = c.host?.lowercased() else { return nil }
        for w in wrappers where (w.host.hasSuffix(".") ? (host.hasPrefix(w.host) || host.contains("." + w.host)) : (host == w.host || host.hasSuffix("." + w.host)))
            && c.path.hasPrefix(w.path) {
            guard let value = c.queryItems?.first(where: { $0.name == w.param })?.value,
                  let inner = URLComponents(string: value),
                  let s = inner.scheme?.lowercased(), s == "http" || s == "https", inner.host != nil else { continue }
            return inner
        }
        return nil
    }
}
