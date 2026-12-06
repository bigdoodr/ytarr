import Foundation

/// archive.org searches as sources: an archive.org search link is listed through archive.org's search API
/// (yt-dlp can download archive.org items but can't list a search), and the items are then downloaded with yt-dlp.
public enum ArchiveSearch {
    /// The search an archive.org search link stands for, or nil when the URL isn't one.
    /// Works with the search page (archive.org/search?query=...), its older form (search.php) and advancedsearch.php.
    /// Filters the search page adds (`and[]=mediatype:"movies"`) are kept.
    public static func query(from url: String) -> String? {
        guard let c = URLComponents(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = c.host?.lowercased(), host == "archive.org" || host.hasSuffix(".archive.org") else { return nil }
        let path = c.path.lowercased()
        guard path.hasPrefix("/search") || path.hasPrefix("/advancedsearch") else { return nil }
        // Search links write spaces as "+", which URLComponents leaves alone.
        let items = (c.percentEncodedQueryItems ?? []).map {
            URLQueryItem(name: $0.name.removingPercentEncoding ?? $0.name,
                         value: $0.value.map { $0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? $0 })
        }
        guard var q = items.first(where: { $0.name == "query" || $0.name == "q" })?.value?
                .trimmingCharacters(in: .whitespaces), !q.isEmpty else { return nil }
        let filters = items.filter { $0.name == "and[]" }.compactMap(\.value).filter { !$0.isEmpty }
        if !filters.isEmpty { q = "(\(q))" + filters.map { " AND \($0)" }.joined() }
        return q
    }

    public static func isSearch(_ url: String) -> Bool { query(from: url) != nil }

    /// The search API call for one page of results, newest uploads first.
    static func apiURL(query: String, page: Int, rows: Int) -> URL? {
        var c = URLComponents(string: "https://archive.org/advancedsearch.php")!
        c.queryItems = [URLQueryItem(name: "q", value: query)]
            + ["identifier", "title", "date", "publicdate"].map { URLQueryItem(name: "fl[]", value: $0) }
            + [URLQueryItem(name: "sort[]", value: "publicdate desc"),
               URLQueryItem(name: "rows", value: String(rows)),
               URLQueryItem(name: "page", value: String(page)),
               URLQueryItem(name: "output", value: "json")]
        return c.url
    }

    /// Catalog entries from one page of search results, plus the total number of results.
    static func parse(_ data: Data) -> (entries: [CatalogEntry], total: Int)? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let resp = root["response"] as? [String: Any],
              let docs = resp["docs"] as? [[String: Any]] else { return nil }
        let total = (resp["numFound"] as? NSNumber)?.intValue ?? docs.count
        func str(_ v: Any?) -> String? {
            if let s = v as? String { return s }
            if let a = v as? [Any] { return a.first as? String }
            return nil
        }
        let entries = docs.compactMap { d -> CatalogEntry? in
            guard let id = str(d["identifier"]), !id.isEmpty else { return nil }
            var e = CatalogEntry(id: id, key: "ArchiveOrg", title: str(d["title"]) ?? id, duration: "",
                                 url: "https://archive.org/details/\(id)")
            // The item's own date (often the original air date) when it has one, else when it was uploaded.
            if let d = str(d["date"]) ?? str(d["publicdate"]), d.count >= 10 { e.date = String(d.prefix(10)) }
            return e
        }
        return (entries, total)
    }

    /// Every result of a search (up to `limit`), newest uploads first.
    static func list(query: String, limit: Int = 5000) async throws -> [CatalogEntry] {
        var out: [CatalogEntry] = [], seen = Set<String>(), page = 1
        let rows = 200
        while out.count < limit {
            guard let url = apiURL(query: query, page: page, rows: rows) else { throw MediaServers.Failure.badURL }
            var req = URLRequest(url: url, timeoutInterval: 30)
            req.setValue("YTArr", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { throw MediaServers.Failure.http(code) }
            guard let r = parse(data) else { throw MediaServers.Failure.unexpected }
            for e in r.entries where seen.insert(e.id).inserted { out.append(e) }
            if r.entries.isEmpty || page * rows >= r.total { break }
            page += 1
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        return Array(out.prefix(limit))
    }
}
