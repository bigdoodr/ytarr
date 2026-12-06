import Foundation

/// A user-defined way to find episodes on a web page that yt-dlp doesn't handle: which page lists the episodes,
/// how to spot each episode link there, and how to find the audio on the episode's own page.
/// Recipes live in the local state (never in the app), so each person writes their own for the sites they follow.
public struct SiteRecipe: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var name: String
    /// The page that lists the newest episodes. Blank = the source's own URL. Placeholders: see `RecipeEngine.expand`.
    public var listURL: String = ""
    /// Regular expression run on listing pages. Capture group `url` (or the first group, or the whole match) is the
    /// episode page; optional groups `title` and `date` fill in the Browse list before an episode is downloaded.
    public var linkPattern: String
    /// Page template walked by "Find older episodes" (needs a {page} or month placeholder). Blank = `listURL` when it has one.
    public var olderURL: String = ""
    /// Pattern for the older pages, when they're laid out differently. Blank = `linkPattern`.
    public var olderLinkPattern: String = ""
    /// The value of {page} for the newest page (usually 1, sometimes 0).
    public var firstPage: Int = 1
    /// Regular expression for audio links on an episode page. Blank = any .mp3 / .m4a / .aac / .mp4 link.
    public var mediaPattern: String = ""
    /// Audio links matching this are skipped (e.g. short excerpts). Blank = none.
    public var mediaExclude: String = ""
    /// Keep every audio link on the page (an episode in several parts) instead of just the first.
    public var allMedia: Bool = false
    /// Removed from titles, e.g. a " - Site Name" suffix.
    public var titleCleanup: String = ""
    /// How a captured `date` is written, e.g. "MMMM d, yyyy". Blank = try the common forms.
    public var dateFormat: String = ""
    /// Blank = a current Safari user agent (some sites refuse unknown clients).
    public var userAgent: String = ""

    public init(id: UUID = UUID(), name: String, listURL: String = "", linkPattern: String, olderURL: String = "",
                olderLinkPattern: String = "", firstPage: Int = 1, mediaPattern: String = "", mediaExclude: String = "",
                allMedia: Bool = false, titleCleanup: String = "", dateFormat: String = "", userAgent: String = "") {
        self.id = id; self.name = name; self.listURL = listURL; self.linkPattern = linkPattern; self.olderURL = olderURL
        self.olderLinkPattern = olderLinkPattern; self.firstPage = firstPage; self.mediaPattern = mediaPattern
        self.mediaExclude = mediaExclude; self.allMedia = allMedia; self.titleCleanup = titleCleanup
        self.dateFormat = dateFormat; self.userAgent = userAgent
    }
}

/// One episode found on a listing page.
public struct RecipeItem: Hashable, Sendable {
    public var url: String
    public var title: String?
    public var date: String?      // yyyy-MM-dd
}

/// What an episode page says about itself.
public struct RecipeEpisode: Hashable, Sendable {
    public var title: String?
    public var date: String?      // yyyy-MM-dd
    public var description: String?
    public var image: String?
    public var media: [String]
}

public enum RecipeError: LocalizedError {
    case badPattern(String, String)
    case badURL(String)
    case http(Int, String)
    case noOlderPages

    public var errorDescription: String? {
        switch self {
        case .badPattern(let which, let why): return "The \(which) isn't a valid regular expression: \(why)"
        case .badURL(let u): return "Not a usable URL: \(u)"
        case .http(let code, let u): return "HTTP \(code) from \(u)"
        case .noOlderPages: return "This recipe has no page template for older episodes (add {page} or a month placeholder)"
        }
    }
}

/// The parts of recipes that don't touch the network or disk, so they can be tested with sample pages.
public enum RecipeEngine {
    public static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
    static let defaultMediaPattern = #"https?://[^"'\s<>]+?\.(?:mp3|m4a|aac|mp4)(?:\?[^"'\s<>]*)?"#

    // MARK: Page URLs

    static let monthTokens = ["{year}", "{month}", "{m}", "{monthname}", "{mon}", "{lastday}"]
    static func usesPages(_ t: String) -> Bool { t.contains("{page}") }
    static func usesMonths(_ t: String) -> Bool { monthTokens.contains { t.contains($0) } }

