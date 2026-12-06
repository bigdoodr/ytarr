import Foundation

public struct SonarrSeries: Hashable, Sendable {
    public let id: Int
    public let title: String
}

public struct SonarrEpisode: Hashable, Sendable {
    public let season: Int
    public let episode: Int
    public let title: String
    public let airDate: String?     // yyyy-MM-dd
    public init(season: Int, episode: Int, title: String, airDate: String?) {
        self.season = season; self.episode = episode; self.title = title; self.airDate = airDate
    }
}

// MARK: Sonarr API

extension MediaServers {
    public static func sonarrConfigured(_ s: Settings) -> Bool {
        !(s.sonarrURL ?? "").trimmingCharacters(in: .whitespaces).isEmpty
            && !(s.sonarrAPIKey ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func sonarrHeaders(_ s: Settings) -> [String: String] {
        ["X-Api-Key": (s.sonarrAPIKey ?? "").trimmingCharacters(in: .whitespaces)]
    }

    public static func sonarrSeries(_ s: Settings) async throws -> [SonarrSeries] {
        let data = try await send(base: s.sonarrURL, path: "/api/v3/series", method: "GET", headers: sonarrHeaders(s))
        guard let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { throw Failure.unexpected }
        return list.compactMap { d in
            guard let id = (d["id"] as? NSNumber)?.intValue, let t = d["title"] as? String else { return nil }
            return SonarrSeries(id: id, title: t)
        }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// The series' episodes (specials, season 0, are left out, as Sonarr's numbering for them rarely matches files).
    public static func sonarrEpisodes(_ s: Settings, seriesID: Int) async throws -> [SonarrEpisode] {
        let data = try await send(base: s.sonarrURL, path: "/api/v3/episode?seriesId=\(seriesID)", method: "GET",
                                  headers: sonarrHeaders(s), timeout: 30)
        guard let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { throw Failure.unexpected }
        return list.compactMap { d in
            guard let se = (d["seasonNumber"] as? NSNumber)?.intValue, se > 0,
                  let ep = (d["episodeNumber"] as? NSNumber)?.intValue else { return nil }
            let air = (d["airDate"] as? String).map { String($0.prefix(10)) }
            return SonarrEpisode(season: se, episode: ep, title: d["title"] as? String ?? "", airDate: air)
        }
    }

    /// Asks Sonarr to import the episode files in a folder (Activity > Queue / Wanted > Manual Import does the same).
    public static func sonarrImport(_ s: Settings, folder: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["name": "DownloadedEpisodesScan", "path": folder, "importMode": "Move"])
        _ = try await send(base: s.sonarrURL, path: "/api/v3/command", method: "POST", headers: sonarrHeaders(s), body: body)
    }
}

// MARK: Matching files to episodes

/// Works out which TV episode a downloaded file is from its name, for shows whose uploads are named by air date,
/// broadcast number or guests rather than S01E01 (common on archive.org).
public enum EpisodeMatcher {
    public enum Confidence: String, Sendable, Comparable {
        case low, medium, high
        public static func < (a: Confidence, b: Confidence) -> Bool {
            let order: [Confidence] = [.low, .medium, .high]
            return order.firstIndex(of: a)! < order.firstIndex(of: b)!
        }
    }

    public struct Match: Sendable, Hashable {
        public let episode: SonarrEpisode
        public let how: String
        public let confidence: Confidence
    }

    public struct Lookups: Sendable {
        var byDate: [String: SonarrEpisode] = [:]
        var byYear: [String: [SonarrEpisode]] = [:]
        var bySxE: [String: SonarrEpisode] = [:]
        var byAbsolute: [Int: SonarrEpisode] = [:]   // broadcast order: 1 = the first aired episode
    }

    public static func lookups(_ episodes: [SonarrEpisode]) -> Lookups {
        var l = Lookups()
        for e in episodes {
            l.bySxE["\(e.season)x\(e.episode)"] = e
            if let d = e.airDate, d.count == 10 {
                l.byDate[d] = e
                l.byYear[String(d.prefix(4)), default: []].append(e)
            }
        }
        let aired = episodes.filter { ($0.airDate ?? "").count == 10 }
            .sorted { ($0.airDate!, $0.season, $0.episode) < ($1.airDate!, $1.season, $1.episode) }
        for (i, e) in aired.enumerated() { l.byAbsolute[i + 1] = e }
        return l
    }

    static let months = ["january", "february", "march", "april", "may", "june", "july", "august",
                         "september", "october", "november", "december"]
    static let stopWords: Set<String> = ["and", "the", "a", "of", "in", "with", "guest", "stars", "jr", "sr", "no",
                                         "show", "special", "anniversary", "episode", "part"]

    private static func groups(_ pattern: String, _ s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) else { return nil }
        return (1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : (s as NSString).substring(with: m.range(at: $0)) }
    }

    private static func date(_ y: String, _ m: Int, _ d: Int) -> String? {
        guard (1...12).contains(m), (1...31).contains(d) else { return nil }
        return y + String(format: "-%02d-%02d", m, d)
    }

    /// Strips the parts YTArr's own file names add: an upload-date prefix, a trailing [id] and the extension.
    static func cleaned(_ fileName: String) -> String {
        var n = fileName.lowercased()
        n = n.replacingOccurrences(of: #"\.[a-z0-9]{2,4}$"#, with: "", options: .regularExpression)
        n = n.replacingOccurrences(of: #"^\d{8}\s*-\s*"#, with: "", options: .regularExpression)
        n = n.replacingOccurrences(of: #"\s*\[[^\]]*\]\s*$"#, with: "", options: .regularExpression)
        return n
    }

    /// Tries, most reliable first: "No 83" broadcast number, S01E02, a written date ("february 18 1989"),
    /// a numeric date (12-8-1973 or 1973-12-08), then guest/title words within the year in the name.
    /// Returns the match, or nil and why.
    public static func match(_ fileName: String, showName: String, _ l: Lookups) -> (match: Match?, reason: String) {
        let name = cleaned(fileName)

        if let g = groups(#"\bno[.\s_-]?(\d+)\b"#, name), let n = Int(g[0]), let e = l.byAbsolute[n] {
            return (Match(episode: e, how: "broadcast No. \(n)", confidence: .high), "")
        }
        if let g = groups(#"s[\s_-]?(\d{1,3})[\s_.-]?e[\s_-]?(\d{1,4})"#, name), let s = Int(g[0]), let ep = Int(g[1]),
           let e = l.bySxE["\(s)x\(ep)"] {
            return (Match(episode: e, how: "S\(s)E\(ep) in the name", confidence: .high), "")
        }
        let monthAlt = months.joined(separator: "|")
        if let g = groups("(\(monthAlt))[\\s_.,-]+(\\d{1,2})(?:st|nd|rd|th)?[\\s_.,-]+(\\d{4})", name),
           let mi = months.firstIndex(of: g[0]), let d = Int(g[1]), let iso = date(g[2], mi + 1, d), let e = l.byDate[iso] {
            return (Match(episode: e, how: "date \(iso)", confidence: .high), "")
        }
        if let g = groups(#"(?<!\d)((?:19|20)\d{2})[-_.](\d{1,2})[-_.](\d{1,2})(?!\d)"#, name),
           let m = Int(g[1]), let d = Int(g[2]), let iso = date(g[0], m, d), let e = l.byDate[iso] {
            return (Match(episode: e, how: "date \(iso)", confidence: .high), "")
        }
        if let g = groups(#"(?<!\d)(\d{1,2})[-_.](\d{1,2})[-_.]((?:19|20)\d{2})(?!\d)"#, name),
           let m = Int(g[0]), let d = Int(g[1]), let iso = date(g[2], m, d), let e = l.byDate[iso] {
            return (Match(episode: e, how: "date \(iso)", confidence: .high), "")
        }

        guard let yg = groups(#"(?<!\d)((?:19[3-9]|20[0-4])\d)(?!\d)"#, name) else { return (nil, "no date, number or year in the name") }
        let year = yg[0]
        var stop = stopWords
        stop.formUnion(showName.lowercased().split { !$0.isLetter }.map(String.init))
        let tokens = Set(name.split { !$0.isLetter }.map(String.init).filter { $0.count > 2 && !stop.contains($0) })
        var best = 0
        var bestEp: SonarrEpisode?
        for e in l.byYear[year] ?? [] {
            let words = Set(e.title.lowercased().split { !$0.isLetter }.map(String.init)).subtracting(stop)
            let score = tokens.intersection(words).count
            if score > best { best = score; bestEp = e }
        }
        guard let e = bestEp, best > 0 else { return (nil, "nothing in \(year) shares words with the name") }
        let conf: Confidence = best >= 3 ? .high : best == 2 ? .medium : .low
        return (Match(episode: e, how: "\(best) title word\(best == 1 ? "" : "s") in \(year)", confidence: conf), "")
    }

    /// "Show - S01E02 - Title.ext", the naming Sonarr recognises.
    public static func fileName(show: String, _ e: SonarrEpisode, ext: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?*|\"<>")
        func clean(_ s: String) -> String { s.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces) }
        let t = clean(e.title)
        return "\(clean(show)) - " + String(format: "S%02dE%02d", e.season, e.episode) + (t.isEmpty ? "" : " - \(t)")
            + (ext.isEmpty ? "" : ".\(ext)")
    }
}

/// One proposed rename on the "Match to Sonarr" page.
public struct SonarrRename: Sendable, Hashable {
    public let path: String
    public let newPath: String?
    public let match: EpisodeMatcher.Match?
    public let reason: String
    public let clash: Bool          // a different file already has the new name
}

public enum SonarrRenamer {
    static let videoExts: Set<String> = ["mp4", "mkv", "avi", "mov", "m4v", "webm", "mpg", "mpeg", "ts"]

    /// Proposed renames for video files (already named files are left out).
    public static func plan(paths: [String], showName: String, episodes: [SonarrEpisode]) -> [SonarrRename] {
        let l = EpisodeMatcher.lookups(episodes)
        var out: [SonarrRename] = [], seen = Set<String>()
        for p in paths where seen.insert(p).inserted {
            let url = URL(fileURLWithPath: p)
            let ext = url.pathExtension.lowercased()
            guard videoExts.contains(ext), FileManager.default.fileExists(atPath: p) else { continue }
            let r = EpisodeMatcher.match(url.lastPathComponent, showName: showName, l)
            guard let m = r.match else { out.append(SonarrRename(path: p, newPath: nil, match: nil, reason: r.reason, clash: false)); continue }
            let np = url.deletingLastPathComponent().appendingPathComponent(EpisodeMatcher.fileName(show: showName, m.episode, ext: url.pathExtension)).path
            if np == p { continue }
            out.append(SonarrRename(path: p, newPath: np, match: m, reason: "", clash: FileManager.default.fileExists(atPath: np)))
        }
        return out
    }

    /// Renames the video and its sidecars (same name, other extension). Returns old -> new video paths that worked.
    public static func apply(_ renames: [SonarrRename]) -> [String: String] {
        let fm = FileManager.default
        var done: [String: String] = [:]
        for r in renames {
            guard let np = r.newPath, !r.clash, !fm.fileExists(atPath: np) else { continue }
            let old = URL(fileURLWithPath: r.path)
            let oldStem = old.deletingPathExtension().lastPathComponent
            let newStem = URL(fileURLWithPath: np).deletingPathExtension().lastPathComponent
            let sidecars = Cleanup.files(forVideoAt: r.path).dropFirst()
            guard (try? fm.moveItem(atPath: r.path, toPath: np)) != nil else { continue }
            done[r.path] = np
            for f in sidecars {
                let suffix = String(f.lastPathComponent.dropFirst(oldStem.count))
                try? fm.moveItem(at: f, to: f.deletingLastPathComponent().appendingPathComponent(newStem + suffix))
            }
        }
        return done
    }
}
