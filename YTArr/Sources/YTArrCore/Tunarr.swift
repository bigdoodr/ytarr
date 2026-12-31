import Foundation

/// The order a source's videos get in its Tunarr playlist.
public enum TunarrOrder: String, Codable, CaseIterable, Sendable {
    case oldest     // oldest upload first
    case newest     // newest upload first
    case listed     // the order YouTube lists them in (a playlist's own order)
    case shuffled   // mixed up, but the same way every time, so an update doesn't reshuffle what is already there

    public var label: String {
        switch self {
        case .oldest: return "Oldest first"
        case .newest: return "Newest first"
        case .listed: return "As listed on YouTube"
        case .shuffled: return "Shuffled"
        }
    }
}

/// Sends a source's videos to Tunarr, so its channels can stream them from YouTube without a local file.
/// Each video becomes a Tunarr "remote stream" (title, link and length), and the source becomes one Tunarr playlist
/// in the chosen order. Tunarr stores no upload date for remote streams, so the order has to come from here.
public enum Tunarr {
    /// What Tunarr asks yt-dlp for: H.264 with AAC up to 1080p, like the built-in 1080p profile.
    static let format = "bv*[height<=1080][vcodec^=avc1]+ba[ext=m4a]/b[height<=1080]"
    /// Ends the description of every remote stream added here. Streams without it are somebody else's and are left alone.
    static let mark = "Added by YTArr"

    public static func configured(_ s: Settings) -> Bool { !(s.tunarrURL ?? "").trimmingCharacters(in: .whitespaces).isEmpty }

    // MARK: Choosing and ordering

    /// One video to send.
    public struct Item: Equatable, Sendable {
        public let videoID: String
        public let title: String
        public let url: String
        public let durationMs: Int
    }

    /// What will be sent, and how many videos were left out because Tunarr couldn't play or schedule them.
    public struct Plan: Equatable, Sendable {
        public var items: [Item] = []
        public var noLength = 0        // no length known yet (Tunarr needs one)
        public var unavailable = 0     // age-restricted, private, members only or removed
    }

    /// Picks and orders a source's videos. Throws when the title filter isn't a valid pattern, instead of sending everything.
    public static func plan(_ src: Source, _ catalog: [CatalogEntry]) throws -> Plan {
        let filter = (src.tunarrTitle ?? "").trimmingCharacters(in: .whitespaces)
        let regex: NSRegularExpression?
        if filter.isEmpty { regex = nil } else {
            guard let r = try? NSRegularExpression(pattern: filter, options: [.caseInsensitive]) else { throw Failure.badTitleFilter }
            regex = r
        }
        var plan = Plan()
        var seen = Set<String>()
        for e in ordered(catalog, order: src.tunarrOrder ?? .oldest, isChannel: src.kind == .channel, seed: src.id.uuidString) {
            guard e.ignored != true, seen.insert(e.id).inserted else { continue }
            if e.section == "short" && src.skipShorts || e.section == "live" && src.skipLive { continue }
            if let r = regex, r.firstMatch(in: e.title, range: NSRange(e.title.startIndex..., in: e.title)) == nil { continue }
            if e.unavailable != nil || ["[private video]", "[deleted video]"].contains(e.title.lowercased()) { plan.unavailable += 1; continue }
            guard let ms = milliseconds(e.duration) else { plan.noLength += 1; continue }
            plan.items.append(Item(videoID: e.id, title: e.title, url: "https://www.youtube.com/watch?v=\(e.id)", durationMs: ms))
        }
        return plan
    }