    /// Fills in a page template. {url} = the source's URL (no trailing slash), {page} = page number,
    /// {year} 2026, {month} 08, {m} 8, {monthname} august, {mon} aug, {lastday} 31 (of that month).
    public static func expand(_ template: String, sourceURL: String, page: Int, month: Date) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month], from: month)
        let y = c.year ?? 2000, m = c.month ?? 1
        let names = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
        let first = cal.date(from: DateComponents(year: y, month: m, day: 1)) ?? month
        let last = cal.range(of: .day, in: .month, for: first)?.count ?? 28
        var base = sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        return template
            .replacingOccurrences(of: "{url}", with: base)
            .replacingOccurrences(of: "{page}", with: String(page))
            .replacingOccurrences(of: "{year}", with: String(y))
            .replacingOccurrences(of: "{month}", with: String(format: "%02d", m))
            .replacingOccurrences(of: "{monthname}", with: names[m - 1])
            .replacingOccurrences(of: "{mon}", with: String(names[m - 1].prefix(3)))
            .replacingOccurrences(of: "{m}", with: String(m))
            .replacingOccurrences(of: "{lastday}", with: String(last))
    }

    static func monthsBack(_ n: Int, from now: Date) -> Date {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(byAdding: .month, value: -n, to: now) ?? now
    }

    /// Pages to read for a regular check: the first page, or this month and last month (early in a month the newest
    /// episode is often still on last month's page).
    public static func newestPages(_ r: SiteRecipe, sourceURL: String, now: Date = Date()) -> [String] {
        let t = r.listURL.trimmingCharacters(in: .whitespaces).isEmpty ? "{url}" : r.listURL
        if usesMonths(t) {
            return [0, 1].map { expand(t, sourceURL: sourceURL, page: r.firstPage, month: monthsBack($0, from: now)) }
        }
        return [expand(t, sourceURL: sourceURL, page: r.firstPage, month: now)]
    }

    /// The template "Find older episodes" walks, or nil when the recipe can't go back.
    static func olderTemplate(_ r: SiteRecipe) -> String? {
        let o = r.olderURL.trimmingCharacters(in: .whitespaces)
        if !o.isEmpty, usesPages(o) || usesMonths(o) { return o }
        let l = r.listURL.trimmingCharacters(in: .whitespaces)
        if usesPages(l) || usesMonths(l) { return l }
        return nil
    }

    /// True when the older pages are numbered ({page}), false when they go month by month.
    static func olderUsesPages(_ r: SiteRecipe) -> Bool { olderTemplate(r).map(usesPages) ?? false }

    /// The `step`-th older page (0 = the newest one the template gives).
    public static func olderPage(_ r: SiteRecipe, sourceURL: String, step: Int, now: Date = Date()) -> String? {
        guard let t = olderTemplate(r) else { return nil }
        if usesPages(t) { return expand(t, sourceURL: sourceURL, page: r.firstPage + step, month: now) }
        return expand(t, sourceURL: sourceURL, page: r.firstPage, month: monthsBack(step, from: now))
    }

    // MARK: Parsing

    static func regex(_ pattern: String, _ which: String) throws -> NSRegularExpression {
        do { return try NSRegularExpression(pattern: pattern, options: []) }
        catch { throw RecipeError.badPattern(which, error.localizedDescription) }
    }

    /// Checks a recipe's patterns; returns a message for the first broken one.
    public static func validate(_ r: SiteRecipe) -> String? {
        let checks: [(String, String)] = [(r.linkPattern, "episode link pattern"), (r.olderLinkPattern, "older-pages link pattern"),
                                          (r.mediaPattern, "audio pattern"), (r.mediaExclude, "audio exclude pattern"),
                                          (r.titleCleanup, "title cleanup pattern")]
        if r.linkPattern.trimmingCharacters(in: .whitespaces).isEmpty { return "The episode link pattern is required." }
        for (p, which) in checks where !p.isEmpty {
            do { _ = try regex(p, which) } catch { return error.localizedDescription }
        }
        return nil
    }

    private static func group(_ m: NSTextCheckingResult, _ name: String, in s: String, pattern: String) -> String? {
        guard pattern.contains("(?<\(name)>") else { return nil }
        let r = m.range(withName: name)
        guard r.location != NSNotFound, let rr = Range(r, in: s) else { return nil }
        return String(s[rr])
    }

    /// Episode links on a listing page, in page order, without repeats.
    public static func parseListing(html: String, pageURL: String, pattern: String, dateFormat: String = "") throws -> [RecipeItem] {
        let re = try regex(pattern, "episode link pattern")
        let ns = html as NSString
        var out: [RecipeItem] = [], seen = Set<String>()
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            var raw = group(m, "url", in: html, pattern: pattern)
            if raw == nil {
                let r = m.numberOfRanges > 1 ? m.range(at: 1) : m.range
                if r.location != NSNotFound { raw = ns.substring(with: r) }
            }
            guard let link = raw.flatMap({ resolve(cleanURL($0), against: pageURL) }), seen.insert(link).inserted else { continue }
            var item = RecipeItem(url: link)
            if let t = group(m, "title", in: html, pattern: pattern) {
                let c = collapse(unescape(stripTags(t)))
                if !c.isEmpty { item.title = c }
            }
            if let d = group(m, "date", in: html, pattern: pattern) { item.date = parseDate(collapse(unescape(d)), format: dateFormat) }
            if item.date == nil { item.date = dateFromURL(link) }
            out.append(item)
        }
        return out
    }

    /// Title, date, description, picture and audio links from an episode page.
    public static func parseEpisode(html: String, pageURL: String, recipe r: SiteRecipe) throws -> RecipeEpisode {
        var title = meta(html, "og:title") ?? firstMatch(#"<title[^>]*>([^<]*)</title>"#, in: html)
        if let t = title {
            var c = collapse(unescape(t))
            if !r.titleCleanup.isEmpty {
                let re = try regex(r.titleCleanup, "title cleanup pattern")
                c = re.stringByReplacingMatches(in: c, range: NSRange(location: 0, length: (c as NSString).length), withTemplate: "")
                c = c.trimmingCharacters(in: .whitespaces)
            }
            title = c.isEmpty ? nil : c
        }
        var date: String?
        for key in ["article:published_time", "cXenseParse:publishtime", "datePublished", "date", "pubdate"] {
            if let v = meta(html, key), let d = parseDate(v, format: "") { date = d; break }
        }
        if date == nil, let v = firstMatch(#""datePublished"\s*:\s*"([^"]+)""#, in: html) { date = parseDate(v, format: "") }
        if date == nil, let v = firstMatch(#"<time[^>]+datetime="([^"]+)""#, in: html) { date = parseDate(v, format: "") }
        if date == nil { date = dateFromURL(pageURL) }

        let mre = try regex(r.mediaPattern.isEmpty ? defaultMediaPattern : r.mediaPattern, "audio pattern")
        var ex: NSRegularExpression?
        if !r.mediaExclude.isEmpty { ex = try regex(r.mediaExclude, "audio exclude pattern") }
        let ns = html as NSString
        var media: [String] = []
        for m in mre.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let rg = m.numberOfRanges > 1 && m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range
            guard let u = resolve(cleanURL(ns.substring(with: rg)), against: pageURL) else { continue }
            if let ex, ex.firstMatch(in: u, range: NSRange(location: 0, length: (u as NSString).length)) != nil { continue }
            if !media.contains(u) { media.append(u) }
            if !r.allMedia { break }
        }
        let desc = meta(html, "og:description").map { collapse(unescape($0)) }
        let image = meta(html, "og:image").flatMap { resolve(cleanURL($0), against: pageURL) }
        return RecipeEpisode(title: title, date: date, description: desc?.isEmpty == true ? nil : desc, image: image, media: media)
    }

    /// A stable id for an episode: the last part of its page's path (e.g. "2631" or "a-sermon-title").
    public static func entryID(_ url: String) -> String {
        let comps = URL(string: url)?.path.split(separator: "/").map(String.init) ?? []
        if let last = comps.last, !last.isEmpty { return last.removingPercentEncoding ?? last }
        let s = url.lowercased().replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
        return s.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
    }

    /// A safe file name: "2026-08-05 - Title" (plus " - Part 2" for later parts).
    public static func fileStem(title: String, date: String?, part: Int, parts: Int) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>\n\r\t")
        var t = title.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        if t.count > 150 { t = String(t.prefix(150)) }
        if t.isEmpty { t = "Episode" }
        var s = (date.map { $0 + " - " } ?? "") + t
        if parts > 1 { s += " - Part \(part)" }
        if s.hasPrefix(".") { s = "_" + s }
        return s
    }

    // MARK: Helpers

    static func firstMatch(_ pattern: String, in s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)), m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    /// A <meta> tag's content by property / name / itemprop, whichever order the attributes come in.
    static func meta(_ html: String, _ key: String) -> String? {
        let k = NSRegularExpression.escapedPattern(for: key)
        return firstMatch(#"<meta[^>]+(?:property|name|itemprop)=["']"# + k + #"["'][^>]*?content=["']([^"']*)["']"#, in: html)
            ?? firstMatch(#"<meta[^>]+content=["']([^"']*)["'][^>]*?(?:property|name|itemprop)=["']"# + k + #"["']"#, in: html)
    }

    static func stripTags(_ s: String) -> String {
        s.replacingOccurrences(of: #"<[^>]*>"#, with: " ", options: .regularExpression)
    }

    static func collapse(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    /// Undoes JSON slash escaping and HTML entities in a captured link.
    static func cleanURL(_ s: String) -> String {
        unescape(s.replacingOccurrences(of: "\\/", with: "/")).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func resolve(_ link: String, against page: String) -> String? {
        guard !link.isEmpty else { return nil }
        if link.hasPrefix("http://") || link.hasPrefix("https://") { return URL(string: link) != nil ? link : nil }
        guard let base = URL(string: page), let u = URL(string: link, relativeTo: base)?.absoluteURL,
              u.scheme == "http" || u.scheme == "https" else { return nil }
        return u.absoluteString
    }

    static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "\u{2013}", "mdash": "\u{2014}",
        "lsquo": "\u{2018}", "rsquo": "\u{2019}", "ldquo": "\u{201C}", "rdquo": "\u{201D}", "hellip": "\u{2026}", "copy": "\u{00A9}",
    ]

    /// Decodes HTML entities (named ones that matter in titles, and all numeric ones).
    public static func unescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = "", i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") {
                let name = String(s[s.index(after: i)..<semi])
                var rep: String?
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    rep = UInt32(name.dropFirst(2), radix: 16).flatMap { Unicode.Scalar($0) }.map { String(Character($0)) }
                } else if name.hasPrefix("#") {
                    rep = UInt32(name.dropFirst()).flatMap { Unicode.Scalar($0) }.map { String(Character($0)) }
                } else { rep = entities[name] }
                if let rep { out += rep; i = s.index(after: semi); continue }
            }
            out.append(s[i]); i = s.index(after: i)
        }
        return out
    }

    /// yyyy-MM-dd from an ISO date/time, the given format, or a few common written forms.
    public static func parseDate(_ s: String, format: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if format.isEmpty, t.count >= 10 {
            let p = String(t.prefix(10))
            if p.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil { return p }
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        let formats = format.isEmpty ? ["MMMM d, yyyy", "MMM d, yyyy", "MMMM d yyyy", "d MMMM yyyy", "M/d/yyyy", "yyyy/MM/dd"] : [format]
        for fm in formats {
            f.dateFormat = fm
            if let d = f.date(from: t) { f.dateFormat = "yyyy-MM-dd"; return f.string(from: d) }
        }
        return nil
    }

    /// A date written into a link like /2026/11/27/...
    static func dateFromURL(_ u: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: #"/(20\d{2}|19\d{2})/(\d{2})/(\d{2})/"#),
              let m = re.firstMatch(in: u, range: NSRange(location: 0, length: (u as NSString).length)) else { return nil }
        let ns = u as NSString
        return "\(ns.substring(with: m.range(at: 1)))-\(ns.substring(with: m.range(at: 2)))-\(ns.substring(with: m.range(at: 3)))"
    }
}

