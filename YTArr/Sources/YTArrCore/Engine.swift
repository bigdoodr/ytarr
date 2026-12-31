import Foundation

/// The "Sonarr" part: schedules checks, runs yt-dlp one source at a time, keeps yt-dlp fresh.
public actor Engine {
    public struct Status: Codable, Sendable {
        public var running: String?
        public var progress: String
        public var queued: [String]
        public var updating: Bool
        public var ytdlpVersion: String?
        public var ytdlpPath: String?
        public var ffmpegDir: String?
        public var pausedUntil: Date?      // set while waiting out a YouTube rate limit
        public var downloadsPaused = false // paused by the quick toggle or the schedule
        public var downloadsNote = ""      // e.g. "Downloads paused until Mon 8:00 AM", "Limited to 2 MB/s"
        public var tempLimited = false     // a temporary limit set from the Downloads menu is in force
        public var currentIsDownload = false
        public var waiting: [QueuedItem] = [] // everything waiting to run, in order: picked work first, then source checks
    }

    /// One entry in the queue, for the Activity page.
    public struct QueuedItem: Codable, Sendable {
        public var source: String
        public var what: String
        public var held = false            // a download waiting out a pause
    }

    /// Something worth telling the person about (new downloads, or a source that started failing).
    public struct Notice: Sendable {
        public enum Kind: Sendable { case downloaded, problem, newVideos }
        public var kind: Kind
        public var title: String
        public var body: String
    }

    public let store: Store
    public let ytdlp: YtDlpManager
    private var notifier: (@Sendable (Notice) -> Void)?

    /// One-off work requested from the Browse page; runs ahead of scheduled checks, one at a time.
    private enum Job: Equatable {
        case scanVideos(UUID)
        case scanPlaylists(UUID)
        case download(UUID, [String])
        case refreshCover(UUID)
        case scanOlder(UUID, Int)        // site recipes: walk older listing pages into the catalog
        case sendToTunarr(UUID, force: Bool)

        var isDownload: Bool { if case .download = self { return true }; return false }
        /// Sending to Tunarr only uses the saved lists, so it keeps going while YouTube work is paused.
        var usesYouTube: Bool { if case .sendToTunarr = self { return false }; return true }
        var sourceID: UUID {
            switch self {
            case .scanVideos(let i), .scanPlaylists(let i), .download(let i, _), .refreshCover(let i), .scanOlder(let i, _),
                 .sendToTunarr(let i, _): return i
            }
        }
    }

    private var queue: [UUID] = []
    private var jobs: [Job] = []
    private var currentID: UUID?
    private var currentName: String?
    private var progress = ""
    private var updating = false
    private var draining = false
    private var cancelled = false
    // YouTube throttling: when yt-dlp reports it we stop the run and wait, instead of failing through every video.
    private var throttled: (reason: String, minutes: Int)?
    private var pausedUntil: Date?
    private var stopsInARow = 0            // YouTube stops since a video last came through; each one waits longer
    private var lastStop: Date?
    private var dateLookupsFailed: Set<String> = []   // rough dates that couldn't be improved; not retried until a restart
    private var log: [String] = []
    private var loopTask: Task<Void, Never>?
    private let box = ProcessBox()
    private var cachedVersion: String?
    private var cachedPath: String?
    private var versionDirty = true
    private var fillTick = 0
    // Download controls (like SABnzbd): quick pause / temporary limit live in memory; the schedule is in Settings.
    private var manualPauseUntil: Date?
    private var tempLimit: (kbps: Int, until: Date)?
    private var scheduleIgnoredUntil: Date?
    private var currentIsDownload = false
    private var pauseStop = false

    public init(store: Store, ytdlp: YtDlpManager = YtDlpManager()) {
        self.store = store
        self.ytdlp = ytdlp
        self.log = Self.savedLogTail()
    }

    // MARK: Lifecycle

    public func start() {
        guard loopTask == nil else { return }
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }

    /// The host app sets this to show system notifications. Engine-only use (ytarrd) can leave it unset.
    public func setNotifier(_ f: (@Sendable (Notice) -> Void)?) { notifier = f }

    /// Tells the Mac (through the app's notifier) and, when set up, the phone (ntfy / Pushover).
    private func notify(_ n: Notice) {
        notifier?(n)
        Task { [store] in
            let s = await store.snapshot().settings
            guard Push.configured(s), Push.wants(n.kind, s) else { return }
            do { try await Push.send(n, settings: s) }
            catch { self.appendLog("Phone notification failed: \(error.localizedDescription)") }
        }
    }

    public func stop() { loopTask?.cancel(); loopTask = nil; box.terminate() }

    // MARK: Public commands

    public func checkNow(_ id: UUID) {
        if !queue.contains(id) && currentID != id { queue.append(id) }
        Task { await self.drain() }
    }

    public func checkAll() async {
        for s in await store.snapshot().sources where s.enabled { if !queue.contains(s.id) && currentID != s.id { queue.append(s.id) } }
        Task { await self.drain() }
    }

    /// Lists a source's videos into its catalog (no downloading).
    public func scanVideos(_ id: UUID) { enqueue(.scanVideos(id)) }
    /// Lists a channel's playlists (no downloading).
    public func scanPlaylists(_ id: UUID) { enqueue(.scanPlaylists(id)) }
    /// Re-fetches the channel picture as cover.jpg (replacing the current one) in the folders this source's videos are in.
    public func refreshCover(_ id: UUID) { enqueue(.refreshCover(id)) }
    /// Downloads the chosen catalog videos now, using the source's profile.
    public func download(_ id: UUID, videoIDs: [String]) { if !videoIDs.isEmpty { enqueue(.download(id, videoIDs)) } }
    /// Site recipe sources: lists older episodes (`steps` pages or months back) into the catalog, without downloading.
    public func findOlder(_ id: UUID, steps: Int) { enqueue(.scanOlder(id, max(1, min(steps, 240)))) }

    /// Updates the source's Tunarr playlist from the saved list. `force` also accepts a playlist that shrinks a lot.
    public func sendToTunarr(_ id: UUID, force: Bool) { enqueue(.sendToTunarr(id, force: force)) }

    private func enqueue(_ job: Job) {
        if !jobs.contains(job) { jobs.append(job) }
        Task { await self.drain() }
    }

    public func cancelCurrent() { cancelled = true; box.terminate() }

    public func updateYtDlpNow() { Task { await self.maybeUpdate(force: true) } }

    public func status() async -> Status {
        let st = await store.snapshot()
        let exe = await ytdlp.executable(st.settings)
        if versionDirty || cachedPath != exe?.path {
            cachedPath = exe?.path
            if let exe { cachedVersion = await ytdlp.version(exe) } else { cachedVersion = nil }
            versionDirty = false
        }
        let names = queue.compactMap { id in st.sources.first { $0.id == id }?.name }
        let pol = policy(st.settings)
        func name(_ id: UUID) -> String { st.sources.first { $0.id == id }?.name ?? "(removed source)" }
        var waiting: [QueuedItem] = jobs.map { j in
            switch j {
            case .download(let id, let v): return QueuedItem(source: name(id), what: v.count == 1 ? "Download 1 picked video" : "Download \(v.count) picked videos", held: pol.paused)
            case .scanVideos(let id): return QueuedItem(source: name(id), what: "List videos")
            case .scanPlaylists(let id): return QueuedItem(source: name(id), what: "List playlists")
            case .refreshCover(let id): return QueuedItem(source: name(id), what: "Refresh cover")
            case .scanOlder(let id, _): return QueuedItem(source: name(id), what: "Find older episodes")
            case .sendToTunarr(let id, _): return QueuedItem(source: name(id), what: "Send to Tunarr")
            }
        }
        waiting += queue.map { QueuedItem(source: name($0), what: "Check for new videos") }
        var s = Status(running: currentName, progress: progress, queued: names, updating: updating,
                      ytdlpVersion: cachedVersion, ytdlpPath: cachedPath, ffmpegDir: ytdlp.ffmpegDirectory(),
                      pausedUntil: pausedUntil.flatMap { $0 > Date() ? $0 : nil },
                      downloadsPaused: pol.paused, downloadsNote: pol.note)
        s.tempLimited = tempLimit.map { $0.until > Date() } ?? false
        s.currentIsDownload = currentIsDownload
        s.waiting = waiting
        return s
    }

    // MARK: Download controls

    private func policy(_ settings: Settings) -> DownloadPolicy {
        DownloadSchedule.evaluate(settings: settings, manualPauseUntil: manualPauseUntil, tempLimit: tempLimit,
                                  scheduleIgnoredUntil: scheduleIgnoredUntil, now: Date())
    }

    /// Pause downloads for `minutes` (nil = until resumed). Listing and Monitor-only checks keep running.
    public func pauseDownloads(minutes: Int?) async {
        manualPauseUntil = minutes.map { Date().addingTimeInterval(Double(max($0, 1)) * 60) } ?? .distantFuture
        appendLog("Downloads paused" + (minutes.map { " for \($0) min" } ?? " until resumed"))
        await enforcePause()
    }

    /// Resume now, also overriding a scheduled pause until the schedule next changes.
    public func resumeDownloads() async {
        manualPauseUntil = nil
        let rules = await store.snapshot().settings.schedule ?? []
        scheduleIgnoredUntil = DownloadSchedule.nextChange(rules, after: Date())
        appendLog("Downloads resumed")
        Task { await self.drain() }
    }

    /// A temporary speed limit for `minutes` (nil = until cleared); a nil `kbps` clears it. Applies from the next download run.
    public func setTempLimit(kbps: Int?, minutes: Int?) {
        if let k = kbps, k > 0 {
            tempLimit = (k, minutes.map { Date().addingTimeInterval(Double(max($0, 1)) * 60) } ?? .distantFuture)
            appendLog("Temporary speed limit: \(DownloadSchedule.rateText(k))" + (minutes.map { " for \($0) min" } ?? " until cleared"))
        } else {
            tempLimit = nil
            appendLog("Temporary speed limit cleared")
        }
    }

    /// If downloads just became paused while one is running, stop it (partial files resume later).
    private func enforcePause() async {
        let st = await store.snapshot()
        guard policy(st.settings).paused, currentID != nil, currentIsDownload, !pauseStop else { return }
        pauseStop = true; cancelled = true; box.terminate()
        appendLog("Downloads are paused: stopped the current download; it resumes when downloads are allowed")
    }

    public func recentLog() -> [String] { Array(log.suffix(200).reversed()) }

    // MARK: Scheduling

    private func tick() async {
        await enforcePause()
        await maybeUpdate(force: false)
        let st = await store.snapshot()
        let now = Date()
        // While waiting out a YouTube limit only sources that don't talk to YouTube run (site recipes, archive.org, other sites).
        let ytPaused = pausedUntil.map { $0 > now } ?? false
        for s in st.sources where s.enabled && s.nextCheck <= now && !queue.contains(s.id) && currentID != s.id && (!ytPaused || !s.isYouTube) {
            queue.append(s.id)
        }
        if !ytPaused {
            // Picked downloads that were held through a pause (or a restart) go back in the queue.
            for (sid, ids) in await store.takePendingDownloads() {
                if !jobs.contains(.download(sid, ids)) { jobs.append(.download(sid, ids)) }
                appendLog("Resuming \(ids.count) picked download(s) that were held through a pause")
            }
        }
        Task { await self.drain() }
        if ytPaused { return }
        fillTick += 1
        if fillTick % Self.fillEveryTicks == 0 { Task { await self.fillSomeDates() } }
    }

    private func drain() async {
        if draining { return }
        draining = true
        defer { draining = false }
        while !jobs.isEmpty || !queue.isEmpty {
            if let until = pausedUntil, until > Date() {
                // Work that doesn't touch YouTube keeps going. Picked YouTube downloads are held and resume after
                // the pause; YouTube checks and scans are dropped (scheduled checks stay due and run again on their own).
                var keepQ: [UUID] = [], keepJ: [Job] = [], held = 0, dropped = 0
                for id in queue {
                    if await store.source(id)?.isYouTube == false { keepQ.append(id) } else { dropped += 1 }
                }
                for j in jobs {
                    if !j.usesYouTube { keepJ.append(j); continue }
                    if await store.source(j.sourceID)?.isYouTube == false { keepJ.append(j); continue }
                    if case .download(let sid, let ids) = j { await store.holdDownloads(sid, ids); held += ids.count }
                    else { dropped += 1 }
                }
                if held > 0 || dropped > 0 {
                    var parts: [String] = []
                    if held > 0 { parts.append("\(held) picked video(s) will download after the pause") }
                    if dropped > 0 { parts.append("\(dropped) queued check(s) skipped; scheduled checks run again on their own") }
                    appendLog("Paused until \(Self.clock(until)) because YouTube is limiting requests: " + parts.joined(separator: "; "))
                }
                queue = keepQ; jobs = keepJ
                if queue.isEmpty && jobs.isEmpty { break }
            }
            // While downloads are paused, only listing work runs; downloads wait in the queue.
            let paused = policy(await store.snapshot().settings).paused
            if let i = jobs.firstIndex(where: { !(paused && $0.isDownload) }) { await runJob(jobs.remove(at: i)); continue }
            if !jobs.isEmpty { break }
            if paused {
                var pick: Int?
                for (i, id) in queue.enumerated() {
                    if await store.source(id)?.monitorOnly == true { pick = i; break }
                }
                guard let i = pick else { break }
                await checkAndSend(queue.remove(at: i))
            } else { await checkAndSend(queue.removeFirst()) }
        }
    }

    private func maybeUpdate(force: Bool) async {
        let s = await store.snapshot().settings
        let hasExe = await ytdlp.executable(s) != nil
        if !force {
            if currentID != nil || updating { return }
            if hasExe && !s.autoUpdate { return }
            let interval: TimeInterval = hasExe ? Double(max(s.updateIntervalHours, 1)) * 3600 : 600
            if let last = s.lastUpdateCheck, Date().timeIntervalSince(last) < interval { return }
        } else if updating { return }
        updating = true
        defer { updating = false; versionDirty = true }
        let result: String
        do { result = try await ytdlp.update(settings: s) } catch { result = "Update failed: \(error.localizedDescription)" }
        await store.mutateSettings { $0.lastUpdateCheck = Date(); $0.lastUpdateResult = result }
        appendLog("yt-dlp: \(result)")
    }

    /// For paths under /Volumes, returns the volume root if it isn't mounted (so we never write to the boot disk by accident).
    static func missingVolume(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Volumes" else { return nil }
        let root = "/Volumes/" + parts[1]
        return FileManager.default.fileExists(atPath: root) ? nil : root
    }

    // MARK: Running a check

    private func appendLog(_ s: String) {
        let line = "\(Self.stamp.string(from: Date()))  \(s)"
        log.append(line)
        if log.count > 600 { log.removeFirst(log.count - 600) }
        Self.writeLogLine(line)
    }

    /// The activity log is also kept in ~/Library/Logs/YTArr/ytarr.log (rotated at 2 MB, one older copy kept).
    private static func writeLogLine(_ line: String) {
        let url = AppPaths.logFile
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 2_000_000 {
            let old = url.deletingLastPathComponent().appendingPathComponent("ytarr.1.log")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: url, to: old)
        }
        guard let data = (line + "\n").data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }

    /// The last lines of the saved log, so the Activity page isn't empty after a restart.
    static func savedLogTail(_ n: Int = 200) -> [String] {
        guard let h = try? FileHandle(forReadingFrom: AppPaths.logFile) else { return [] }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 65_536 ? size - 65_536 : 0)
        guard let data = try? h.readToEnd(), let text = String(data: data, encoding: .utf8) else { return [] }
        var lines = text.components(separatedBy: "\n").filter { !$0.isEmpty }
        if size > 65_536, !lines.isEmpty { lines.removeFirst() }   // the first line may be cut off
        return Array(lines.suffix(n))
    }

    /// Free space on the volume holding `path` (the nearest folder that exists), in GB.
    static func freeSpaceGB(at path: String) -> Double? {
        var p = path
        while !FileManager.default.fileExists(atPath: p), p.count > 1 { p = (p as NSString).deletingLastPathComponent }
        guard let attrs = try? FileManager.default.attributesOfFileSystem(forPath: p),
              let free = attrs[.systemFreeSize] as? NSNumber else { return nil }
        return free.doubleValue / 1_000_000_000
    }

    /// A message when the download folder is short on space (so nothing half-downloads and fills the disk), else nil.
    static func lowDisk(_ path: String, minGB: Int?) -> String? {
        let need = minGB ?? 5
        guard need > 0, let free = freeSpaceGB(at: path), free < Double(need) else { return nil }
        return String(format: "low disk space: %.1f GB free where downloads go (minimum %d GB, see Settings)", free, need)
    }
    private static let stamp: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm:ss"; return f
    }()

    private func setProgress(_ s: String) { progress = s }

    // MARK: YouTube throttling

    /// yt-dlp output meaning YouTube is limiting us, with how long to back off the first time.
    static func throttleReason(_ line: String) -> (reason: String, minutes: Int)? { Throttle.reason(line) }

    private static let clockFormat: DateFormatter = { let f = DateFormatter(); f.dateFormat = "h:mm a"; return f }()
    static func clock(_ d: Date) -> String { clockFormat.string(from: d) }

    /// Stops YouTube work until the back-off ends, for longer each time it happens in a row. Anything that didn't
    /// finish is not marked as downloaded. `during` names work that isn't in the log otherwise, with yt-dlp's message.
    private func startPause(_ t: (reason: String, minutes: Int), during: String? = nil) {
        let now = Date()
        if let p = pausedUntil, p > now { return }
        if let l = lastStop, now.timeIntervalSince(l) > 86_400 { stopsInARow = 0 }   // an old block is no guide to today's
        stopsInARow += 1; lastStop = now
        let minutes = Throttle.pauseMinutes(first: t.minutes, stopsInARow: stopsInARow)
        let until = now.addingTimeInterval(Double(minutes) * 60)
        pausedUntil = until
        if let during { appendLog("  \(during)") }
        let nth = stopsInARow > 1 ? ", stop \(stopsInARow) in a row" : ""
        appendLog("Stopped: \(t.reason). Pausing YouTube work until \(Self.clock(until)) (\(minutes) min\(nth)); videos that hadn't finished are not marked as downloaded.")
        notify(Notice(kind: .problem, title: "YTArr paused", body: "\(t.reason). Resuming around \(Self.clock(until))."))
    }

    /// A video came through, so the next stop starts from the short wait again. Listings don't count: YouTube often
    /// keeps answering those while it refuses the videos themselves.
    private func youTubeWorked() { stopsInARow = 0 }

    private func finish(_ id: UUID, _ statusIn: String, markInitial: Bool = false, keepSchedule keepIn: Bool = false) async {
        var status = statusIn, keepSchedule = keepIn
        if pauseStop && status == "Cancelled" { status = "Paused - resumes when downloads are allowed"; keepSchedule = true }
        appendLog("[\(currentName ?? "?")] \(status)")
        let previous = await store.source(id)?.lastStatus
        let name = currentName ?? "YTArr"
        if status.hasPrefix("Error") || status.hasPrefix("Blocked") {
            // Only on a change, so a source that keeps failing doesn't notify on every check.
            if previous != status { notify(Notice(kind: .problem, title: "YTArr: \(name)", body: String(status.prefix(160)))) }
        } else if status.hasPrefix("OK - "), !status.hasPrefix("OK - nothing new") {
            let n = status.dropFirst(5).split(separator: " ").first.flatMap { Int($0) } ?? 0
            notify(Notice(kind: .downloaded, title: "YTArr: \(name)", body: n == 1 ? "1 new video downloaded" : "\(max(n, 1)) new videos downloaded"))
        }
        await store.mutateSource(id) { if !keepSchedule { $0.lastChecked = Date() }; $0.lastStatus = status; if markInitial { $0.initialSyncDone = true } }
    }

    private func runCheck(_ id: UUID) async {
        guard let src = await store.source(id) else { return }
        let st = await store.snapshot()
        currentID = id; currentName = src.name; progress = "Starting..."; cancelled = false; throttled = nil
        currentIsDownload = src.monitorOnly != true; pauseStop = false
        defer { currentID = nil; currentName = nil; progress = ""; currentIsDownload = false; pauseStop = false }

        if src.usesRecipe { await runRecipeCheck(src, st); return }

        guard let profile = st.profiles.first(where: { $0.id == src.profileID }) else {
            await finish(id, "Error: profile no longer exists"); return
        }
        var exeOpt = await ytdlp.executable(st.settings)
        if exeOpt == nil {
            progress = "Installing yt-dlp..."
            if let v = try? await ytdlp.install() { appendLog("Installed yt-dlp \(v)"); versionDirty = true }
            exeOpt = await ytdlp.executable(st.settings)
        }
        guard let exe = exeOpt else { await finish(id, "Error: yt-dlp is not installed (see Settings)"); return }
        let ffmpegDir = ytdlp.ffmpegDirectory()

        // archive.org searches are listed through archive.org's search API, then downloaded with yt-dlp.
        if let q = ArchiveSearch.query(from: src.url) {
            await runArchiveSearchCheck(src, query: q, profile: profile, exe: exe, st: st, ffmpegDir: ffmpegDir)
            return
        }

        // Monitor only: list new uploads into the catalog and notify; never download.
        if src.monitorOnly == true {
            await runMonitor(src, exe: exe, settings: st.settings, ffmpegDir: ffmpegDir)
            return
        }

        let root = AppPaths.expand(st.settings.libraryRoot)
        let dest = URL(fileURLWithPath: src.destination.isEmpty
                       ? root + "/" + AppPaths.sanitize(profile.name) : AppPaths.expand(src.destination))
        if let vol = Self.missingVolume(dest.path) {
            await finish(id, "Error: \(vol) is not mounted - skipped (nothing was written)"); return
        }
        if let low = Self.lowDisk(dest.path, minGB: st.settings.minFreeGB) {
            await finish(id, "Error: \(low) - skipped (nothing was downloaded)"); return
        }
        try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let archive = store.archiveURL(for: id)

        // "Index only": list everything into the catalog and mark it all as had, so nothing downloads
        // until videos are picked on the Browse page (new uploads still come in on later checks).
        if !src.initialSyncDone && src.backfillMode == .nothing {
            progress = "Indexing videos (nothing will be downloaded)..."
            appendLog("[\(src.name)] Indexing videos (nothing will be downloaded)...")
            let r = await listAllTabs(exe, src, st.settings, ffmpegDir)
            if cancelled { await finish(id, "Cancelled"); return }
            if let e = r.error { await finish(id, "Error: could not index source: \(e)"); return }
            await store.saveCatalog(id, .videos, r.entries)
            await store.appendArchive(id, r.entries)
            await store.mutateSource(id) { $0.baselinedTabs = Array(r.listed) }
            await finish(id, "Indexed \(r.entries.count) videos - nothing downloaded", markInitial: true)
            return
        }

        // First check: pre-fill the archive so we only download what the backfill choice asks for.
        if !src.initialSyncDone && src.backfillMode != .all {
            progress = "Indexing existing videos..."
            let startAt: Int? = src.backfillMode == .latest ? max(src.backfillCount, 0) + 1 : nil
            let sink = LineSink()
            let status = (try? await ProcessRunner.run(exe, ArgBuilder.seedArgs(source: src, settings: st.settings, ffmpegDir: ffmpegDir, startAt: startAt), box: box) { sink.add($0) }) ?? -1
            if cancelled { await finish(id, "Cancelled"); return }
            guard status == 0 else {
                await finish(id, "Error: could not index source (exit \(status)): \(sink.lines.last(where: { $0.hasPrefix("ERROR") }) ?? "see log")")
                return
            }
            var entries = ""
            for line in sink.lines {
                let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
                guard parts.count == 2, !parts[0].contains(":"), !parts[1].contains(" ") else { continue }
                entries += parts[0].lowercased() + " " + parts[1] + "\n"
            }
            if !entries.isEmpty {
                let existing = (try? String(contentsOf: archive, encoding: .utf8)) ?? ""
                try? (existing + entries).write(to: archive, atomically: true, encoding: .utf8)
            }
            await store.mutateSource(id) { $0.initialSyncDone = true }
        }

        // Which tabs may download. The first sync covers every enabled tab (the backfill choice decided what
        // counts as "had"). On an existing source, a tab that wasn't tracked before (Shorts after unticking
        // "Skip Shorts") is first marked as had, so its backlog never downloads.
        var included: Set<String> = Set(src.baselinedTabs ?? []); included.insert("video")
        let enabledTabs = ArgBuilder.tabs(src).map { $0.section ?? "video" }
        if !src.initialSyncDone {
            included = Set(enabledTabs)
            await store.mutateSource(id) { $0.baselinedTabs = enabledTabs }
        } else {
            let missing = enabledTabs.filter { !included.contains($0) }
            if !missing.isEmpty {
                progress = "Indexing \(missing.joined(separator: ", ")) (nothing will be downloaded)..."
                appendLog("[\(src.name)] Indexing new tabs (\(missing.joined(separator: ", "))): nothing will be downloaded")
                let got = await baselineTabs(exe, src, st.settings, ffmpegDir, sections: Set(missing))
                if cancelled { await finish(id, "Cancelled"); return }
                included.formUnion(got)
                await store.mutateSource(id) { $0.baselinedTabs = Array(included) }
            }
        }

        progress = "Checking for new videos..."
        appendLog("[\(src.name)] Checking for new videos...")
        let args = ArgBuilder.downloadArgs(source: src, profile: profile, settings: st.settings,
                                           archive: archive, destination: dest, ffmpegDir: ffmpegDir,
                                           includeSections: included, rateLimitKBps: policy(st.settings).limitKBps)
        let sink = LineSink()
        let status: Int32
        do {
            status = try await ProcessRunner.run(exe, args, box: box) { [weak self] line in
                sink.add(line)
                Task { await self?.ingestLive(line) }
            }
        } catch {
            await finish(id, "Error: could not run yt-dlp: \(error.localizedDescription)"); return
        }

        var done = 0, errors: [String] = [], doneIDs: [String] = [], donePaths: [String] = []
        for line in sink.lines {
            if line.hasPrefix("YTARR_DONE\t") {
                let f = line.components(separatedBy: "\t")
                if f.count >= 4 {
                    let rec = DownloadRecord(date: Date(), sourceName: src.name, videoID: f[1], title: f[2], path: f[3])
                    await store.append(rec); await store.appendEpisode(id, rec)
                    done += 1
                    doneIDs.append(f[1]); donePaths.append(f[3])
                    appendLog("  Downloaded: \(f[2])")
                }
            } else if line.hasPrefix("ERROR:") {
                errors.append(line)
            }
        }

        await store.markDownloaded(id, ids: doneIDs)
        writeSidecars(paths: donePaths, profile: profile)
        if !doneIDs.isEmpty, src.isYouTube { youTubeWorked() }
        await store.markUnavailable(id, Throttle.unavailable(in: errors))
        if !doneIDs.isEmpty { await applyKeepLast(src) }
        if !doneIDs.isEmpty { await autoSonarr(src, paths: donePaths, settings: st.settings) }
        if !doneIDs.isEmpty { await notifyServers(src, st.settings) }
        if src.saveChannelCover == true, throttled == nil, !donePaths.isEmpty {
            await saveCovers(src, dirs: Self.parentFolders(of: donePaths), exe: exe, ffmpegDir: ffmpegDir, settings: st.settings, force: false)
        }
        let skipped = Throttle.unavailable(in: errors)
        let result: String
        if let t = throttled { startPause(t); result = "Paused - \(t.reason); retrying after \(Self.clock(pausedUntil ?? Date()))" }
        else if cancelled { result = "Cancelled" }
        else if done > 0 { result = "OK - \(done) new" + (status == 101 ? " - limit reached, more on the next check" : "") + (errors.isEmpty ? "" : " (\(errors.count) errors)") }
        else if status == 0 || errors.isEmpty { result = "OK - nothing new" }
        else if errors.allSatisfy({ Throttle.unavailable($0) != nil }) { result = "OK - nothing new (skipped \(Throttle.summary(skipped)))" }
        else if errors.contains(where: { Throttle.reason($0) != nil }) { result = "Blocked by YouTube - try again later" }
        else { result = "Error: " + String(errors.last!.prefix(200)) }
        await finish(id, result, keepSchedule: throttled != nil)
    }

    // MARK: Monitor only

    /// Looks for uploads we haven't seen and lists them on the Browse page flagged "new". Downloads nothing.
    private func runMonitor(_ src: Source, exe: URL, settings: Settings, ffmpegDir: String?) async {
        let id = src.id
        let baseline = await store.catalog(id, .videos).isEmpty
        progress = baseline ? "Indexing videos (nothing will be downloaded)..." : "Looking for new videos..."
        appendLog("[\(src.name)] \(progress)")

        if baseline {
            let r = await listAllTabs(exe, src, settings, ffmpegDir)
            if cancelled { await finish(id, "Cancelled"); return }
            if let e = r.error { await finish(id, "Error: could not list videos: \(e)"); return }
            await store.saveCatalog(id, .videos, r.entries)
            // Mark everything as had, so switching Monitor only off later doesn't download the whole backlog.
            if !src.initialSyncDone { await store.appendArchive(id, r.entries) }
            await store.mutateSource(id) { $0.baselinedTabs = Array(r.listed) }
            await finish(id, "Monitoring - indexed \(r.entries.count) videos", markInitial: true)
            return
        }

        var known = Set(src.baselinedTabs ?? []); known.insert("video")
        let missing = ArgBuilder.tabs(src).map { $0.section ?? "video" }.filter { !known.contains($0) }
        if !missing.isEmpty {
            let got = await baselineTabs(exe, src, settings, ffmpegDir, sections: Set(missing))
            if cancelled { await finish(id, "Cancelled"); return }
            known.formUnion(got)
            await store.mutateSource(id) { $0.baselinedTabs = Array(known) }
        }
        // A channel lists newest first, so the newest uploads are enough after the first listing.
        let newest: Int? = src.kind == .channel && !Self.wantsFullList(src) ? 100 : nil
        let r = await listAllTabs(exe, src, settings, ffmpegDir, sections: known, newest: newest)
        if cancelled { await finish(id, "Cancelled"); return }
        if let e = r.error { await finish(id, "Error: could not list videos: \(e)"); return }

        let fresh = await store.mergeNew(id, r.entries).filter { $0.ignored != true }
        await keepFullList(src, r, sections: known, newest: newest)
        guard !fresh.isEmpty else { await finish(id, "Monitor - nothing new"); return }
        let n = fresh.count
        let titles = fresh.prefix(3).map(\.title).joined(separator: "; ")
        notify(Notice(kind: .newVideos, title: "YTArr: \(src.name)",
                         body: (n == 1 ? "1 new video: " : "\(n) new videos: ") + String(titles.prefix(140))))
        await finish(id, "Monitor - \(n) new video\(n == 1 ? "" : "s") (not downloaded)")
    }

    // MARK: Tunarr

    /// Tunarr plays whatever is in the playlist, so a channel is listed in full once a week to drop videos that are gone
    /// from YouTube. Playlists are always listed in full.
    static func wantsFullList(_ src: Source, now: Date = Date()) -> Bool {
        src.sendsToTunarr && now.timeIntervalSince(src.fullListAt ?? .distantPast) > 7 * 86_400
    }

    /// After a complete listing of a source that goes to Tunarr, the saved list takes YouTube's order and loses videos that
    /// are gone. A tab that couldn't be listed leaves the saved list alone, or its videos would look removed.
    private func keepFullList(_ src: Source, _ r: (entries: [CatalogEntry], error: String?, listed: Set<String>),
                              sections: Set<String>, newest: Int?) async {
        let wanted = Set(ArgBuilder.tabs(src).map { $0.section ?? "video" }).intersection(sections)
        guard src.sendsToTunarr, newest == nil, r.error == nil, wanted.isSubset(of: r.listed) else { return }
        await store.saveCatalog(src.id, .videos, r.entries)
        await store.mutateSource(src.id) { $0.fullListAt = Date() }
    }

    /// Runs a check, then brings the source's Tunarr playlist up to date.
    private func checkAndSend(_ id: UUID) async {
        await runCheck(id)
        guard let src = await store.source(id), src.sendsToTunarr, src.lastStatus != "Cancelled" else { return }
        // A Monitor-only check has just listed the videos. Others only look for downloads, so list them here.
        if src.monitorOnly != true { await listForTunarr(src) }
        await updateTunarr(id, force: false)
    }

    private func listForTunarr(_ src: Source) async {
        if let p = pausedUntil, p > Date() { return }
        let settings = await store.snapshot().settings
        guard let exe = await ytdlp.executable(settings) else { return }
        currentID = src.id; currentName = src.name; cancelled = false; throttled = nil
        defer { currentID = nil; currentName = nil; progress = "" }
        let first = await store.catalog(src.id, .videos).isEmpty
        let newest: Int? = src.kind == .channel && !first && !Self.wantsFullList(src) ? 100 : nil
        let tabs = Set(ArgBuilder.tabs(src).map { $0.section ?? "video" })
        let r = await listAllTabs(exe, src, settings, ytdlp.ffmpegDirectory(), sections: tabs, newest: newest)
        if cancelled { return }
        if let e = r.error { appendLog("[\(src.name)] Couldn't list videos for Tunarr: \(e)"); return }
        _ = await store.mergeNew(src.id, r.entries)
        await keepFullList(src, r, sections: tabs, newest: newest)
    }

    /// Sends the source's saved list to its Tunarr playlist. Never contacts YouTube.
    private func updateTunarr(_ id: UUID, force: Bool) async {
        guard let src = await store.source(id), src.sendsToTunarr, let name = src.tunarrPlaylist else { return }
        let settings = await store.snapshot().settings
        let catalog = await store.catalog(id, .videos)
        guard !catalog.isEmpty else { return }   // not listed yet: the first check gets here again
        currentID = id; currentName = src.name; progress = "Sending to Tunarr..."; cancelled = false
        defer { currentID = nil; currentName = nil; progress = "" }
        var status: String
        do {
            guard Tunarr.configured(settings) else { throw MediaServers.Failure.notConfigured }
            let plan = try Tunarr.plan(src, catalog)
            let r = try await Tunarr.sync(plan.items, name: name, showID: src.tunarrShowID, fingerprint: src.tunarrSent, force: force,
                                          send: try Tunarr.transport(settings.tunarrURL),
                                          progress: { n, of in self.setProgress("Sending to Tunarr: \(n) of \(of)") },
                                          cancelled: { self.cancelled })
            var left: [String] = []
            if plan.unavailable > 0 { left.append("\(plan.unavailable) unavailable") }
            if plan.noLength > 0 { left.append("\(plan.noLength) without a known length") }
            status = "\(r.count) videos in \"\(name)\"" + (r.added > 0 ? ", \(r.added) new to Tunarr" : "")
                + (left.isEmpty ? "" : "; left out " + left.joined(separator: " and "))
            if r.changed { appendLog("[\(src.name)] Tunarr: \(status)") }
            await store.mutateSource(id) { $0.tunarrShowID = r.showID; $0.tunarrSent = r.fingerprint }
        } catch {
            let why = (error as? MediaServers.Failure).map { _ in "add Tunarr's address under Settings > Media servers" } ?? error.localizedDescription
            status = "Error: \(why)"
            appendLog("[\(src.name)] Tunarr: \(status)")
            // Only on a change, so a playlist that keeps failing doesn't notify on every check.
            if src.tunarrStatus != status, (error as? Tunarr.Failure) != .cancelled {
                notify(Notice(kind: .problem, title: "YTArr: \(src.name)", body: String("Tunarr: \(why)".prefix(160))))
            }
        }
        await store.mutateSource(id) { $0.tunarrStatus = status }
    }

    // MARK: After downloads

    /// Writes the profile's .nfo sidecar for each finished download.
    private func writeSidecars(paths: [String], profile: Profile) {
        guard let style = profile.nfoStyle, style != .off else { return }
        for p in paths { NFO.writeSidecar(forVideoAt: p, style: style, keepInfoJSON: profile.writeInfoJSON) }
    }

    /// Keep-last-N: removes the oldest downloaded videos (and their sidecar files) beyond N. They stay in the
    /// download archive, so they are never downloaded again.
    private func applyKeepLast(_ src: Source) async {
        guard let n = src.keepLast, n > 0 else { return }
        let eps = await store.episodes(src.id, sourceName: src.name)
        let plan = Cleanup.plan(eps, keep: n) { FileManager.default.fileExists(atPath: $0) }
        guard !plan.remove.isEmpty || !plan.gone.isEmpty else { return }
        for r in plan.remove {
            for f in Cleanup.files(forVideoAt: r.path) { Cleanup.remove(f) }
            appendLog("[\(src.name)] Removed old video (keeping the newest \(n)): \(r.title)")
        }
        await store.removeEpisodes(src.id, videoIDs: Set((plan.remove + plan.gone).map(\.videoID)))
    }

    /// Asks the media servers to rescan the libraries chosen for this source.
    private func notifyServers(_ src: Source, _ settings: Settings) async {
        let tag = "[\(src.name)]"
        if let lib = src.jellyfinLibraryID, !lib.isEmpty {
            if MediaServers.jellyfinConfigured(settings) {
                do { try await MediaServers.refreshJellyfin(settings, libraryID: lib); appendLog("\(tag) Asked Jellyfin to rescan its library") }
                catch { appendLog("\(tag) Jellyfin rescan failed: \(error.localizedDescription)") }
            } else { appendLog("\(tag) A Jellyfin library is set, but Jellyfin isn't configured in Settings") }
        }
        if let lib = src.absLibraryID, !lib.isEmpty {
            if MediaServers.absConfigured(settings) {
                do { try await MediaServers.scanAudiobookshelf(settings, libraryID: lib); appendLog("\(tag) Asked Audiobookshelf to scan its library") }
                catch { appendLog("\(tag) Audiobookshelf scan failed: \(error.localizedDescription)") }
            } else { appendLog("\(tag) An Audiobookshelf library is set, but Audiobookshelf isn't configured in Settings") }
        }
    }

    // MARK: Channel cover

    static func parentFolders(of paths: [String]) -> [URL] {
        var out: [URL] = []
        for p in paths { let d = URL(fileURLWithPath: p).deletingLastPathComponent(); if !out.contains(d) { out.append(d) } }
        return out
    }

    /// Saves the channel picture as cover.jpg in each folder. Without `force`, folders that already have one are left alone.
    private func saveCovers(_ src: Source, dirs: [URL], exe: URL, ffmpegDir: String?, settings: Settings, force: Bool) async {
        let tag = "[\(src.name)]"
        let todo = dirs.filter { force || !FileManager.default.fileExists(atPath: $0.appendingPathComponent("cover.jpg").path) }
        guard !todo.isEmpty else { return }
        guard src.kind == .channel else { appendLog("\(tag) The channel cover needs a channel source (a youtube.com/@name URL)"); return }
        progress = "Fetching channel cover..."
        guard let url = await ChannelCover.avatarURL(exe: exe, channelURL: ArgBuilder.channelBase(src), settings: settings, ffmpegDir: ffmpegDir) else {
            appendLog("\(tag) Couldn't find the channel's picture"); return
        }
        for d in todo {
            if await ChannelCover.save(avatarURL: url, to: d, ffmpegDir: ffmpegDir) { appendLog("\(tag) Saved channel cover: \(d.lastPathComponent)/cover.jpg") }
            else { appendLog("\(tag) Couldn't save the channel cover in \(d.path)") }
        }
    }

    // MARK: Browse-page jobs

    private final class Tally: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func bump() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
    }

    /// Runs a `catalogArgs` listing and parses the `YTARR_ENT` lines. `error` is set when nothing usable came back.
    private func listEntries(_ exe: URL, _ args: [String], noun: String, section: String? = nil)
        async -> (entries: [CatalogEntry], error: String?, channelID: String?) {
        let sink = LineSink(), tally = Tally()
        let status: Int32
        do {
            status = try await ProcessRunner.run(exe, args, box: box) { [weak self] line in
                sink.add(line)
                if line.hasPrefix("YTARR_ENT\t") {
                    let n = tally.bump()
                    if n % 25 == 0 { Task { await self?.setProgress("Scanning: \(n) \(noun) found...") } }
                }
            }
        } catch { return ([], "could not run yt-dlp: \(error.localizedDescription)", nil) }
        if cancelled { return ([], "cancelled", nil) }

        var entries: [CatalogEntry] = [], seen = Set<String>(), channel: String?
        for line in sink.lines {
            guard line.hasPrefix("YTARR_ENT\t") else {
                if !line.isEmpty { appendLog("  \(line)") }
                continue
            }
            let f = line.components(separatedBy: "\t")
            guard f.count >= 6, seen.insert(f[2]).inserted else { continue }
            var url = f[5]
            if (url == "NA" || url.isEmpty) && f[1].hasPrefix("Youtube") { url = "https://www.youtube.com/watch?v=\(f[2])" }
            var e = CatalogEntry(id: f[2], key: f[1], title: f[3] == "NA" ? f[2] : f[3],
                                 duration: f[4] == "NA" ? "" : f[4], url: url)
            e.section = section
            if f.count >= 7, let d = NFO.isoDate(f[6]) { e.date = d; e.dateApprox = true }
            if channel == nil, f.count >= 8, f[7].hasPrefix("UC") { channel = f[7] }
            entries.append(e)
        }
        if entries.isEmpty {
            return ([], sink.lines.last(where: { $0.hasPrefix("ERROR") }) ?? "nothing found (exit \(status))", nil)
        }
        return (entries, nil, channel)
    }

    /// Lists every tab of a source (or just `sections`). A failure on the Videos tab is fatal; the Shorts and Live tabs
    /// may legitimately not exist, so they only count as "not listed". `listed` is the set of tabs that were covered.
    private func listAllTabs(_ exe: URL, _ src: Source, _ settings: Settings, _ ffmpegDir: String?,
                             sections: Set<String>? = nil, newest: Int? = nil)
        async -> (entries: [CatalogEntry], error: String?, listed: Set<String>) {
        var all: [CatalogEntry] = [], seen = Set<String>(), listed = Set<String>(), channel: String?
        for tab in ArgBuilder.tabs(src) {
            let sec = tab.section ?? "video"
            if let sections, !sections.contains(sec) { continue }
            progress = "Scanning \(sec == "video" ? "videos" : sec == "short" ? "shorts" : "live streams")..."
            let r = await listEntries(exe, ArgBuilder.catalogArgs(source: src, settings: settings, ffmpegDir: ffmpegDir,
                                                                  playlists: false, newest: newest, tabURL: tab.url),
                                      noun: "videos", section: tab.section)
            if cancelled { return (all, "cancelled", listed) }
            if let e = r.error {
                if tab.section == nil { return ([], e, listed) }
                // No Shorts / Live tab on this channel is fine; anything else is retried on the next check.
                if e.localizedCaseInsensitiveContains("does not have") { listed.insert(sec) }
                else { appendLog("[\(src.name)] Couldn't list \(sec): \(e)") }
                continue
            }
            listed.insert(sec)
            if channel == nil { channel = r.channelID }
            for e in r.entries where seen.insert(e.id).inserted { all.append(e) }
        }
        // Exact dates for the newest videos from the RSS feed (no yt-dlp needed).
        if settings.fillDates != false, src.url.contains("youtube.com") || src.url.contains("youtu.be") {
            let cid = src.channelID ?? channel ?? FeedDates.channelID(from: src.url)
            let pid = src.kind == .channel ? nil : FeedDates.playlistID(from: src.url)
            let dates = await FeedDates.fetch(channelID: cid, playlistID: pid)
            for i in all.indices { if let d = dates[all[i].id] { all[i].date = d; all[i].dateApprox = nil } }
            if let c = channel, src.channelID != c { await store.mutateSource(src.id) { $0.channelID = c } }
        }
        return (all, all.isEmpty ? "nothing found" : nil, listed)
    }

    /// Lists tabs and marks everything on them as already had (catalog + archive). Returns the tabs that worked.
    private func baselineTabs(_ exe: URL, _ src: Source, _ settings: Settings, _ ffmpegDir: String?,
                              sections: Set<String>) async -> Set<String> {
        let r = await listAllTabs(exe, src, settings, ffmpegDir, sections: sections)
        await store.addEntries(src.id, r.entries)
        await store.appendArchive(src.id, r.entries)
        return r.listed
    }

    static let fillEveryTicks = 20                         // a tick is 30 seconds, so every 10 minutes
    static let fillRestAfterStop: TimeInterval = 6 * 3600

    /// A video listed without a title, and we don't know why yet.
    static func wantsLabel(_ e: CatalogEntry) -> Bool { e.untitled && e.unavailable == nil }

    /// Whether a video still needs looking up. One that failed is passed over, so it can't hold up the rest.
    static func wantsDate(_ e: CatalogEntry, failed: Set<String>) -> Bool {
        e.ignored != true && (e.date == nil || e.dateApprox == true || wantsLabel(e)) && !failed.contains(e.id)
    }

    /// Slowly looks up exact upload dates (and lengths) for videos that only have a rough or missing one, and the
    /// "last updated" date of playlists: a few per call, spaced out so YouTube isn't hammered. This is the least
    /// important YouTube work, so after a stop it waits for hours and leaves the first request to checks and downloads.
    private func fillSomeDates() async {
        guard !draining, currentID == nil, jobs.isEmpty, queue.isEmpty else { return }
        if let p = pausedUntil, p > Date() { return }
        if let l = lastStop, Date().timeIntervalSince(l) < Self.fillRestAfterStop { return }
        let st = await store.snapshot()
        guard st.settings.fillDates != false else { return }
        let limit = 5
        var todo: [(UUID, CatalogKind, CatalogEntry)] = []
        // Videos without a title go first, so Browse soon says why there's nothing to show ("private", "removed", ...).
        for untitled in [true, false] {
            for s in st.sources where todo.count < limit && !s.usesRecipe {
                for e in await store.catalog(s.id, .videos) where Self.wantsLabel(e) == untitled && Self.wantsDate(e, failed: dateLookupsFailed) {
                    todo.append((s.id, .videos, e))
                    if todo.count >= limit { break }
                }
            }
        }
        for s in st.sources where todo.count < limit && !s.usesRecipe {
            for e in await store.catalog(s.id, .playlists) where e.date == nil {
                todo.append((s.id, .playlists, e))
                if todo.count >= limit { break }
            }
        }
        guard !todo.isEmpty, let exe = await ytdlp.executable(st.settings) else { return }
        draining = true
        defer { draining = false }
        cancelled = false; throttled = nil
        let ffmpegDir = ytdlp.ffmpegDirectory()
        let pause = UInt64(max(st.settings.sleepMinSeconds, 3))
        let common = ArgBuilder.commonArgs(settings: st.settings, ffmpegDir: ffmpegDir)
        for (sid, kind, e) in todo {
            if cancelled { return }
            let sink = LineSink()
            let args: [String]
            if kind == .videos {
                args = common + ["--skip-download", "--no-warnings", "--print",
                                 "YTARR_DATE\t%(id)s\t%(upload_date)s\t%(duration_string)s\t%(title)s", e.url]
            } else {
                args = common + ["--skip-download", "--no-warnings", "-J", "--flat-playlist", "--playlist-items", "1", e.url]
            }
            _ = try? await ProcessRunner.run(exe, args, box: box) { sink.add($0) }
            if let line = sink.lines.first(where: { Self.throttleReason($0) != nil }), let t = Self.throttleReason(line) {
                startPause(t, during: "Looking up the date of \(kind == .videos ? "video" : "playlist") \(e.id) (\(e.title)): \(line)")
                return
            }
            var found = "", duration = "", title = ""
            if kind == .videos {
                for l in sink.lines where l.hasPrefix("YTARR_DATE\t") {
                    let f = l.components(separatedBy: "\t")
                    if f.count >= 3, let d = NFO.isoDate(f[2]) { found = d }
                    if f.count >= 4, f[3] != "NA" { duration = f[3] }
                    if f.count >= 5, f[4] != "NA" { title = f[4...].joined(separator: " ") }
                }
            } else if let json = sink.lines.first(where: { $0.hasPrefix("{") }),
                      let obj = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
                      let m = obj["modified_date"] as? String, let d = NFO.isoDate(m) {
                found = d
            }
            if !found.isEmpty, kind == .videos { youTubeWorked() }
            if found.isEmpty {
                let gone = Throttle.unavailable(in: sink.lines, untitled: e.untitled)
                if let why = gone.values.first { appendLog("  No date for \(e.id) (\(e.title)): \(why)") }
                if kind == .videos { await store.markUnavailable(sid, gone) }
            }
            if Self.wantsLabel(e) { dateLookupsFailed.insert(e.id) }   // one try per run, whatever came of it
            if found.isEmpty, e.date != nil { dateLookupsFailed.insert(e.id) }   // keep the rough date rather than blanking it
            else { await store.setMeta(sid, kind, [e.id: (found, duration, title)]) }
            try? await Task.sleep(nanoseconds: pause * 1_000_000_000)
        }
    }

    private func runJob(_ job: Job) async {
        let sid: UUID
        switch job {
        case .scanVideos(let i), .scanPlaylists(let i), .download(let i, _), .refreshCover(let i), .scanOlder(let i, _): sid = i
        case .sendToTunarr(let i, let force): await updateTunarr(i, force: force); return
        }
        guard let src = await store.source(sid) else { return }
        let st = await store.snapshot()
        currentID = sid; currentName = src.name; progress = "Starting..."; cancelled = false; throttled = nil
        currentIsDownload = job.isDownload; pauseStop = false
        defer { currentID = nil; currentName = nil; progress = ""; currentIsDownload = false; pauseStop = false }
        let tag = "[\(src.name)]"

        if src.usesRecipe { await runRecipeJob(job, src, st); return }

        var exeOpt = await ytdlp.executable(st.settings)
        if exeOpt == nil {
            progress = "Installing yt-dlp..."
            if let v = try? await ytdlp.install() { appendLog("Installed yt-dlp \(v)"); versionDirty = true }
            exeOpt = await ytdlp.executable(st.settings)
        }
        guard let exe = exeOpt else { appendLog("\(tag) Error: yt-dlp is not installed (see Settings)"); return }
        let ffmpegDir = ytdlp.ffmpegDirectory()

        switch job {
        case .scanVideos, .scanPlaylists:
            let playlists: Bool
            if case .scanPlaylists = job { playlists = true } else { playlists = false }
            let noun = playlists ? "playlists" : "videos"
            progress = "Scanning \(noun)..."
            appendLog("\(tag) Scanning \(noun) (nothing will be downloaded)...")
            let r: (entries: [CatalogEntry], error: String?)
            if playlists {
                let l = await listEntries(exe, ArgBuilder.catalogArgs(source: src, settings: st.settings, ffmpegDir: ffmpegDir, playlists: true), noun: noun)
                r = (l.entries, l.error)
            } else if let q = ArchiveSearch.query(from: src.url) {
                do {
                    let all = try await ArchiveSearch.list(query: q)
                    let fresh = await store.mergeNew(sid, all)
                    appendLog("\(tag) Found \(all.count) archive.org items (\(fresh.count) not seen before)")
                } catch { appendLog("\(tag) Scan failed: \(error.localizedDescription)") }
                return
            } else {
                let l = await listAllTabs(exe, src, st.settings, ffmpegDir)
                r = (l.entries, l.error)
            }
            if let e = r.error { appendLog("\(tag) Scan \(e == "cancelled" ? "cancelled" : "failed: \(e)")"); return }
            await store.saveCatalog(sid, playlists ? .playlists : .videos, r.entries)
            appendLog("\(tag) Found \(r.entries.count) \(noun)")
            if !playlists, src.sendsToTunarr { jobs.append(.sendToTunarr(sid, force: false)) }

        case .sendToTunarr: break   // handled above
        case .scanOlder:
            appendLog("\(tag) \"Find older episodes\" is only for site recipe sources")

        case .refreshCover:
            // Where this source's videos actually are (newest downloads first), else its download folder.
            var dirs: [URL] = []
            for r in st.history.filter({ $0.sourceName == src.name }).prefix(50) {
                let d = URL(fileURLWithPath: r.path).deletingLastPathComponent()
                if FileManager.default.fileExists(atPath: d.path), !dirs.contains(d) { dirs.append(d) }
            }
            if dirs.isEmpty, let profile = st.profiles.first(where: { $0.id == src.profileID }) {
                let root = AppPaths.expand(st.settings.libraryRoot)
                dirs = [URL(fileURLWithPath: src.destination.isEmpty ? root + "/" + AppPaths.sanitize(profile.name) : AppPaths.expand(src.destination))]
            }
            await saveCovers(src, dirs: dirs, exe: exe, ffmpegDir: ffmpegDir, settings: st.settings, force: true)

        case .download(_, let ids):
            let wanted = Set(ids)
            let picked = await store.catalog(sid, .videos).filter { wanted.contains($0.id) }
            guard !picked.isEmpty, let profile = st.profiles.first(where: { $0.id == src.profileID }) else {
                appendLog("\(tag) Error: nothing to download (profile missing or videos not in the catalog)"); return
            }
            let root = AppPaths.expand(st.settings.libraryRoot)
            let dest = URL(fileURLWithPath: src.destination.isEmpty
                           ? root + "/" + AppPaths.sanitize(profile.name) : AppPaths.expand(src.destination))
            if let vol = Self.missingVolume(dest.path) { appendLog("\(tag) Error: \(vol) is not mounted - nothing downloaded"); return }
            if let low = Self.lowDisk(dest.path, minGB: st.settings.minFreeGB) { appendLog("\(tag) Error: \(low) - nothing downloaded"); return }
            try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
            progress = "Downloading \(picked.count) selected video(s)..."
            appendLog("\(tag) Downloading \(picked.count) selected video(s)...")
            let args = ArgBuilder.downloadArgs(source: src, profile: profile, settings: st.settings, archive: nil,
                                               destination: dest, ffmpegDir: ffmpegDir, urls: picked.map(\.url),
                                               rateLimitKBps: policy(st.settings).limitKBps)
            let sink = LineSink()
            do {
                try await ProcessRunner.run(exe, args, box: box) { [weak self] line in
                    sink.add(line)
                    Task { await self?.ingestLive(line) }
                }
            } catch { appendLog("\(tag) Error: could not run yt-dlp: \(error.localizedDescription)"); return }

            var doneIDs: [String] = [], donePaths: [String] = []
            for line in sink.lines where line.hasPrefix("YTARR_DONE\t") {
                let f = line.components(separatedBy: "\t")
                guard f.count >= 4 else { continue }
                let rec = DownloadRecord(date: Date(), sourceName: src.name, videoID: f[1], title: f[2], path: f[3])
                await store.append(rec); await store.appendEpisode(sid, rec)
                doneIDs.append(f[1]); donePaths.append(f[3])
                appendLog("  Downloaded: \(f[2])")
            }
            // An archive.org item downloads as files whose ids start with the item's id.
            let marked = picked.filter { p in doneIDs.contains { $0 == p.id || $0.hasPrefix(p.id + "/") } }
            await store.markDownloaded(sid, ids: doneIDs + marked.map(\.id))
            if !marked.isEmpty, ArchiveSearch.isSearch(src.url) { await store.appendArchive(sid, marked) }
            writeSidecars(paths: donePaths, profile: profile)
            if !doneIDs.isEmpty { await applyKeepLast(src) }
            if !doneIDs.isEmpty { await autoSonarr(src, paths: donePaths, settings: st.settings) }
            if !doneIDs.isEmpty { await notifyServers(src, st.settings) }
            if src.saveChannelCover == true, throttled == nil, !donePaths.isEmpty {
                await saveCovers(src, dirs: Self.parentFolders(of: donePaths), exe: exe, ffmpegDir: ffmpegDir, settings: st.settings, force: false)
            }
            if !doneIDs.isEmpty, src.isYouTube { youTubeWorked() }
            if let t = throttled { startPause(t) }
            // Private, age-restricted and removed videos fail every time, so they are left out instead of kept for later.
            let skipped = Throttle.unavailable(in: sink.lines)
            if !skipped.isEmpty { appendLog("\(tag) Skipped \(Throttle.summary(skipped)): \(skipped.keys.sorted().joined(separator: ", "))") }
            await store.markUnavailable(sid, skipped)
            // Stopped by a YouTube limit or a download pause (not by Cancel): keep the rest for later.
            let finished = Set(marked.map(\.id))
            let leftover = picked.filter { !finished.contains($0.id) && !doneIDs.contains($0.id) && skipped[$0.id] == nil }.map(\.id)
            if (throttled != nil || pauseStop) && !leftover.isEmpty {
                await store.holdDownloads(sid, leftover)
                appendLog("\(tag) Kept \(leftover.count) picked video(s); they download when the pause ends")
            }
            appendLog("\(tag) \(cancelled && !pauseStop ? "Cancelled" : throttled != nil ? "Stopped (YouTube throttling)" : pauseStop ? "Paused" : "Finished"): \(doneIDs.count) of \(picked.count) downloaded")
            if !doneIDs.isEmpty {
                notify(Notice(kind: .downloaded, title: "YTArr: \(src.name)", body: doneIDs.count == 1 ? "1 video downloaded" : "\(doneIDs.count) videos downloaded"))
            }
        }
    }

    // MARK: Site recipes (no yt-dlp: listing pages are read and audio downloaded directly)

    private func recipeDestination(_ src: Source, _ st: Store.State) -> URL {
        let root = AppPaths.expand(st.settings.libraryRoot)
        let pname = st.profiles.first { $0.id == src.profileID }?.name ?? "Podcasts"
        return URL(fileURLWithPath: src.destination.isEmpty ? root + "/" + AppPaths.sanitize(pname) : AppPaths.expand(src.destination))
    }

    /// Reads listing pages and turns the episode links into catalog entries (in page order, no repeats).
    private func recipeList(_ recipe: SiteRecipe, pages: [String], pattern: String) async -> (entries: [CatalogEntry], error: String?) {
        let ua = RecipeFetcher.userAgent(recipe)
        var out: [CatalogEntry] = [], seen = Set<String>(), errors: [String] = []
        for (i, page) in pages.enumerated() {
            if cancelled { return (out, "cancelled") }
            if i > 0 { try? await Task.sleep(nanoseconds: 1_500_000_000) }
            do {
                let html = try await RecipeFetcher.fetchText(page, ua: ua)
                for item in try RecipeEngine.parseListing(html: html, pageURL: page, pattern: pattern, dateFormat: recipe.dateFormat) {
                    let eid = RecipeEngine.entryID(item.url)
                    guard seen.insert(eid).inserted else { continue }
                    var e = CatalogEntry(id: eid, key: "recipe", title: item.title ?? eid, duration: "", url: item.url)
                    e.date = item.date
                    out.append(e)
                }
            } catch { errors.append(error.localizedDescription) }
        }
        if out.isEmpty { return ([], errors.first ?? "no episode links matched the recipe's pattern") }
        return (out, nil)
    }

    /// Fetches an episode's page, downloads its audio (every part) and tags it.
    /// `noMedia` = the page has no audio yet (try again on a later check).
    private func recipeDownload(_ e: CatalogEntry, recipe: SiteRecipe, src: Source, dest: URL, ffmpegDir: String?)
        async -> (records: [DownloadRecord], noMedia: Bool, error: String?) {
        let ua = RecipeFetcher.userAgent(recipe)
        let ep: RecipeEpisode
        do {
            let html = try await RecipeFetcher.fetchText(e.url, ua: ua)
            ep = try RecipeEngine.parseEpisode(html: html, pageURL: e.url, recipe: recipe)
        } catch { return ([], false, error.localizedDescription) }
        guard !ep.media.isEmpty else { return ([], true, nil) }
        let title = ep.title ?? e.title
        let date = e.date ?? ep.date      // a date the listing states beats a guess from the page
        var image: Data?
        if let u = ep.image { image = await RecipeFetcher.fetchData(u, ua: ua) }
        var recs: [DownloadRecord] = []
        let n = ep.media.count
        for (i, m) in ep.media.enumerated() {
            if cancelled { return (recs, false, "cancelled") }
            let stem = RecipeEngine.fileStem(title: title, date: date, part: i + 1, parts: n)
            let file = dest.appendingPathComponent(stem + "." + RecipeFetcher.ext(m))
            progress = "Downloading \(title)" + (n > 1 ? " (part \(i + 1) of \(n))" : "") + "..."
            do { try await RecipeFetcher.download(m, to: file, ua: ua) }
            catch { return (recs, false, error.localizedDescription) }
            let partTitle = n > 1 ? "\(title) (Part \(i + 1))" : title
            let tagged = await RecipeFetcher.tag(file, ffmpegDir: ffmpegDir, title: partTitle, album: src.name, date: date,
                                                 comment: ep.description, track: n > 1 ? i + 1 : nil, image: image)
            if !tagged { appendLog("  Couldn't write tags to \(file.lastPathComponent) (is ffmpeg installed?)") }
            recs.append(DownloadRecord(date: Date(), sourceName: src.name, videoID: i == 0 ? e.id : "\(e.id)-part\(i + 1)",
                                       title: partTitle, path: file.path))
        }
        return (recs, false, nil)
    }

    /// Downloads catalog entries one at a time, then marks what finished as downloaded and had.
    private func recipeDownloadAll(_ todo: [CatalogEntry], recipe: SiteRecipe, src: Source, st: Store.State)
        async -> (done: [String], noMedia: [String], errors: [String]) {
        let dest = recipeDestination(src, st)
        if let vol = Self.missingVolume(dest.path) { return ([], [], ["\(vol) is not mounted - nothing downloaded"]) }
        if let low = Self.lowDisk(dest.path, minGB: st.settings.minFreeGB) { return ([], [], [low]) }
        try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let ffmpegDir = ytdlp.ffmpegDirectory()
        var done: [String] = [], none: [String] = [], errors: [String] = []
        for (i, e) in todo.enumerated() {
            if cancelled { break }
            if i > 0 { try? await Task.sleep(nanoseconds: 2_000_000_000) }   // be gentle with small sites
            let r = await recipeDownload(e, recipe: recipe, src: src, dest: dest, ffmpegDir: ffmpegDir)
            for rec in r.records { await store.append(rec); await store.appendEpisode(src.id, rec) }
            if r.noMedia { none.append(e.id); appendLog("  No audio on the page yet: \(e.title)"); continue }
            if let err = r.error {
                if err != "cancelled" { errors.append("\(e.title): \(err)"); appendLog("  Failed: \(e.title): \(err)") }
                continue
            }
            done.append(e.id)
            appendLog("  Downloaded: \(r.records.first?.title ?? e.title)")
        }
        let finished = Set(done)
        await store.markDownloaded(src.id, ids: done)
        await store.appendArchive(src.id, todo.filter { finished.contains($0.id) })
        await store.mutateSource(src.id) { s in
            var m = s.recipeMisses ?? [:]
            for x in none { m[x, default: 0] += 1 }
            for x in done { m[x] = nil }
            s.recipeMisses = m.isEmpty ? nil : m
        }
        if !done.isEmpty { await applyKeepLast(src); await notifyServers(src, st.settings) }
        return (done, none, errors)
    }

    /// A scheduled (or "Check now") check of a site recipe source.
    private func runRecipeCheck(_ src: Source, _ st: Store.State) async {
        let id = src.id
        guard let rid = src.recipeID, let recipe = st.recipes?.first(where: { $0.id == rid }) else {
            await finish(id, "Error: this source's site recipe no longer exists"); return
        }
        progress = "Reading the episode list..."
        appendLog("[\(src.name)] Checking for new episodes (recipe: \(recipe.name))...")
        let listed = await recipeList(recipe, pages: RecipeEngine.newestPages(recipe, sourceURL: src.url), pattern: recipe.linkPattern)
        if cancelled { await finish(id, "Cancelled"); return }
        if let e = listed.error { await finish(id, "Error: \(e)"); return }

        if !src.initialSyncDone {
            // First check: the "First check" choice decides what counts as already had.
            await store.saveCatalog(id, .videos, listed.entries)
            var keep = 0
            if src.monitorOnly != true {
                switch src.backfillMode {
                case .all: keep = listed.entries.count
                case .latest: keep = max(src.backfillCount, 0)
                case .fromNow, .nothing: keep = 0
                }
            }
            await store.appendArchive(id, Array(listed.entries.dropFirst(keep)))
            await store.mutateSource(id) { $0.initialSyncDone = true }
            if keep == 0 {
                await finish(id, "Indexed \(listed.entries.count) episodes - nothing downloaded", markInitial: true); return
            }
        } else {
            let fresh = await store.mergeNew(id, listed.entries).filter { $0.ignored != true }
            if src.monitorOnly == true {
                // Marked as had, so switching Monitor only off later doesn't download these.
                await store.appendArchive(id, fresh)
                guard !fresh.isEmpty else { await finish(id, "Monitor - nothing new"); return }
                let titles = fresh.prefix(3).map(\.title).joined(separator: "; ")
                notify(Notice(kind: .newVideos, title: "YTArr: \(src.name)",
                              body: (fresh.count == 1 ? "1 new episode: " : "\(fresh.count) new episodes: ") + String(titles.prefix(140))))
                await finish(id, "Monitor - \(fresh.count) new episode\(fresh.count == 1 ? "" : "s") (not downloaded)")
                return
            }
        }

        // Everything listed that isn't had yet. Pages that still have no audio are retried for 8 checks.
        let archived = await store.archivedIDs(id)
        let misses = (await store.source(id))?.recipeMisses ?? [:]
        var todo = await store.catalog(id, .videos).filter {
            !$0.downloaded && $0.ignored != true && !archived.contains($0.id) && (misses[$0.id] ?? 0) < 8
        }
        if let cap = src.maxPerCheck, cap > 0, todo.count > cap { todo = Array(todo.prefix(cap)) }
        guard !todo.isEmpty else { await finish(id, "OK - nothing new"); return }
        currentIsDownload = true
        let res = await recipeDownloadAll(todo, recipe: recipe, src: src, st: st)
        let waiting = res.noMedia.isEmpty ? "" : " (\(res.noMedia.count) waiting for audio)"
        let result: String
        if cancelled && res.done.isEmpty { result = "Cancelled" }
        else if !res.done.isEmpty { result = "OK - \(res.done.count) new" + waiting + (res.errors.isEmpty ? "" : " (\(res.errors.count) errors)") }
        else if let e = res.errors.last { result = "Error: " + String(e.prefix(200)) }
        else { result = "OK - nothing new" + waiting }
        await finish(id, result)
    }

    /// Browse-page work for a site recipe source.
    private func runRecipeJob(_ job: Job, _ src: Source, _ st: Store.State) async {
        let tag = "[\(src.name)]"
        guard let rid = src.recipeID, let recipe = st.recipes?.first(where: { $0.id == rid }) else {
            appendLog("\(tag) Error: this source's site recipe no longer exists"); return
        }
        switch job {
        case .sendToTunarr: break   // never reaches here (runJob handles it, and recipe sources can't use it)
        case .scanVideos:
            progress = "Reading the episode list..."
            appendLog("\(tag) Reading the episode list (nothing will be downloaded)...")
            let r = await recipeList(recipe, pages: RecipeEngine.newestPages(recipe, sourceURL: src.url), pattern: recipe.linkPattern)
            if let e = r.error { appendLog("\(tag) Scan \(e == "cancelled" ? "cancelled" : "failed: \(e)")"); return }
            let fresh = await store.mergeNew(src.id, r.entries)
            appendLog("\(tag) Found \(r.entries.count) episodes (\(fresh.count) not seen before)")

        case .scanOlder(_, let steps):
            guard RecipeEngine.olderPage(recipe, sourceURL: src.url, step: 0) != nil else {
                appendLog("\(tag) \(RecipeError.noOlderPages.localizedDescription)"); return
            }
            let pattern = recipe.olderLinkPattern.isEmpty ? recipe.linkPattern : recipe.olderLinkPattern
            let byPage = RecipeEngine.olderUsesPages(recipe)
            var known = Set(await store.catalog(src.id, .videos).map(\.id))
            var found: [CatalogEntry] = [], emptyRun = 0
            appendLog("\(tag) Looking for older episodes (\(steps) \(byPage ? "pages" : "months") back; nothing will be downloaded)...")
            for step in 0..<steps {
                if cancelled { break }
                guard let page = RecipeEngine.olderPage(recipe, sourceURL: src.url, step: step) else { break }
                progress = "Looking for older episodes: \(byPage ? "page" : "month") \(step + 1) of \(steps), \(found.count) found..."
                if step > 0 { try? await Task.sleep(nanoseconds: 1_500_000_000) }
                let r = await recipeList(recipe, pages: [page], pattern: pattern)
                if r.entries.isEmpty {
                    // Numbered pages end at the first empty one; months can be empty, so allow a few in a row.
                    emptyRun += 1
                    if byPage || emptyRun >= 6 { break }
                    continue
                }
                emptyRun = 0
                for e in r.entries where known.insert(e.id).inserted { found.append(e) }
            }
            // Older episodes never download on their own: they're marked as had until picked on Browse.
            await store.addEntries(src.id, found)
            await store.appendArchive(src.id, found)
            appendLog("\(tag) Found \(found.count) older episode\(found.count == 1 ? "" : "s"); pick them on the Browse page")

        case .download(_, let ids):
            let wanted = Set(ids)
            let picked = await store.catalog(src.id, .videos).filter { wanted.contains($0.id) }
            guard !picked.isEmpty else { appendLog("\(tag) Error: nothing to download (episodes not in the list)"); return }
            progress = "Downloading \(picked.count) selected episode(s)..."
            appendLog("\(tag) Downloading \(picked.count) selected episode(s)...")
            let res = await recipeDownloadAll(picked, recipe: recipe, src: src, st: st)
            if pauseStop {
                let settled = Set(res.done + res.noMedia)
                let leftover = picked.map(\.id).filter { !settled.contains($0) }
                if !leftover.isEmpty {
                    await store.holdDownloads(src.id, leftover)
                    appendLog("\(tag) Kept \(leftover.count) picked episode(s); they download when downloads resume")
                }
            }
            if let e = res.errors.first, res.done.isEmpty, picked.count > 0, res.noMedia.isEmpty { appendLog("\(tag) Error: \(e)") }
            appendLog("\(tag) \(cancelled ? "Cancelled" : "Finished"): \(res.done.count) of \(picked.count) downloaded"
                      + (res.noMedia.isEmpty ? "" : ", \(res.noMedia.count) have no audio on their page yet"))
            if !res.done.isEmpty {
                notify(Notice(kind: .downloaded, title: "YTArr: \(src.name)",
                              body: res.done.count == 1 ? "1 episode downloaded" : "\(res.done.count) episodes downloaded"))
            }

        case .scanPlaylists, .refreshCover:
            appendLog("\(tag) Not available for site recipe sources")
        }
    }

    // MARK: archive.org searches

    /// Lists an archive.org search through its API and downloads the items that aren't had yet with yt-dlp.
    private func runArchiveSearchCheck(_ src: Source, query: String, profile: Profile, exe: URL, st: Store.State, ffmpegDir: String?) async {
        let id = src.id
        progress = "Searching archive.org..."
        appendLog("[\(src.name)] Searching archive.org: \(query)")
        let all: [CatalogEntry]
        do { all = try await ArchiveSearch.list(query: query) }
        catch { await finish(id, "Error: archive.org search failed: \(error.localizedDescription)"); return }
        if cancelled { await finish(id, "Cancelled"); return }
        guard !all.isEmpty else { await finish(id, "Error: the archive.org search found nothing"); return }

        if !src.initialSyncDone {
            await store.saveCatalog(id, .videos, all)
            var keep = 0
            if src.monitorOnly != true {
                switch src.backfillMode {
                case .all: keep = all.count
                case .latest: keep = max(src.backfillCount, 0)
                case .fromNow, .nothing: keep = 0
                }
            }
            await store.appendArchive(id, Array(all.dropFirst(keep)))
            await store.mutateSource(id) { $0.initialSyncDone = true }
            if keep == 0 { await finish(id, "Indexed \(all.count) archive.org items - nothing downloaded", markInitial: true); return }
        } else {
            let fresh = await store.mergeNew(id, all).filter { $0.ignored != true }
            if src.monitorOnly == true {
                await store.appendArchive(id, fresh)
                guard !fresh.isEmpty else { await finish(id, "Monitor - nothing new"); return }
                let titles = fresh.prefix(3).map(\.title).joined(separator: "; ")
                notify(Notice(kind: .newVideos, title: "YTArr: \(src.name)",
                              body: (fresh.count == 1 ? "1 new item: " : "\(fresh.count) new items: ") + String(titles.prefix(140))))
                await finish(id, "Monitor - \(fresh.count) new item\(fresh.count == 1 ? "" : "s") (not downloaded)")
                return
            }
        }

        let archived = await store.archivedIDs(id)
        var todo = await store.catalog(id, .videos).filter { !$0.downloaded && $0.ignored != true && !archived.contains($0.id) }
        if let cap = src.maxPerCheck, cap > 0, todo.count > cap { todo = Array(todo.prefix(cap)) }
        guard !todo.isEmpty else { await finish(id, "OK - nothing new"); return }

        let root = AppPaths.expand(st.settings.libraryRoot)
        let dest = URL(fileURLWithPath: src.destination.isEmpty ? root + "/" + AppPaths.sanitize(profile.name) : AppPaths.expand(src.destination))
        if let vol = Self.missingVolume(dest.path) { await finish(id, "Error: \(vol) is not mounted - skipped (nothing was written)"); return }
        if let low = Self.lowDisk(dest.path, minGB: st.settings.minFreeGB) { await finish(id, "Error: \(low) - skipped (nothing was downloaded)"); return }
        try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        progress = "Downloading \(todo.count) archive.org item(s)..."
        appendLog("[\(src.name)] Downloading \(todo.count) new archive.org item(s)...")
        let args = ArgBuilder.downloadArgs(source: src, profile: profile, settings: st.settings, archive: store.archiveURL(for: id),
                                           destination: dest, ffmpegDir: ffmpegDir, urls: todo.map(\.url),
                                           rateLimitKBps: policy(st.settings).limitKBps)
        let sink = LineSink()
        do {
            _ = try await ProcessRunner.run(exe, args, box: box) { [weak self] line in
                sink.add(line)
                Task { await self?.ingestLive(line) }
            }
        } catch { await finish(id, "Error: could not run yt-dlp: \(error.localizedDescription)"); return }

        var doneIDs: [String] = [], donePaths: [String] = [], errors: [String] = []
        for line in sink.lines {
            if line.hasPrefix("YTARR_DONE\t") {
                let f = line.components(separatedBy: "\t")
                guard f.count >= 4 else { continue }
                let rec = DownloadRecord(date: Date(), sourceName: src.name, videoID: f[1], title: f[2], path: f[3])
                await store.append(rec); await store.appendEpisode(id, rec)
                doneIDs.append(f[1]); donePaths.append(f[3])
                appendLog("  Downloaded: \(f[2])")
            } else if line.hasPrefix("ERROR:") { errors.append(line) }
        }
        // Items whose files all came down count as had; the rest are tried again next time.
        let done = todo.filter { p in doneIDs.contains { $0 == p.id || $0.hasPrefix(p.id + "/") } }
        await store.markDownloaded(id, ids: done.map(\.id))
        await store.appendArchive(id, done)
        writeSidecars(paths: donePaths, profile: profile)
        if !donePaths.isEmpty {
            await applyKeepLast(src)
            await autoSonarr(src, paths: donePaths, settings: st.settings)
            await notifyServers(src, st.settings)
        }
        let result: String
        if cancelled { result = "Cancelled" }
        else if !done.isEmpty { result = "OK - \(done.count) new" + (errors.isEmpty ? "" : " (\(errors.count) errors)") }
        else if let e = errors.last { result = "Error: " + String(e.prefix(200)) }
        else { result = "OK - nothing new" }
        await finish(id, result)
    }

    // MARK: Sonarr matching

    /// The episode list and show name for a source's Sonarr series.
    private func sonarrTarget(_ src: Source, _ settings: Settings) async throws -> (show: String, episodes: [SonarrEpisode]) {
        guard MediaServers.sonarrConfigured(settings) else { throw MediaServers.Failure.notConfigured }
        guard let sid = src.sonarrSeriesID else { throw SonarrError.noSeries }
        let eps = try await MediaServers.sonarrEpisodes(settings, seriesID: sid)
        var show = (src.sonarrShowName ?? "").trimmingCharacters(in: .whitespaces)
        if show.isEmpty { show = (try? await MediaServers.sonarrSeries(settings))?.first { $0.id == sid }?.title ?? src.name }
        return (show, eps)
    }

    public enum SonarrError: LocalizedError {
        case noSeries
        public var errorDescription: String? { "pick a Sonarr series on the source's settings first" }
    }

    /// What "Match to Sonarr" would rename among this source's downloaded files. Nothing is changed.
    public func sonarrPlan(_ id: UUID) async throws -> (show: String, renames: [SonarrRename]) {
        guard let src = await store.source(id) else { throw SonarrError.noSeries }
        let st = await store.snapshot()
        let t = try await sonarrTarget(src, st.settings)
        let paths = await store.episodes(id, sourceName: src.name).map(\.path)
        return (t.show, SonarrRenamer.plan(paths: paths, showName: t.show, episodes: t.episodes))
    }

    /// Renames the chosen files and (optionally) asks Sonarr to import their folders. Returns a summary.
    public func sonarrApply(_ id: UUID, paths: Set<String>, importToSonarr: Bool) async -> String {
        guard let src = await store.source(id) else { return "Source not found" }
        let st = await store.snapshot()
        do {
            let plan = try await sonarrPlan(id)
            let chosen = plan.renames.filter { paths.contains($0.path) }
            return await renameAndImport(src, chosen, settings: st.settings, importToSonarr: importToSonarr)
        } catch { return "Couldn't match: \(error.localizedDescription)" }
    }

    private func renameAndImport(_ src: Source, _ chosen: [SonarrRename], settings: Settings, importToSonarr: Bool) async -> String {
        let moves = SonarrRenamer.apply(chosen)
        await store.renamePaths(src.id, moves)
        for (o, n) in moves.sorted(by: { $0.key < $1.key }) {
            appendLog("[\(src.name)] Renamed for Sonarr: \((o as NSString).lastPathComponent) -> \((n as NSString).lastPathComponent)")
        }
        var msg = "Renamed \(moves.count) of \(chosen.count) file\(chosen.count == 1 ? "" : "s")."
        if importToSonarr && !moves.isEmpty {
            let folders = Set(moves.values.map { ($0 as NSString).deletingLastPathComponent })
            var failed: [String] = []
            for f in folders.sorted() {
                do { try await MediaServers.sonarrImport(settings, folder: f) }
                catch { failed.append("\(f): \(error.localizedDescription)") }
            }
            if failed.isEmpty {
                msg += " Asked Sonarr to import \(folders.count == 1 ? "the folder" : "\(folders.count) folders") (Activity in Sonarr shows the result)."
                appendLog("[\(src.name)] Asked Sonarr to import \(folders.count) folder(s)")
            } else {
                msg += " Sonarr import failed: " + failed.joined(separator: "; ")
                appendLog("[\(src.name)] Sonarr import failed: " + failed.joined(separator: "; "))
            }
        }
        return msg
    }

    /// After a download: rename confident matches (high only) and hand them to Sonarr, when the source asks for it.
    private func autoSonarr(_ src: Source, paths: [String], settings: Settings) async {
        guard src.sonarrAuto == true, src.sonarrSeriesID != nil, !paths.isEmpty else { return }
        do {
            let t = try await sonarrTarget(src, settings)
            let plan = SonarrRenamer.plan(paths: paths, showName: t.show, episodes: t.episodes)
            let sure = plan.filter { $0.match?.confidence == .high && !$0.clash }
            let unsure = plan.count - sure.count
            if !sure.isEmpty { _ = await renameAndImport(src, sure, settings: settings, importToSonarr: true) }
            if unsure > 0 { appendLog("[\(src.name)] \(unsure) download(s) need a look on Match to Sonarr (no confident episode match)") }
        } catch { appendLog("[\(src.name)] Sonarr matching skipped: \(error.localizedDescription)") }
    }

    /// Live progress line from yt-dlp's progress template.
    private func ingestLive(_ line: String) {
        // Stop at the first sign of throttling; carrying on only makes YouTube's block last longer.
        if throttled == nil, let t = Self.throttleReason(line) { throttled = t; box.terminate() }
        // Stream yt-dlp's own output into the log as it happens (progress/done markers are handled separately).
        if !line.isEmpty && !line.hasPrefix("YTARR_PROG") && !line.hasPrefix("YTARR_DONE") { appendLog("  \(line)") }
        if line.hasPrefix("YTARR_PROG\t") {
            let f = line.components(separatedBy: "\t")
            if f.count >= 4 {
                progress = "Downloading \(f[1].trimmingCharacters(in: .whitespaces)) at \(f[2].trimmingCharacters(in: .whitespaces)), ETA \(f[3].trimmingCharacters(in: .whitespaces))"
            }
        } else if line.hasPrefix("[download] Destination:") || line.hasPrefix("[Merger]") || line.hasPrefix("[ExtractAudio]")
                    || line.hasPrefix("[download] Downloading item") || line.hasPrefix("[youtube]") {
            progress = String(line.prefix(160))
        }
    }
}

