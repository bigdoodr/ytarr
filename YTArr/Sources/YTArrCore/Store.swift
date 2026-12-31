import Foundation

/// JSON-backed persistent state. Personal-scale data, so a single atomic file is plenty.
public actor Store {
    public struct State: Codable, Sendable {
        public var version = 1
        public var settings = Settings()
        public var profiles: [Profile] = Profile.builtins
        public var sources: [Source] = []
        public var history: [DownloadRecord] = []
        public var recipes: [SiteRecipe]? = nil   // optional so state files from before recipes still load
        public var pendingDownloads: [String: [String]]? = nil   // source id -> picked videos waiting out a pause
    }

    private var state: State
    private let url: URL

    public init(url: URL = AppPaths.stateFile) {
        self.url = url
        if let data = try? Data(contentsOf: url) {
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            if var s = try? dec.decode(State.self, from: data) {
                // Built-in profiles saved before .nfo/thumbnail support existed pick up the new defaults once.
                for i in s.profiles.indices where s.profiles[i].nfoStyle == nil && s.profiles[i].writeThumbnail == nil {
                    if let b = Profile.builtins.first(where: { $0.id == s.profiles[i].id }) {
                        s.profiles[i].nfoStyle = b.nfoStyle; s.profiles[i].writeThumbnail = b.writeThumbnail
                    }
                }
                for i in s.profiles.indices where s.profiles[i].albumTag == nil && s.profiles[i].artistTag == nil {
                    if let b = Profile.builtins.first(where: { $0.id == s.profiles[i].id }) {
                        s.profiles[i].albumTag = b.albumTag; s.profiles[i].artistTag = b.artistTag
                    }
                }
                state = s; return
            }
            // Unreadable state: keep a copy rather than silently overwriting it.
            try? FileManager.default.copyItem(at: url, to: url.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970))"))
        }
        state = State()
    }

    public func snapshot() -> State { state }

    /// Re-reads state.json after a restore. Returns false (and keeps the current state) if it can't be read.
    public func reload() -> Bool {
        guard let data = try? Data(contentsOf: url) else { return false }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let s = try? dec.decode(State.self, from: data) else { return false }
        state = s
        return true
    }
    public func source(_ id: UUID) -> Source? { state.sources.first { $0.id == id } }
    public func profile(_ id: UUID) -> Profile? { state.profiles.first { $0.id == id } }

    private func save() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(state) else { return }
        try? data.write(to: url, options: .atomic)
    }

    public func upsert(_ p: Profile) {
        if let i = state.profiles.firstIndex(where: { $0.id == p.id }) { state.profiles[i] = p } else { state.profiles.append(p) }
        save()
    }
    /// Returns false if the profile is still used by a source.
    public func deleteProfile(_ id: UUID) -> Bool {
        if state.sources.contains(where: { $0.profileID == id }) { return false }
        state.profiles.removeAll { $0.id == id }; save(); return true
    }
    public func upsert(_ s: Source) {
        if let i = state.sources.firstIndex(where: { $0.id == s.id }) { state.sources[i] = s } else { state.sources.append(s) }
        save()
    }
    public func deleteSource(_ id: UUID) {
        state.sources.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: archiveURL(for: id))
        for k in [CatalogKind.videos, .playlists] { try? FileManager.default.removeItem(at: catalogURL(for: id, kind: k)) }
        try? FileManager.default.removeItem(at: episodesURL(for: id))
        save()
    }
    // MARK: Picked downloads held through a pause (kept in state.json, so a restart doesn't lose them)

    public func holdDownloads(_ id: UUID, _ videoIDs: [String]) {
        guard !videoIDs.isEmpty else { return }
        var all = state.pendingDownloads ?? [:]
        var list = all[id.uuidString] ?? []
        for v in videoIDs where !list.contains(v) { list.append(v) }
        all[id.uuidString] = list
        state.pendingDownloads = all; save()
    }

    /// Hands back (and forgets) every held pick, for sources that still exist.
    public func takePendingDownloads() -> [(UUID, [String])] {
        guard let all = state.pendingDownloads, !all.isEmpty else { return [] }
        state.pendingDownloads = nil; save()
        return all.compactMap { k, v in
            guard let id = UUID(uuidString: k), state.sources.contains(where: { $0.id == id }), !v.isEmpty else { return nil }
            return (id, v)
        }.sorted { $0.0.uuidString < $1.0.uuidString }
    }

    public func pendingDownloadCount() -> Int { (state.pendingDownloads ?? [:]).values.reduce(0) { $0 + $1.count } }

    // MARK: Site recipes

    public func recipe(_ id: UUID) -> SiteRecipe? { state.recipes?.first { $0.id == id } }
    public func upsert(_ r: SiteRecipe) {
        var list = state.recipes ?? []
        if let i = list.firstIndex(where: { $0.id == r.id }) { list[i] = r } else { list.append(r) }
        state.recipes = list; save()
    }
    /// Returns false if a source still uses the recipe.
    public func deleteRecipe(_ id: UUID) -> Bool {
        if state.sources.contains(where: { $0.recipeID == id }) { return false }
        state.recipes?.removeAll { $0.id == id }; save(); return true
    }

    /// The ids in a source's download archive (what counts as "already had").
    public func archivedIDs(_ id: UUID) -> Set<String> {
        let text = (try? String(contentsOf: archiveURL(for: id), encoding: .utf8)) ?? ""
        return Set(text.split(separator: "\n").compactMap { line in
            line.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init)
        })
    }

    public func update(settings: Settings) { state.settings = settings; save() }
    public func mutateSettings(_ f: (inout Settings) -> Void) { f(&state.settings); save() }
    public func mutateSource(_ id: UUID, _ f: (inout Source) -> Void) {
        guard let i = state.sources.firstIndex(where: { $0.id == id }) else { return }
        f(&state.sources[i]); save()
    }
    public func append(_ r: DownloadRecord) {
        state.history.insert(r, at: 0)
        if state.history.count > 500 { state.history.removeLast(state.history.count - 500) }
        save()
    }

    // MARK: Podcast episodes (everything a source downloaded, kept apart from the capped history)

    public nonisolated func episodesURL(for id: UUID) -> URL {
        AppPaths.catalogs.appendingPathComponent("\(id.uuidString).episodes.json")
    }

    private func readEpisodes(_ id: UUID) -> [DownloadRecord]? {
        guard let data = try? Data(contentsOf: episodesURL(for: id)) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode([DownloadRecord].self, from: data)
    }

    private func writeEpisodes(_ id: UUID, _ list: [DownloadRecord]) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(list) else { return }
        try? data.write(to: episodesURL(for: id), options: .atomic)
    }

    /// Newest first. The first time, it's seeded from the download history (what's still in the last 500).
    public func episodes(_ id: UUID, sourceName: String) -> [DownloadRecord] {
        if let l = readEpisodes(id) { return l }
        let seeded = state.history.filter { $0.sourceName == sourceName }
        writeEpisodes(id, seeded)
        return seeded
    }

    public func appendEpisode(_ id: UUID, _ r: DownloadRecord) {
        var list = readEpisodes(id) ?? state.history.filter { $0.videoID != r.videoID && $0.sourceName == (state.sources.first { $0.id == id }?.name ?? "") }
        list.removeAll { $0.videoID == r.videoID }
        list.insert(r, at: 0)
        writeEpisodes(id, list)
    }

    /// Follows files that were renamed (e.g. for Sonarr) so the feed, keep-last-N and history still find them.
    public func renamePaths(_ id: UUID, _ moves: [String: String]) {
        guard !moves.isEmpty else { return }
        if var list = readEpisodes(id) {
            for i in list.indices { if let n = moves[list[i].path] { list[i].path = n } }
            writeEpisodes(id, list)
        }
        for i in state.history.indices { if let n = moves[state.history[i].path] { state.history[i].path = n } }
        save()
    }

    public func removeEpisodes(_ id: UUID, videoIDs: Set<String>) {
        guard var list = readEpisodes(id) else { return }
        list.removeAll { videoIDs.contains($0.videoID) }
        writeEpisodes(id, list)
    }

    /// The secret in feed links; created on first use.
    public func feedToken() -> String {
        if let t = state.settings.feedToken, !t.isEmpty { return t }
        let chars = Array("abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        let t = String((0..<28).map { _ in chars.randomElement()! })
        state.settings.feedToken = t; save()
        return t
    }

    public nonisolated func archiveURL(for id: UUID) -> URL {
        AppPaths.archives.appendingPathComponent("\(id.uuidString).txt")
    }

    // MARK: Catalogs (per-source listings, kept out of state.json because channels can have thousands of videos)

    public nonisolated func catalogURL(for id: UUID, kind: CatalogKind) -> URL {
        AppPaths.catalogs.appendingPathComponent("\(id.uuidString).\(kind.rawValue).json")
    }

    public func catalog(_ id: UUID, _ kind: CatalogKind) -> [CatalogEntry] {
        guard let data = try? Data(contentsOf: catalogURL(for: id, kind: kind)) else { return [] }
        return (try? JSONDecoder().decode([CatalogEntry].self, from: data)) ?? []
    }

    /// Saves a fresh scan, keeping what we already knew about entries that are still listed
    /// (downloaded / ignored / new flags, and an exact date over a rough one).
    public func saveCatalog(_ id: UUID, _ kind: CatalogKind, _ entries: [CatalogEntry]) {
        var old: [String: CatalogEntry] = [:]
        for e in catalog(id, kind) where old[e.id] == nil { old[e.id] = e }
        let merged = entries.map { n -> CatalogEntry in
            var e = n
            guard let o = old[e.id] else { return e }
            if o.downloaded { e.downloaded = true }
            e.ignored = o.ignored; e.isNew = o.isNew
            if o.untitled, !e.untitled { return e }   // it was private or deleted and is back, so look it up afresh
            e.unavailable = o.unavailable
            if o.dateApprox != true, let d = o.date, e.dateApprox == true || e.date == nil { e.date = d; e.dateApprox = o.dateApprox }
            return e
        }
        writeCatalog(id, kind, merged)
    }

    public func markDownloaded(_ id: UUID, ids: [String]) {
        guard !ids.isEmpty else { return }
        var entries = catalog(id, .videos)
        guard !entries.isEmpty else { return }
        let set = Set(ids)
        for i in entries.indices where set.contains(entries[i].id) { entries[i].downloaded = true; entries[i].isNew = nil }
        writeCatalog(id, .videos, entries)
    }

    /// Marks entries as "already had" in the source's download archive, so yt-dlp never fetches them on its own.
    public func appendArchive(_ id: UUID, _ entries: [CatalogEntry]) {
        let url = archiveURL(for: id)
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let have = Set(existing.split(separator: "\n").map(String.init))
        let add = entries.map { $0.key.lowercased() + " " + $0.id }.filter { !have.contains($0) }
        guard !add.isEmpty else { return }
        let sep = existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n"
        try? (existing + sep + add.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// Adds entries we haven't listed before (not flagged new), e.g. the first listing of a Shorts tab.
    public func addEntries(_ id: UUID, _ entries: [CatalogEntry]) {
        var current = catalog(id, .videos)
        let known = Set(current.map(\.id))
        let add = entries.filter { !known.contains($0.id) }
        guard !add.isEmpty else { return }
        current += add
        writeCatalog(id, .videos, current)
    }

    /// Ignoring hides videos from Browse and, via the archive, keeps them from downloading automatically.
    /// Restoring only un-hides them: they stay marked as had, so download them from Browse.
    public func setIgnored(_ id: UUID, ids: [String], ignored: Bool) {
        let set = Set(ids)
        var entries = catalog(id, .videos)
        var touched: [CatalogEntry] = []
        for i in entries.indices where set.contains(entries[i].id) && !entries[i].downloaded {
            entries[i].ignored = ignored ? true : nil
            if ignored { entries[i].isNew = nil; touched.append(entries[i]) }
        }
        writeCatalog(id, .videos, entries)
        if ignored { appendArchive(id, touched) }
    }

    /// Fills in looked-up details: the exact date ("" = couldn't be found) and, for videos listed without them, the title and length.
    public func setMeta(_ id: UUID, _ kind: CatalogKind, _ meta: [String: (date: String, duration: String, title: String)]) {
        guard !meta.isEmpty else { return }
        var entries = catalog(id, kind)
        for i in entries.indices {
            guard let m = meta[entries[i].id] else { continue }
            entries[i].date = m.date; entries[i].dateApprox = nil
            if !m.date.isEmpty { entries[i].unavailable = nil }   // it answered, so it can be watched again
            if entries[i].duration.isEmpty, !m.duration.isEmpty { entries[i].duration = m.duration }
            if entries[i].untitled, !m.title.isEmpty { entries[i].title = m.title }
        }
        writeCatalog(id, kind, entries)
    }

    /// Remembers why YouTube won't play these videos ("age-restricted", "private", ...), by id.
    public func markUnavailable(_ id: UUID, _ why: [String: String]) {
        guard !why.isEmpty else { return }
        var entries = catalog(id, .videos)
        guard entries.contains(where: { why[$0.id] != nil && $0.unavailable != why[$0.id] }) else { return }
        for i in entries.indices { if let w = why[entries[i].id] { entries[i].unavailable = w } }
        writeCatalog(id, .videos, entries)
    }

    /// Adds videos we haven't listed before to the front of the catalog, flagged as new. Returns just those.
    /// Also upgrades rough dates of known videos to exact ones.
    public func mergeNew(_ id: UUID, _ listed: [CatalogEntry]) -> [CatalogEntry] {
        var current = catalog(id, .videos)
        var idx: [String: Int] = [:]
        for (i, e) in current.enumerated() where idx[e.id] == nil { idx[e.id] = i }
        var changed = false
        var fresh: [CatalogEntry] = []
        for var e in listed {
            if let i = idx[e.id] {
                if current[i].untitled, !e.untitled {   // it was private or deleted and is back
                    current[i].title = e.title; current[i].duration = e.duration; current[i].unavailable = nil
                    if (current[i].date ?? "").isEmpty { current[i].date = e.date; current[i].dateApprox = e.dateApprox }
                    changed = true
                }
                if e.dateApprox == nil, let d = e.date, current[i].dateApprox == true || current[i].date == nil {
                    current[i].date = d; current[i].dateApprox = nil; changed = true
                }
            } else { e.isNew = true; fresh.append(e) }
        }
        if !fresh.isEmpty { current = fresh + current; changed = true }
        if changed { writeCatalog(id, .videos, current) }
        return fresh
    }

    /// Clears the "new" flag on every video of a source.
    public func clearNew(_ id: UUID) {
        var entries = catalog(id, .videos)
        guard entries.contains(where: { $0.isNew == true }) else { return }
        for i in entries.indices { entries[i].isNew = nil }
        writeCatalog(id, .videos, entries)
    }

    private func writeCatalog(_ id: UUID, _ kind: CatalogKind, _ entries: [CatalogEntry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: catalogURL(for: id, kind: kind), options: .atomic)
    }
}
