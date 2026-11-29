import Foundation

/// Exact upload dates from a channel's or playlist's public RSS feed (it lists the newest ~15 videos), no yt-dlp needed.
enum FeedDates {
    static func feedURL(channelID: String?, playlistID: String?) -> URL? {
        if let c = channelID, c.hasPrefix("UC") { return URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=\(c)") }
        if let p = playlistID, !p.isEmpty { return URL(string: "https://www.youtube.com/feeds/videos.xml?playlist_id=\(p)") }
        return nil
    }

    static func playlistID(from url: String) -> String? {
        URLComponents(string: url)?.queryItems?.first { $0.name == "list" }?.value
    }

    static func channelID(from url: String) -> String? {
        guard let r = url.range(of: "/channel/") else { return nil }
        let id = url[r.upperBound...].prefix { $0 != "/" && $0 != "?" }
        return id.hasPrefix("UC") ? String(id) : nil
    }

    /// video id -> "yyyy-MM-dd". Empty when the feed can't be fetched (private channel, offline, ...).
    static func fetch(channelID: String?, playlistID: String?) async -> [String: String] {
        guard let url = feedURL(channelID: channelID, playlistID: playlistID) else { return [:] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return [:] }
        return parse(data)
    }

    static func parse(_ data: Data) -> [String: String] {
        let parser = XMLParser(data: data)
        let d = Collector()
        parser.delegate = d
        _ = parser.parse()
        return d.dates
    }

    private final class Collector: NSObject, XMLParserDelegate {
        var dates: [String: String] = [:]
        private var text = "", id: String?, published: String?, inEntry = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            text = ""
            if name == "entry" { inEntry = true; id = nil; published = nil }
        }
        func parser(_ parser: XMLParser, foundCharacters s: String) { text += s }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard inEntry else { return }
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "yt:videoId": id = t
            case "published": published = t
            case "entry":
                if let i = id, let p = published, p.count >= 10 { dates[i] = String(p.prefix(10)) }
                inEntry = false
            default: break
            }
        }
    }
}