/// "Keep the last N" - which downloaded videos to remove, and which files belong to each.
public enum Cleanup {
    /// Newest first by download date. Records whose file is already gone are dropped from the list but don't count toward N.
    public static func plan(_ episodes: [DownloadRecord], keep: Int, exists: (String) -> Bool) -> (remove: [DownloadRecord], gone: [DownloadRecord]) {
        var kept = 0
        var remove: [DownloadRecord] = [], gone: [DownloadRecord] = []
        for r in episodes.sorted(by: { $0.date > $1.date }) {
            if !exists(r.path) { gone.append(r); continue }
            if kept < keep { kept += 1 } else { remove.append(r) }
        }
        return (remove, gone)
    }

    /// The video plus its sidecars (same name, different extension: .nfo, .jpg, .info.json, subtitles).
    public static func files(forVideoAt path: String) -> [URL] {
        let url = URL(fileURLWithPath: path)
        let dir = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        var out = [url]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for n in names.sorted() where n.hasPrefix(stem + ".") && n != url.lastPathComponent {
            out.append(dir.appendingPathComponent(n))
        }
        return out
    }

    /// Moves a file to the Trash when possible (macOS); otherwise deletes it.
    public static func remove(_ url: URL) {
        let fm = FileManager.default
        #if os(macOS)
        if (try? fm.trashItem(at: url, resultingItemURL: nil)) != nil { return }
        #endif
        try? fm.removeItem(at: url)
    }
}
