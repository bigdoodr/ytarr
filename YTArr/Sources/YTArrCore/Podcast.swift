import Foundation

/// Per-source podcast RSS feeds: lets a podcast app (or anything that reads RSS) follow a source's downloaded files.
enum PodcastFeed {
    struct Item {
        var id: String, title: String, pub: Date, duration: String, bytes: Int, ext: String, path: String
    }

    static func mime(_ ext: String) -> String {
        switch ext.lowercased() {
        case "mp3": return "audio/mpeg"
        case "m4a", "aac": return "audio/mp4"
        case "opus", "ogg": return "audio/ogg"
        case "flac": return "audio/flac"
        case "wav": return "audio/wav"
        case "mp4", "m4v": return "video/mp4"
        case "webm": return "video/webm"
        case "mkv": return "video/x-matroska"
        case "mov": return "video/quicktime"
        default: return "application/octet-stream"
        }
    }

    static func rfc822(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return f.string(from: d)
    }

    private static func uploadDate(_ s: String?) -> Date? {
        guard let s, s.count == 10 else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "GMT"); f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s + " 12:00")
    }

    /// Episodes for the files that still exist, newest first (upload date when known, else when it was downloaded).
    static func items(records: [DownloadRecord], catalog: [CatalogEntry], limit: Int = 500) -> [Item] {
        var byID: [String: CatalogEntry] = [:]
        for e in catalog where byID[e.id] == nil { byID[e.id] = e }
        var seen = Set<String>(), out: [Item] = []
        for r in records where seen.insert(r.videoID).inserted {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: r.path),
                  let size = (attrs[.size] as? NSNumber)?.intValue else { continue }
            let c = byID[r.videoID]
            out.append(Item(id: r.videoID, title: r.title, pub: uploadDate(c?.date) ?? r.date, duration: c?.duration ?? "",
                            bytes: size, ext: (r.path as NSString).pathExtension, path: r.path))
        }
        out.sort { $0.pub > $1.pub }
        return Array(out.prefix(limit))
    }

    static func xml(title: String, feedLink: String, mediaBase: String, items: [Item]) -> String {
        var s = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
        <channel>
        <title>\(NFO.escape(title))</title>
        <link>\(NFO.escape(feedLink))</link>
        <description>\(NFO.escape(title)) (downloaded by YTArr)</description>
        <language>en</language>
        <itunes:explicit>false</itunes:explicit>

        """
        for i in items {
            let url = mediaBase + i.id + (i.ext.isEmpty ? "" : "." + i.ext)
            s += "<item><title>\(NFO.escape(i.title))</title><guid isPermaLink=\"false\">\(NFO.escape(i.id))</guid>"
            s += "<pubDate>\(rfc822(i.pub))</pubDate>"
            s += "<enclosure url=\"\(NFO.escape(url))\" length=\"\(i.bytes)\" type=\"\(mime(i.ext))\"/>"
            if !i.duration.isEmpty { s += "<itunes:duration>\(NFO.escape(i.duration))</itunes:duration>" }
            s += "</item>\n"
        }
        return s + "</channel>\n</rss>\n"
    }
}