/// What "Test recipe" found, without downloading anything.
public struct RecipeTestResult: Sendable {
    public var pages: [String] = []
    public var items: [RecipeItem] = []
    public var error: String?
    public var episodeURL: String?
    public var episode: RecipeEpisode?
    public var episodeError: String?
    public var olderPages: [String] = []
    public var olderCount: Int?
    public var olderError: String?
}

/// The network and disk side of recipes: fetching pages, downloading audio and tagging it with ffmpeg.
enum RecipeFetcher {
    static func userAgent(_ r: SiteRecipe) -> String {
        r.userAgent.trimmingCharacters(in: .whitespaces).isEmpty ? RecipeEngine.defaultUserAgent : r.userAgent
    }

    static func fetchText(_ urlString: String, ua: String) async throws -> String {
        guard let url = URL(string: urlString) else { throw RecipeError.badURL(urlString) }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,*/*;q=0.8", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw RecipeError.http(code, urlString) }
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    static func fetchData(_ urlString: String, ua: String) async -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              ((resp as? HTTPURLResponse)?.statusCode ?? 0) / 100 == 2 else { return nil }
        return data
    }

    /// Reads the newest listing, the first episode's page and one older page, and reports what the recipe sees there.
    static func test(_ r: SiteRecipe, sourceURL: String) async -> RecipeTestResult {
        var out = RecipeTestResult()
        if let bad = RecipeEngine.validate(r) { out.error = bad; return out }
        let ua = userAgent(r)
        out.pages = RecipeEngine.newestPages(r, sourceURL: sourceURL)
        var seen = Set<String>()
        for page in out.pages {
            do {
                let html = try await fetchText(page, ua: ua)
                for i in try RecipeEngine.parseListing(html: html, pageURL: page, pattern: r.linkPattern, dateFormat: r.dateFormat)
                where seen.insert(i.url).inserted { out.items.append(i) }
            } catch { out.error = (out.error.map { $0 + "; " } ?? "") + error.localizedDescription }
        }
        if out.items.isEmpty && out.error == nil { out.error = "The pattern matched no episode links on the listing page." }
        if let first = out.items.first {
            out.episodeURL = first.url
            do { out.episode = try RecipeEngine.parseEpisode(html: try await fetchText(first.url, ua: ua), pageURL: first.url, recipe: r) }
            catch { out.episodeError = error.localizedDescription }
        }
        out.olderPages = (0..<3).compactMap { RecipeEngine.olderPage(r, sourceURL: sourceURL, step: $0) }
        if out.olderPages.count > 1 {
            let page = out.olderPages[1]
            let pattern = r.olderLinkPattern.isEmpty ? r.linkPattern : r.olderLinkPattern
            do { out.olderCount = try RecipeEngine.parseListing(html: try await fetchText(page, ua: ua), pageURL: page, pattern: pattern, dateFormat: r.dateFormat).count }
            catch { out.olderError = error.localizedDescription }
        }
        return out
    }

    /// Downloads to "<dest>.part" and moves it into place, so a half-finished file never looks complete.
    static func download(_ urlString: String, to dest: URL, ua: String) async throws {
        guard let url = URL(string: urlString) else { throw RecipeError.badURL(urlString) }
        var req = URLRequest(url: url)
        req.timeoutInterval = 120
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        let (tmp, resp) = try await URLSession.shared.download(for: req)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw RecipeError.http(code, urlString) }
        let fm = FileManager.default
        let part = dest.appendingPathExtension("part")
        try? fm.removeItem(at: part)
        try fm.moveItem(at: tmp, to: part)
        try? fm.removeItem(at: dest)
        try fm.moveItem(at: part, to: dest)
    }

    /// The file extension for an audio link ("mp3" when the link doesn't say).
    static func ext(_ urlString: String) -> String {
        let e = (URL(string: urlString)?.pathExtension ?? "").lowercased()
        return ["mp3", "m4a", "aac", "mp4", "ogg", "opus", "flac", "wav"].contains(e) ? e : "mp3"
    }

    /// Writes title / album / artist / date / description (and the episode picture, when there is one) into the file
    /// with ffmpeg, without re-encoding. Returns false (leaving the file untouched) if ffmpeg isn't there or fails.
    static func tag(_ file: URL, ffmpegDir: String?, title: String, album: String, date: String?, comment: String?,
                    track: Int?, image: Data?) async -> Bool {
        guard let dir = ffmpegDir else { return false }
        let ffmpeg = URL(fileURLWithPath: dir + "/ffmpeg")
        let fm = FileManager.default
        let ext = file.pathExtension.lowercased()
        let out = file.deletingLastPathComponent().appendingPathComponent(".ytarr-tagging-\(UUID().uuidString).\(ext)")
        var imgFile: URL?
        if let image, ["mp3", "m4a", "mp4"].contains(ext) {
            let f = fm.temporaryDirectory.appendingPathComponent("ytarr-art-\(UUID().uuidString).jpg")
            if (try? image.write(to: f)) != nil { imgFile = f }
        }
        defer { if let imgFile { try? fm.removeItem(at: imgFile) }; try? fm.removeItem(at: out) }

        var meta = ["-metadata", "title=\(title)", "-metadata", "album=\(album)", "-metadata", "artist=\(album)",
                    "-metadata", "album_artist=\(album)", "-metadata", "genre=Podcast"]
        if let date { meta += ["-metadata", "date=\(date)"] }
        if let comment, !comment.isEmpty { meta += ["-metadata", "comment=\(comment)", "-metadata", "description=\(comment)"] }
        if let track { meta += ["-metadata", "track=\(track)"] }
        let tail = meta + (ext == "mp3" ? ["-id3v2_version", "3"] : []) + [out.path]

        for withArt in imgFile == nil ? [false] : [true, false] {
            var args = ["-y", "-hide_banner", "-loglevel", "error", "-i", file.path]
            if withArt, let imgFile {
                args += ["-i", imgFile.path, "-map", "0:a", "-map", "1:v", "-c", "copy", "-disposition:v:0", "attached_pic"]
            } else {
                args += ["-map", "0:a", "-c", "copy"]
            }
            let status = (try? await ProcessRunner.run(ffmpeg, args + tail) { _ in }) ?? -1
            if status == 0, ((try? fm.attributesOfItem(atPath: out.path))?[.size] as? NSNumber)?.intValue ?? 0 > 0 {
                _ = try? fm.replaceItemAt(file, withItemAt: out)
                return true
            }
            try? fm.removeItem(at: out)
        }
        return false
    }
}