    /// "1:08:18" -> 4,098,000. Nil for blank, zero or anything that isn't a length.
    static func milliseconds(_ duration: String) -> Int? {
        let parts = duration.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...4).contains(parts.count), !parts.contains(nil) else { return nil }
        let units = [1, 60, 3600, 86_400]
        var seconds = 0
        for (i, p) in parts.reversed().enumerated() {
            guard let p, p >= 0, p < 100_000 else { return nil }
            seconds += p * units[i]
        }
        return seconds > 0 ? seconds * 1000 : nil
    }

    static func ordered(_ list: [CatalogEntry], order: TunarrOrder, isChannel: Bool, seed: String) -> [CatalogEntry] {
        switch order {
        case .listed: return list
        case .newest: return oldestFirst(list, isChannel: isChannel).reversed()
        case .oldest: return oldestFirst(list, isChannel: isChannel)
        case .shuffled:
            return list.map { (fnv(seed + $0.id), $0) }.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1.id < $1.1.id }.map(\.1)
        }
    }

    /// A channel's tabs are listed newest first, which is more exact than the dates: most of those are rough ("2 years
    /// ago") until they have been looked up. So each tab keeps its order, and dates only decide how the tabs interleave.
    /// A playlist can be in any order, so there the dates decide. Videos of the same day keep the playlist's order (part 1
    /// before part 2), and an undated one stays with the video before it.
    private static func oldestFirst(_ list: [CatalogEntry], isChannel: Bool) -> [CatalogEntry] {
        func day(_ e: CatalogEntry) -> String? { (e.date ?? "").isEmpty ? nil : e.date }
        guard isChannel else {
            var last = ""
            let dated = list.enumerated().map { i, e -> (String, Int, CatalogEntry) in last = day(e) ?? last; return (last, i, e) }
            return dated.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }.map(\.2)
        }
        var tabs = [nil, "short", "live"].map { s in list.filter { $0.section == s }[...] }
        var out: [CatalogEntry] = []
        while let next = tabs.indices.filter({ !tabs[$0].isEmpty })
            .max(by: { (day(tabs[$0].first!) ?? "9999", $1) < (day(tabs[$1].first!) ?? "9999", $0) }) {   // a tie goes to the earlier tab
            out.append(tabs[next].removeFirst())
        }
        return out.reversed()
    }

    /// A stable hash (Swift's own changes on every launch).
    static func fnv(_ s: String) -> UInt64 {
        s.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }

    // MARK: Talking to Tunarr

    public enum Failure: LocalizedError, Equatable {
        case badURL, unexpected, badTitleFilter, cancelled
        case http(Int, String)
        case nameTaken(String)
        case empty
        case tooManyGone(have: Int, now: Int)
        public var errorDescription: String? {
            switch self {
            case .badURL: return "the Tunarr address isn't a valid URL"
            case .unexpected: return "unexpected response from Tunarr"
            case .badTitleFilter: return "the title filter for Tunarr isn't a valid pattern"
            case .cancelled: return "cancelled"
            case .http(let code, let why): return "Tunarr answered HTTP \(code)" + (why.isEmpty ? "" : ": \(why)")
            case .nameTaken(let n): return "Tunarr already has a playlist named \"\(n)\" that this source didn't make. Pick another name for it"
            case .empty: return "no videos to send, so the playlist was left as it is"
            case .tooManyGone(let have, let now):
                return "the playlist would drop from \(have) to \(now) videos, so it was left as it is. Press Send to Tunarr on the Browse page if that's right"
            }
        }
    }

    /// Sends one request and returns the status and body. Tests put a stand-in here.
    public typealias Transport = @Sendable (_ method: String, _ path: String, _ body: Data?) async throws -> (Int, Data)

    /// Requests to the address in Settings. Tunarr's API needs no key.
    static func transport(_ address: String?) throws -> Transport {
        var base = (address ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.contains("://") { base = "http://" + base }
        while base.hasSuffix("/") { base.removeLast() }
        guard let u = URL(string: base), u.host != nil else { throw Failure.badURL }
        let root = base
        return { method, path, body in
            guard let url = URL(string: root + "/api" + path) else { throw Failure.badURL }
            var req = URLRequest(url: url, timeoutInterval: 60)
            req.httpMethod = method
            if let body { req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw Failure.unexpected }
            return (http.statusCode, data)
        }
    }

    private static func json(_ send: Transport, _ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> Any {
        let data = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        let (code, reply) = try await send(method, path, data)
        guard (200..<300).contains(code) else {
            let o = try? JSONSerialization.jsonObject(with: reply, options: [.fragmentsAllowed])
            let why = (o as? [String: Any]).flatMap { $0["message"] as? String ?? $0["error"] as? String } ?? o as? String ?? ""
            throw Failure.http(code, String(why.prefix(200)))
        }
        return reply.isEmpty ? [String: Any]() : try JSONSerialization.jsonObject(with: reply)
    }

    /// Tunarr's version, whether it has yt-dlp, and how many playlists it has, for the Test button.
    public static func test(_ s: Settings) async throws -> String {
        let send = try transport(s.tunarrURL)
        let version = (try await json(send, "GET", "/version") as? [String: Any])?["tunarr"] as? String
        guard let shows = try await json(send, "GET", "/custom-shows") as? [[String: Any]] else { throw Failure.unexpected }
        let tools = try? await json(send, "GET", "/system/remote-stream-tools") as? [String: Any]
        let ytdlp = (tools?["ytDlp"] as? [String: Any])?["available"] as? Bool
        return "connected\(version.map { ", version \($0)" } ?? ""). \(shows.count) playlist\(shows.count == 1 ? "" : "s"). "
            + (ytdlp == true ? "It can use yt-dlp." : "It can't find yt-dlp yet: set its path in Tunarr under Settings > FFmpeg > Remote Stream Tools.")
    }

    private struct Remote { var id: String; var title: String; var durationMs: Double }

    /// The remote streams added here earlier, by link.
    private static func ours(_ send: Transport) async throws -> [String: Remote] {
        var out: [String: Remote] = [:], page = 1, read = 0
        while true {
            guard let r = try await json(send, "GET", "/remote-programs?page=\(page)&limit=200") as? [String: Any],
                  let list = r["result"] as? [[String: Any]], let total = r["total"] as? Int else { throw Failure.unexpected }
            for p in list {
                guard let id = p["id"] as? String, let url = p["streamUrl"] as? String, p["provider"] as? String == "yt-dlp",
                      (p["description"] as? String)?.hasSuffix(mark) == true else { continue }
                out[url] = Remote(id: id, title: p["title"] as? String ?? "", durationMs: (p["durationMs"] as? NSNumber)?.doubleValue ?? 0)
            }
            read += list.count; page += 1
            if list.isEmpty || read >= total { return out }
        }
    }

    public struct Result: Equatable, Sendable {
        public var showID: String
        public var fingerprint: String   // of what the playlist holds now, so an unchanged one isn't sent again
        public var count: Int
        public var added = 0             // videos Tunarr didn't have yet
        public var changed = true
    }

    /// Makes the playlist hold exactly `items`, in order. `showID` and `fingerprint` come from the last time.
    /// `force` (the Send to Tunarr button) also accepts a playlist that shrinks a lot. YTArr only ever writes to a playlist
    /// it made and never deletes anything in Tunarr: a video that drops out leaves the playlist and stays under Remote Streams.
    static func sync(_ items: [Item], name: String, showID: String?, fingerprint: String?, force: Bool, send: Transport,
                     progress: (Int, Int) async -> Void = { _, _ in }, cancelled: () async -> Bool = { false }) async throws -> Result {
        guard !items.isEmpty else { throw Failure.empty }

        // Find the playlist first, so a problem with it shows up before anything is added.
        var show: (id: String, name: String, count: Int)?
        if let id = showID {
            do {
                guard let s = try await json(send, "GET", "/custom-shows/\(id)") as? [String: Any] else { throw Failure.unexpected }
                show = (id, s["name"] as? String ?? "", s["contentCount"] as? Int ?? 0)
            } catch Failure.http(404, _) {}   // deleted in Tunarr: make a new one
        }
        if show?.name != name {
            guard let all = try await json(send, "GET", "/custom-shows") as? [[String: Any]] else { throw Failure.unexpected }
            if all.contains(where: { $0["name"] as? String == name && $0["id"] as? String != show?.id }) { throw Failure.nameTaken(name) }
        }
        if let have = show?.count, !force, have - items.count > 5, items.count * 4 < have * 3 {
            throw Failure.tooManyGone(have: have, now: items.count)
        }

        let now = String(fnv(name + "\n" + items.map { "\($0.videoID) \($0.durationMs) \($0.title)" }.joined(separator: "\n")), radix: 16)
        if let s = show, !force, now == fingerprint, s.count == items.count {
            return Result(showID: s.id, fingerprint: now, count: items.count, changed: false)
        }

        var known = try await ours(send)
        var added = 0
        for (i, it) in items.enumerated() {
            if await cancelled() { throw Failure.cancelled }
            if let r = known[it.url] {
                // A changed title or length (a premiere, an edited video) is passed on.
                if r.title != it.title || abs(r.durationMs - Double(it.durationMs)) >= 1000 {
                    _ = try await json(send, "PUT", "/remote-programs/\(r.id)", ["title": it.title, "durationMs": it.durationMs])
                }
                continue
            }
            await progress(i + 1, items.count)
            let body: [String: Any] = ["title": it.title, "description": mark, "streamUrl": it.url, "provider": "yt-dlp",
                                       "thumbnailUrl": "https://i.ytimg.com/vi/\(it.videoID)/hqdefault.jpg",
                                       "durationBehavior": "finite", "durationMs": it.durationMs, "qualityPreference": format]
            guard let r = try await json(send, "POST", "/remote-programs", body) as? [String: Any],
                  let id = r["id"] as? String else { throw Failure.unexpected }
            known[it.url] = Remote(id: id, title: it.title, durationMs: Double(it.durationMs)); added += 1
        }

        let programs: [[String: Any]] = items.compactMap { it in
            known[it.url].map { ["type": "content", "id": $0.id, "duration": it.durationMs] }
        }
        let id: String
        if let s = show {
            _ = try await json(send, "PUT", "/custom-shows/\(s.id)", ["name": name, "programs": programs, "enableSync": false])
            id = s.id
        } else {
            let body: [String: Any] = ["name": name, "programs": programs, "syncMediaSourceId": NSNull(),
                                       "syncMediaSourceType": NSNull(), "syncExternalPlaylistId": NSNull()]
            guard let s = try await json(send, "POST", "/custom-shows", body) as? [String: Any],
                  let new = s["id"] as? String else { throw Failure.unexpected }
            id = new
        }
        return Result(showID: id, fingerprint: now, count: items.count, added: added)
    }
}
