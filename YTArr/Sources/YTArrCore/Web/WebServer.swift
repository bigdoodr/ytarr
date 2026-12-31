import Foundation
import Hummingbird
import HTTPTypes
import NIOCore

/// Blocks cross-site form posts (CSRF) and DNS-rebinding: the Host must be a loopback name when bound to
/// loopback, and every state-changing request must come from a page on this same host.
struct OriginGuard<Context: RequestContext>: RouterMiddleware {
    let loopbackOnly: Bool
    static func hostOnly(_ h: String) -> String {
        var x = h.lowercased()
        if x.hasPrefix("[") { if let e = x.firstIndex(of: "]") { return String(x[x.startIndex...e]) } }
        if let c = x.firstIndex(of: ":") { x = String(x[x.startIndex..<c]) }
        return x
    }
    func handle(_ request: Request, context: Context, next: (Request, Context) async throws -> Response) async throws -> Response {
        let host = request.head.authority.map(Self.hostOnly) ?? ""
        if loopbackOnly, !["localhost", "127.0.0.1", "[::1]"].contains(host) {
            return Response(status: .forbidden)
        }
        if request.method != .get && request.method != .head {
            let src = request.headers[.origin] ?? request.headers[.referer]
            guard let src, let u = URL(string: src), let h = u.host else { return Response(status: .forbidden) }
            let sh = h.contains(":") ? "[\(h.lowercased())]" : h.lowercased()
            if sh != host { return Response(status: .forbidden) }
        }
        return try await next(request, context)
    }
}

public struct WebConfig: Sendable {
    public var bind: String
    public var port: Int
    public var password: String?
    public var username: String
    public init(bind: String = "127.0.0.1", port: Int = 8686, password: String? = nil, username: String = "admin") {
        self.bind = bind; self.port = port; self.password = password; self.username = username
    }
}

private func html(_ s: String, status: HTTPResponse.Status = .ok) -> Response {
    Response(status: status, headers: [.contentType: "text/html; charset=utf-8"],
             body: ResponseBody(byteBuffer: ByteBuffer(string: s)))
}
/// Streams a file, honouring Range requests (podcast apps seek and resume).
private func serveFile(_ path: String, mime: String, request: Request) -> Response {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
          let size = (attrs[.size] as? NSNumber)?.intValue, size > 0 else { return Response(status: .notFound) }
    var start = 0, end = size - 1, partial = false
    if let r = request.headers[.range], r.hasPrefix("bytes="), !r.contains(",") {
        let parts = r.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        if parts.count == 2 {
            if parts[0].isEmpty, let n = Int(parts[1]), n > 0 { start = max(0, size - n) }
            else if let a = Int(parts[0]) { start = a; if let b = Int(parts[1]) { end = min(b, size - 1) } }
            partial = true
        }
        if start > end || start >= size {
            return Response(status: .rangeNotSatisfiable, headers: [.contentRange: "bytes */\(size)"])
        }
    }
    let length = end - start + 1
    var headers: HTTPFields = [.contentType: mime, .acceptRanges: "bytes"]
    if partial { headers[.contentRange] = "bytes \(start)-\(end)/\(size)" }
    let from = start
    return Response(status: partial ? .partialContent : .ok, headers: headers,
                    body: ResponseBody(contentLength: length) { writer in
        guard let h = FileHandle(forReadingAtPath: path) else { try await writer.finish(nil); return }
        defer { try? h.close() }
        try h.seek(toOffset: UInt64(from))
        var remaining = length
        while remaining > 0 {
            guard let d = try h.read(upToCount: min(262_144, remaining)), !d.isEmpty else { break }
            remaining -= d.count
            try await writer.write(ByteBuffer(data: d))
        }
        try await writer.finish(nil)
    })
}
/// "2.5" (MB/s) -> 2500 KB/s; blank, zero or junk -> nil (no limit).
private func Self_mbToKBps(_ s: String) -> Int? {
    guard let mb = Double(s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")), mb > 0 else { return nil }
    return max(1, Int((mb * 1000).rounded()))
}
private func redirect(_ to: String) -> Response { Response(status: .seeOther, headers: [.location: to]) }
/// Back to the page a form was posted from (the Downloads menu is on every page), else to `fallback`.
/// Only the path and query are kept, so this never redirects off the site.
private func back(_ request: Request, fallback: String = "/activity") -> Response {
    redirect(backPath(request.headers[.referer], fallback: fallback))
}
func backPath(_ referer: String?, fallback: String) -> String {
    guard let r = referer, let u = URLComponents(string: r), u.path.hasPrefix("/"), !u.path.hasPrefix("//"),
          u.path != "/login" else { return fallback }
    return u.percentEncodedPath + (u.percentEncodedQuery.map { "?" + $0 } ?? "")
}
private func jsonString(_ v: String) -> String {
    guard let d = try? JSONEncoder().encode(v), let t = String(data: d, encoding: .utf8) else { return "\"\"" }
    return t
}
private func notFound() -> Response { html("<h1>Not found</h1>", status: .notFound) }

/// Applies the Media servers form to settings. Keys are never sent back to the browser, so a blank key field means "keep the saved one".
private func applyMediaFields(_ f: Form, _ s: inout Settings) {
    s.jellyfinURL = f.str("jellyfinURL")
    if !f.str("jellyfinAPIKey").isEmpty { s.jellyfinAPIKey = f.str("jellyfinAPIKey") }
    if s.jellyfinURL?.isEmpty == true { s.jellyfinAPIKey = nil }
    s.absURL = f.str("absURL")
    if !f.str("absAPIToken").isEmpty { s.absAPIToken = f.str("absAPIToken") }
    if s.absURL?.isEmpty == true { s.absAPIToken = nil }
    s.tunarrURL = f.str("tunarrURL").isEmpty ? nil : f.str("tunarrURL")
    s.sonarrURL = f.str("sonarrURL")
    if !f.str("sonarrAPIKey").isEmpty { s.sonarrAPIKey = f.str("sonarrAPIKey") }
    if s.sonarrURL?.isEmpty == true { s.sonarrAPIKey = nil }
}

/// Applies the Phone notifications form to settings (blank secret = keep the saved one).
private func applyNotificationFields(_ f: Form, _ s: inout Settings) {
    s.pushService = ["ntfy", "pushover"].contains(f.str("pushService")) ? f.str("pushService") : nil
    s.ntfyServer = f.str("ntfyServer").isEmpty ? nil : f.str("ntfyServer")
    s.ntfyTopic = f.str("ntfyTopic").isEmpty ? nil : f.str("ntfyTopic")
    if !f.str("ntfyToken").isEmpty { s.ntfyToken = f.str("ntfyToken") }
    if s.ntfyTopic == nil { s.ntfyToken = nil }
    if !f.str("pushoverUserKey").isEmpty { s.pushoverUserKey = f.str("pushoverUserKey") }
    if !f.str("pushoverAppToken").isEmpty { s.pushoverAppToken = f.str("pushoverAppToken") }
    s.pushOnDownload = f.bool("pushOnDownload"); s.pushOnNew = f.bool("pushOnNew"); s.pushOnProblem = f.bool("pushOnProblem")
}

private func form(_ request: Request) async throws -> Form {
    let buf = try await request.body.collect(upTo: 1 << 20)
    return Form(String(buffer: buf))
}

/// Builds the router for the web UI.
public func makeRouter(store: Store, engine: Engine, password: String?, username: String = "admin", loopbackOnly: Bool = true) -> Router<BasicRequestContext> {
    let router = Router(context: BasicRequestContext.self)
    router.add(middleware: OriginGuard(loopbackOnly: loopbackOnly))
    let auth = AuthState()
    let authOn = !(password ?? "").isEmpty
    let loginName = username.isEmpty ? "admin" : username
    H.showSignOut = authOn
    if authOn { router.add(middleware: FormsAuth(username: loginName, password: password ?? "", state: auth)) }

    @Sendable func uuid(_ ctx: BasicRequestContext) -> UUID? { ctx.parameters.get("id").flatMap(UUID.init(uuidString:)) }

    // ---- Sign in / out ("Forms (Login Page)")
    router.get("/login") { request, _ in
        let next = safeNextPath(request.uri.queryParameters["next"].map(String.init) ?? "/")
        if !authOn { return redirect("/") }
        if let t = request.cookies[AuthState.cookieName]?.value, auth.isValid(t) { return redirect(next) }
        return html(H.loginPage(error: nil, next: next))
    }
    router.post("/login") { request, _ in
        guard authOn else { return redirect("/") }
        let f = try await form(request)
        let next = safeNextPath(f.str("next"))
        if let wait = auth.lockoutRemaining() {
            return html(H.loginPage(error: "Too many failed attempts. Try again in \(wait) seconds.", next: next), status: .tooManyRequests)
        }
        let userOK = AuthState.secureEqual(f.str("username"), loginName)
        let passOK = AuthState.secureEqual(f.raw("password"), password ?? "")
        guard userOK && passOK else {
            auth.recordFailure()
            try? await Task.sleep(nanoseconds: 1_000_000_000)   // slows down guessing
            return html(H.loginPage(error: "Incorrect username or password.", next: next), status: .unauthorized)
        }
        let remember = f.bool("remember")
        let lifetime: TimeInterval = remember ? 30 * 86400 : 12 * 3600
        var res = redirect(next)
        res.setCookie(Cookie(name: AuthState.cookieName, value: auth.startSession(lifetime: lifetime),
                             maxAge: remember ? Int(lifetime) : nil, path: "/", httpOnly: true, sameSite: .lax))
        return res
    }
    router.post("/logout") { request, _ in
        if let t = request.cookies[AuthState.cookieName]?.value { auth.endSession(t) }
        var res = redirect("/login")
        res.setCookie(Cookie(name: AuthState.cookieName, value: "", maxAge: 0, path: "/", httpOnly: true, sameSite: .lax))
        return res
    }

    // ---- Sources
    router.get("/") { request, _ in
        let st = await store.snapshot()
        var base: String?
        if st.sources.contains(where: { $0.podcastFeed == true }) {
            base = "http://\(request.head.authority ?? "localhost")/feeds/\(await store.feedToken())/"
        }
        return html(H.page("Sources", active: "sources", status: await engine.status(), refresh: true,
                           Pages.sources(st, await engine.status(), feedBase: base)))
    }
    // Library lists come live from the media servers (nothing hardcoded); a failure just disables that picker.
    @Sendable func choices(_ configured: Bool, _ fetch: @Sendable () async throws -> [MediaLibrary]) async -> Pages.MediaChoices {
        guard configured else { return Pages.MediaChoices() }
        do { return Pages.MediaChoices(configured: true, libraries: try await fetch(), error: nil) }
        catch { return Pages.MediaChoices(configured: true, libraries: [], error: error.localizedDescription) }
    }
    @Sendable func mediaChoices() async -> (jellyfin: Pages.MediaChoices, abs: Pages.MediaChoices, sonarr: Pages.MediaChoices) {
        let s = await store.snapshot().settings
        async let jf = choices(MediaServers.jellyfinConfigured(s)) { try await MediaServers.jellyfinLibraries(s) }
        async let ab = choices(MediaServers.absConfigured(s)) { try await MediaServers.absLibraries(s) }
        async let so = choices(MediaServers.sonarrConfigured(s)) {
            try await MediaServers.sonarrSeries(s).map { MediaLibrary(id: String($0.id), name: $0.title, kind: "") }
        }
        return await (jf, ab, so)
    }
    router.get("/sources/new") { _, _ in
        let st = await store.snapshot()
        let m = await mediaChoices()
        return html(H.page("Add source", active: "sources", status: await engine.status(),
                           Pages.sourceForm(st, nil, isNew: true, jellyfin: m.jellyfin, audiobookshelf: m.abs, sonarr: m.sonarr)))
    }
    router.get("/sources/:id") { request, ctx in
        guard let id = uuid(ctx), let s = await store.source(id) else { return notFound() }
        let m = await mediaChoices()
        var feed: String?
        if s.podcastFeed == true {
            feed = "http://\(request.head.authority ?? "localhost")/feeds/\(await store.feedToken())/\(id.uuidString)/feed.xml"
        }
        return html(H.page(s.name, active: "sources", status: await engine.status(),
                           Pages.sourceForm(await store.snapshot(), s, isNew: false, jellyfin: m.jellyfin, audiobookshelf: m.abs, sonarr: m.sonarr, feedURL: feed)))
    }
    @Sendable func apply(_ f: Form, to s: inout Source) {
        s.name = f.str("name"); s.url = Source.normalizedURL(f.str("url"))
        if let p = UUID(uuidString: f.str("profile")) { s.profileID = p }
        s.destination = f.str("destination")
        s.jellyfinLibraryID = f.str("jellyfinLibrary").isEmpty ? nil : f.str("jellyfinLibrary")
        s.absLibraryID = f.str("absLibrary").isEmpty ? nil : f.str("absLibrary")
        s.intervalMinutes = max(15, f.int("interval", default: 360))
        s.backfillMode = BackfillMode(rawValue: f.str("backfill")) ?? .nothing
        s.backfillCount = max(0, f.int("count", default: 10))
        s.maxPerCheck = f.int("maxPerCheck", default: 0) > 0 ? f.int("maxPerCheck", default: 0) : nil
        s.keepLast = f.int("keepLast", default: 0) > 0 ? f.int("keepLast", default: 0) : nil
        s.monitorOnly = f.bool("monitorOnly")
        s.podcastFeed = f.bool("podcastFeed")
        s.saveChannelCover = f.bool("channelCover")
        s.skipShorts = f.bool("skipShorts"); s.skipLive = f.bool("skipLive")
        s.titleRegex = f.str("titleRegex"); s.extraArgs = f.str("extraArgs")
        s.enabled = f.bool("enabled")
        s.kind = Source.detectKind(s.url)
        s.recipeID = UUID(uuidString: f.str("recipe"))
        s.sonarrSeriesID = Int(f.str("sonarrSeries"))
        s.sonarrShowName = f.str("sonarrShowName").isEmpty ? nil : f.str("sonarrShowName")
        s.sonarrAuto = f.bool("sonarrAuto")
        s.tunarrPlaylist = f.str("tunarrPlaylist").isEmpty ? nil : f.str("tunarrPlaylist")
        s.tunarrOrder = TunarrOrder(rawValue: f.str("tunarrOrder"))
        s.tunarrTitle = f.str("tunarrTitle").isEmpty ? nil : f.str("tunarrTitle")
        if s.name.isEmpty { s.name = s.url }
    }
    router.post("/sources") { request, _ in
        let f = try await form(request)
        // A site recipe with its own listing page needs no URL; everything else does.
        let recipe = UUID(uuidString: f.str("recipe"))
        guard !f.str("url").isEmpty || recipe != nil else { return redirect("/sources/new") }
        var s = Source(name: "", url: "", profileID: UUID())
        apply(f, to: &s)
        if s.name.isEmpty, let r = recipe, let rc = await store.recipe(r) { s.name = rc.name }
        await store.upsert(s)
        await engine.checkNow(s.id)          // first check right away
        // "Index only" sources go straight to the picker; it fills in once the scan finishes.
        if s.podcastFeed == true { return redirect("/sources/\(s.id)") }   // so the new feed link is right there
        return redirect(s.backfillMode == .nothing || s.monitorOnly == true ? "/sources/\(s.id)/browse" : "/")
    }
    router.post("/sources/:id") { request, ctx in
        guard let id = uuid(ctx), var s = await store.source(id) else { return notFound() }
        let hadFeed = s.podcastFeed == true
        let before = [s.tunarrPlaylist, s.tunarrOrder?.rawValue, s.tunarrTitle]
        apply(try await form(request), to: &s)
        await store.upsert(s)
        if s.sendsToTunarr, before != [s.tunarrPlaylist, s.tunarrOrder?.rawValue, s.tunarrTitle] { await engine.sendToTunarr(id, force: false) }
        return redirect(s.podcastFeed == true && !hadFeed ? "/sources/\(id)" : "/")
    }
    router.post("/sources/:id/delete") { _, ctx in
        if let id = uuid(ctx) { await store.deleteSource(id) }
        return redirect("/")
    }
    router.post("/sources/:id/check") { _, ctx in
        if let id = uuid(ctx) { await engine.checkNow(id) }
        return redirect("/activity")
    }

    // ---- Browse: pick videos / playlists without downloading everything
    router.post("/sources/:id/seen") { _, ctx in
        guard let id = uuid(ctx) else { return notFound() }
        await store.clearNew(id)
        return redirect("/sources/\(id)/browse")
    }
    router.get("/sources/:id/browse") { request, ctx in
        guard let id = uuid(ctx), let s = await store.source(id) else { return notFound() }
        let status = await engine.status()
        let busy = status.running == s.name || status.queued.contains(s.name)
        return html(H.page(s.name, active: "sources", status: status,
                           Pages.browse(s, videos: await store.catalog(id, .videos), playlists: await store.catalog(id, .playlists),
                                        busy: busy, progress: status.progress,
                                        showIgnored: request.uri.query?.contains("ignored=1") == true)))
    }
    router.get("/sources/:id/browse-status") { _, ctx in
        guard let id = uuid(ctx), let s = await store.source(id) else { return notFound() }
        let status = await engine.status()
        let busy = status.running == s.name || status.queued.contains(s.name)
        let body = "{\"busy\":\(busy),\"progress\":" + jsonString(status.running == s.name ? status.progress : "") + "}"
        var headers = HTTPFields()
        headers[.contentType] = "application/json"
        headers[.cacheControl] = "no-store"
        return Response(status: .ok, headers: headers, body: .init(byteBuffer: ByteBuffer(string: body)))
    }
    router.post("/sources/:id/ignore") { request, ctx in
        guard let id = uuid(ctx) else { return notFound() }
        await store.setIgnored(id, ids: try await form(request).all("v"), ignored: true)
        return redirect("/sources/\(id)/browse")
    }
    router.post("/sources/:id/download-all/:section") { _, ctx in
        guard let id = uuid(ctx) else { return notFound() }
        let sec = ctx.parameters.get("section") ?? "video"
        let todo = await store.catalog(id, .videos).filter {
            !$0.downloaded && $0.ignored != true && ($0.section ?? "video") == sec
        }
        await engine.download(id, videoIDs: Array(todo.prefix(500)).map(\.id))
        return redirect("/activity")
    }
    router.post("/sources/:id/unignore") { request, ctx in
        guard let id = uuid(ctx) else { return notFound() }
        await store.setIgnored(id, ids: try await form(request).all("v"), ignored: false)
        return redirect("/sources/\(id)/browse#ign")
    }
    router.post("/sources/:id/cover") { _, ctx in
        guard let id = uuid(ctx) else { return notFound() }
        await engine.refreshCover(id)
        return redirect("/sources/\(id)/browse")
    }
    router.post("/sources/:id/scan") { _, ctx in
        guard let id = uuid(ctx) else { return notFound() }
        await engine.scanVideos(id)
        return redirect("/sources/\(id)/browse")
    }
    router.post("/sources/:id/tunarr") { _, ctx in
        guard let id = uuid(ctx) else { return notFound() }
        await engine.sendToTunarr(id, force: true)
        return redirect("/sources/\(id)/browse")
    }
    router.post("/sources/:id/older") { request, ctx in
        guard let id = uuid(ctx) else { return notFound() }
        await engine.findOlder(id, steps: try await form(request).int("steps", default: 12))
        return redirect("/sources/\(id)/browse")
    }
    router.get("/sources/:id/sonarr") { _, ctx in
        guard let id = uuid(ctx), let s = await store.source(id) else { return notFound() }
        let body: String
        do {
            let plan = try await engine.sonarrPlan(id)
            body = Pages.sonarrMatch(s, show: plan.show, plan.renames)
        } catch {
            body = "<h1>Match to Sonarr</h1><p class=bad>\(H.esc(error.localizedDescription))</p><p><a class=\"btn\" href=\"/sources/\(id)\">Source settings</a></p>"
        }
        return html(H.page("Match to Sonarr", active: "sources", status: await engine.status(), body))
    }
    router.post("/sources/:id/sonarr") { request, ctx in
        guard let id = uuid(ctx), let s = await store.source(id) else { return notFound() }
        let f = try await form(request)
        let msg = await engine.sonarrApply(id, paths: Set(f.all("p")), importToSonarr: f.bool("import"))
        return html(H.page("Match to Sonarr", active: "sources", status: await engine.status(),
                           "<h1>Match to Sonarr: \(H.esc(s.name))</h1><p>\(H.esc(msg))</p><p><a class=\"btn\" href=\"/sources/\(id)/sonarr\">Back to matches</a> <a class=\"btn\" href=\"/sources/\(id)/browse\">Browse</a></p>"))
    }
    router.post("/sources/:id/scan-playlists") { _, ctx in
        guard let id = uuid(ctx) else { return notFound() }
        await engine.scanPlaylists(id)
        return redirect("/sources/\(id)/browse")
    }
    router.post("/sources/:id/download") { request, ctx in
        guard let id = uuid(ctx) else { return notFound() }
        await engine.download(id, videoIDs: try await form(request).all("v"))
        return redirect("/activity")
    }
    router.post("/sources/:id/playlists/add") { request, ctx in
        guard let id = uuid(ctx), let parent = await store.source(id) else { return notFound() }
        let wanted = Set(try await form(request).all("pl"))
        let known = Set(await store.snapshot().sources.map(\.url))
        for pl in await store.catalog(id, .playlists) where wanted.contains(pl.id) && !known.contains(pl.url) {
            var s = Source(name: pl.title, url: pl.url, profileID: parent.profileID)
            s.kind = Source.detectKind(pl.url)
            s.destination = parent.destination
            s.intervalMinutes = parent.intervalMinutes
            s.backfillMode = .nothing                 // index only: nothing downloads until picked
            s.skipShorts = parent.skipShorts; s.skipLive = parent.skipLive
            await store.upsert(s)
            await engine.checkNow(s.id)
        }
        return redirect("/")
    }
    router.post("/check-all") { _, _ in await engine.checkAll(); return redirect("/activity") }

    // ---- Profiles
    router.get("/profiles") { _, _ in
        html(H.page("Profiles", active: "profiles", status: await engine.status(), Pages.profiles(await store.snapshot())))
    }
    router.get("/profiles/new") { _, _ in
        html(H.page("New profile", active: "profiles", status: await engine.status(), Pages.profileForm(nil, isNew: true, inUse: false)))
    }
    router.get("/profiles/:id") { _, ctx in
        guard let id = uuid(ctx), let p = await store.profile(id) else { return notFound() }
        let used = await store.snapshot().sources.contains { $0.profileID == id }
        return html(H.page(p.name, active: "profiles", status: await engine.status(), Pages.profileForm(p, isNew: false, inUse: used)))
    }
    @Sendable func apply(_ f: Form, to p: inout Profile) {
        p.name = f.str("name"); p.kind = ProfileKind(rawValue: f.str("kind")) ?? .video
        p.format = f.str("format"); p.mergeFormat = f.str("mergeFormat")
        p.audioFormat = f.str("audioFormat"); p.audioQuality = f.str("audioQuality")
        p.outputTemplate = f.str("outputTemplate")
        p.embedMetadata = f.bool("embedMetadata"); p.embedThumbnail = f.bool("embedThumbnail")
        p.writeInfoJSON = f.bool("writeInfoJSON"); p.embedSubs = f.bool("embedSubs")
        p.writeThumbnail = f.bool("writeThumbnail"); p.nfoStyle = NFOStyle(rawValue: f.str("nfoStyle")) ?? NFOStyle.off
        p.albumTag = f.str("albumTag").isEmpty ? nil : f.str("albumTag")
        p.artistTag = f.str("artistTag").isEmpty ? nil : f.str("artistTag")
        p.sponsorblockRemove = f.str("sponsorblock"); p.extraArgs = f.str("extraArgs")
        if p.name.isEmpty { p.name = "Untitled profile" }
        if p.format.isEmpty { p.format = "bv*+ba/b" }
        if p.outputTemplate.isEmpty { p.outputTemplate = "%(title)s [%(id)s].%(ext)s" }
    }
    router.post("/profiles") { request, _ in
        var p = Profile(name: "", kind: .video, format: "", outputTemplate: "")
        apply(try await form(request), to: &p)
        await store.upsert(p)
        return redirect("/profiles")
    }
    router.post("/profiles/:id") { request, ctx in
        guard let id = uuid(ctx), var p = await store.profile(id) else { return notFound() }
        apply(try await form(request), to: &p)
        await store.upsert(p)
        return redirect("/profiles")
    }
    router.post("/profiles/:id/delete") { _, ctx in
        if let id = uuid(ctx) { _ = await store.deleteProfile(id) }
        return redirect("/profiles")
    }

    // ---- Site recipes
    router.get("/recipes") { _, _ in
        html(H.page("Recipes", active: "recipes", status: await engine.status(), Pages.recipes(await store.snapshot())))
    }
    router.get("/recipes/new") { _, _ in
        html(H.page("New recipe", active: "recipes", status: await engine.status(), Pages.recipeForm(nil, isNew: true, inUse: false)))
    }
    router.get("/recipes/:id") { _, ctx in
        guard let id = uuid(ctx), let r = await store.recipe(id) else { return notFound() }
        let used = await store.snapshot().sources.contains { $0.recipeID == id }
        return html(H.page(r.name, active: "recipes", status: await engine.status(), Pages.recipeForm(r, isNew: false, inUse: used)))
    }
    @Sendable func recipeFrom(_ f: Form) -> SiteRecipe {
        var r = SiteRecipe(id: UUID(uuidString: f.str("id")) ?? UUID(), name: f.str("name"), linkPattern: f.raw("linkPattern"))
        r.listURL = Source.normalizedURL(f.str("listURL")); r.olderURL = Source.normalizedURL(f.str("olderURL"))
        r.olderLinkPattern = f.raw("olderLinkPattern"); r.mediaPattern = f.raw("mediaPattern")
        r.mediaExclude = f.raw("mediaExclude"); r.titleCleanup = f.raw("titleCleanup")
        r.dateFormat = f.str("dateFormat"); r.userAgent = f.str("userAgent")
        r.firstPage = f.int("firstPage", default: 1); r.allMedia = f.bool("allMedia")
        if r.name.isEmpty { r.name = "Untitled recipe" }
        return r
    }
    @Sendable func saveRecipe(_ f: Form, isNew: Bool) async -> Response {
        let r = recipeFrom(f)
        if let bad = RecipeEngine.validate(r) {
            let used = await store.snapshot().sources.contains { $0.recipeID == r.id }
            return html(H.page("Recipe", active: "recipes", status: await engine.status(),
                               Pages.recipeForm(r, isNew: isNew, inUse: used, testURL: f.str("testURL"), error: bad)), status: .badRequest)
        }
        await store.upsert(r)
        return redirect("/recipes")
    }
    router.post("/recipes") { request, _ in
        let f = try await form(request)
        return await saveRecipe(f, isNew: true)
    }
    router.post("/recipes/test") { request, _ in
        let f = try await form(request)
        let r = recipeFrom(f)
        let isNew = f.bool("isNew") && !f.str("isNew").isEmpty
        let used = await store.snapshot().sources.contains { $0.recipeID == r.id }
        let result = await RecipeFetcher.test(r, sourceURL: f.str("testURL"))
        return html(H.page("Test recipe", active: "recipes", status: await engine.status(),
                           Pages.recipeForm(r, isNew: isNew, inUse: used, testURL: f.str("testURL"), test: result)))
    }
    router.post("/recipes/:id") { request, ctx in
        guard let id = uuid(ctx), await store.recipe(id) != nil else { return notFound() }
        var f = try await form(request)
        f.set("id", id.uuidString)
        return await saveRecipe(f, isNew: false)
    }
    router.post("/recipes/:id/delete") { _, ctx in
        if let id = uuid(ctx) { _ = await store.deleteRecipe(id) }
        return redirect("/recipes")
    }

    // ---- Activity
    router.get("/activity") { _, _ in
        let status = await engine.status()
        return html(H.page("Activity", active: "activity", status: status, refresh: true, Pages.activity(status)))
    }
    router.get("/activity/history") { request, _ in
        let page = request.uri.queryParameters["page"].flatMap { Int(String($0)) } ?? 1
        return html(H.page("Recent downloads", active: "activity", status: await engine.status(),
                           Pages.history(await store.snapshot(), page: page)))
    }
    router.get("/activity/log") { _, _ in
        html(H.page("Log", active: "activity", status: await engine.status(), refresh: true, Pages.log(await engine.recentLog())))
    }
    router.post("/activity/cancel") { _, _ in await engine.cancelCurrent(); return redirect("/activity") }

    // ---- Settings
    router.get("/settings") { _, _ in
        let status = await engine.status()
        return html(H.page("Settings", active: "settings", status: status, refresh: status.updating,
                           Pages.settings(await store.snapshot(), status)))
    }
    router.post("/settings") { request, _ in
        let f = try await form(request)
        let sec = f.str("section")
        await store.mutateSettings { s in
            switch sec {
            case "general":
                s.libraryRoot = f.str("libraryRoot").isEmpty ? s.libraryRoot : f.str("libraryRoot")
                s.autoUpdate = f.bool("autoUpdate")
                s.fillDates = f.bool("fillDates")
                s.updateIntervalHours = max(1, f.int("updateIntervalHours", default: 24))
                s.updateChannel = ["stable", "nightly", "master"].contains(f.str("updateChannel")) ? f.str("updateChannel") : "stable"
                s.cookiesBrowser = f.str("cookiesBrowser"); s.cookiesFile = f.str("cookiesFile")
                s.sleepMinSeconds = max(0, f.int("sleepMin", default: 5))
                s.sleepMaxSeconds = max(s.sleepMinSeconds, f.int("sleepMax", default: 15))
                s.globalExtraArgs = f.str("globalExtraArgs"); s.ytdlpPathOverride = f.str("ytdlpPathOverride")
            case "downloads":
                s.minFreeGB = max(0, f.int("minFreeGB", default: 5))
                s.speedLimitKBps = Self_mbToKBps(f.str("speedLimitMB"))
            case "media":
                applyMediaFields(f, &s)
            case "notifications":
                applyNotificationFields(f, &s)
            default:
                break
            }
        }
        let known = ["general", "downloads", "media", "notifications"]
        return redirect(known.contains(sec) ? "/settings#\(sec)" : "/settings")
    }
    router.post("/settings/push-test") { request, _ in
        // Tests what is typed in the form, saved or not (blank key fields use the saved keys).
        let f = try await form(request)
        var s = await store.snapshot().settings
        applyNotificationFields(f, &s)
        var out: String
        if !Push.configured(s) {
            out = "<p class=bad>\(H.esc(Push.PushError.notConfigured.localizedDescription))</p>"
        } else {
            do {
                try await Push.send(Engine.Notice(kind: .newVideos, title: "YTArr test", body: "Phone notifications are working."), settings: s)
                out = "<p class=ok>Sent. It should arrive on your phone in a moment.</p>"
            } catch { out = "<p class=bad>\(H.esc(error.localizedDescription))</p>" }
        }
        if request.uri.queryParameters["inline"] != nil { return html(out) }
        return html(H.page("Test notification", active: "settings", status: await engine.status(),
                           "<h1>Phone notification test</h1>\(out)<p><a class=\"btn\" href=\"/settings#notifications\">Back to Settings</a></p>"))
    }
    router.post("/settings/media-test") { request, _ in
        let f = try await form(request)
        var s = await store.snapshot().settings
        applyMediaFields(f, &s)
        var out = ""
        if MediaServers.jellyfinConfigured(s) {
            do {
                let libs = try await MediaServers.jellyfinLibraries(s)
                out += "<p class=ok>Jellyfin: connected. \(libs.count) libraries: \(H.esc(libs.map(\.name).joined(separator: ", ")))</p>"
            } catch { out += "<p class=bad>Jellyfin: \(H.esc(error.localizedDescription))</p>" }
        } else { out += "<p class=mut>Jellyfin: not configured.</p>" }
        if MediaServers.absConfigured(s) {
            do {
                let libs = try await MediaServers.absLibraries(s)
                out += "<p class=ok>Audiobookshelf: connected. \(libs.count) libraries: \(H.esc(libs.map(\.name).joined(separator: ", ")))</p>"
            } catch { out += "<p class=bad>Audiobookshelf: \(H.esc(error.localizedDescription))</p>" }
        } else { out += "<p class=mut>Audiobookshelf: not configured.</p>" }
        if Tunarr.configured(s) {
            do { out += "<p class=ok>Tunarr: \(H.esc(try await Tunarr.test(s)))</p>" }
            catch { out += "<p class=bad>Tunarr: \(H.esc(error.localizedDescription))</p>" }
        } else { out += "<p class=mut>Tunarr: not configured.</p>" }
        if MediaServers.sonarrConfigured(s) {
            do {
                let list = try await MediaServers.sonarrSeries(s)
                out += "<p class=ok>Sonarr: connected. \(list.count) series.</p>"
            } catch { out += "<p class=bad>Sonarr: \(H.esc(error.localizedDescription))</p>" }
        } else { out += "<p class=mut>Sonarr: not configured.</p>" }
        if request.uri.queryParameters["inline"] != nil { return html(out) }
        return html(H.page("Media servers", active: "settings", status: await engine.status(),
                           "<h1>Media servers</h1>\(out)<p><a class=\"btn\" href=\"/settings#media\">Back to Settings</a></p>"))
    }
    router.post("/downloads/pause") { request, _ in
        let m = try await form(request).int("m", default: 0)
        await engine.pauseDownloads(minutes: m > 0 ? m : nil)
        return back(request)
    }
    router.post("/downloads/resume") { request, _ in await engine.resumeDownloads(); return back(request) }
    router.post("/downloads/limit") { request, _ in
        let f = try await form(request)
        let m = f.int("m", default: 0)
        await engine.setTempLimit(kbps: Self_mbToKBps(f.str("mb")), minutes: m > 0 ? m : nil)
        return back(request)
    }
    router.post("/downloads/limit-clear") { request, _ in await engine.setTempLimit(kbps: nil, minutes: nil); return back(request) }
    router.post("/schedule/add") { request, _ in
        let f = try await form(request)
        let days = f.all("day").compactMap(Int.init).filter { (1...7).contains($0) }
        let t = f.str("time").split(separator: ":").compactMap { Int($0) }
        let action = ScheduleRule.Action(rawValue: f.str("action")) ?? .pause
        let kbps = Self_mbToKBps(f.str("mb"))
        guard !days.isEmpty, t.count >= 2, (0..<24).contains(t[0]), (0..<60).contains(t[1]), action != .limit || kbps != nil else {
            return html(H.page("Schedule", active: "settings", status: await engine.status(),
                               "<h1>Schedule</h1><p class=bad>Pick at least one day and a time (and a speed for \"Limit speed\").</p><p><a class=\"btn\" href=\"/settings#downloads\">Back</a></p>"),
                        status: .badRequest)
        }
        let rule = ScheduleRule(days: days, minute: t[0] * 60 + t[1], action: action, limitKBps: action == .limit ? kbps : nil)
        await store.mutateSettings { $0.schedule = ($0.schedule ?? []) + [rule] }
        return redirect("/settings#downloads")
    }
    router.post("/schedule/delete") { request, _ in
        let id = UUID(uuidString: try await form(request).str("id"))
        await store.mutateSettings { $0.schedule?.removeAll { $0.id == id } }
        return redirect("/settings#downloads")
    }
    // ---- Podcast feeds (open without sign-in, but only with the secret token in the link)
    @Sendable func feedSource(_ ctx: BasicRequestContext) async -> Source? {
        guard AuthState.secureEqual(ctx.parameters.get("token") ?? "", await store.feedToken()),
              let id = uuid(ctx), let s = await store.source(id), s.podcastFeed == true else { return nil }
        return s
    }
    router.get("/feeds/:token/:id/feed.xml") { request, ctx in
        guard let s = await feedSource(ctx) else { return Response(status: .notFound) }
        let items = PodcastFeed.items(records: await store.episodes(s.id, sourceName: s.name), catalog: await store.catalog(s.id, .videos))
        let base = "http://\(request.head.authority ?? "localhost")/feeds/\(ctx.parameters.get("token") ?? "")/\(s.id.uuidString)/"
        let xml = PodcastFeed.xml(title: s.name, feedLink: base + "feed.xml", mediaBase: base + "media/", items: items)
        return Response(status: .ok, headers: [.contentType: "application/rss+xml; charset=utf-8"],
                        body: ResponseBody(byteBuffer: ByteBuffer(string: xml)))
    }
    router.get("/feeds/:token/:id/media/:file") { request, ctx in
        guard let s = await feedSource(ctx), let file = ctx.parameters.get("file") else { return Response(status: .notFound) }
        let items = PodcastFeed.items(records: await store.episodes(s.id, sourceName: s.name), catalog: [], limit: 100_000)
        guard let item = items.first(where: { file == $0.id + ($0.ext.isEmpty ? "" : "." + $0.ext) || file == $0.id }) else {
            return Response(status: .notFound)
        }
        return serveFile(item.path, mime: PodcastFeed.mime(item.ext), request: request)
    }
    router.post("/settings/feed-token-reset") { _, _ in
        await store.mutateSettings { $0.feedToken = nil }
        _ = await store.feedToken()
        return redirect("/settings#podcast")
    }
    router.get("/backup") { _, _ in
        do {
            let data = try Backup.export()
            let day = ISO8601DateFormatter().string(from: Date()).prefix(10)
            return Response(status: .ok,
                            headers: [.contentType: "application/zip",
                                      .contentDisposition: "attachment; filename=\"YTArr-backup-\(day).zip\""],
                            body: ResponseBody(byteBuffer: ByteBuffer(data: data)))
        } catch {
            return html("<h1>Backup failed</h1><p class=bad>\(H.esc(error.localizedDescription))</p>", status: .internalServerError)
        }
    }
    router.post("/backup/restore") { request, _ in
        let f = try await form(request)
        let status = await engine.status()
        var msg: String
        if status.running != nil || !status.queued.isEmpty {
            msg = "<p class=bad>YTArr is busy. Wait for the current work to finish (see Activity), then try again.</p>"
        } else {
            do {
                try Backup.restore(zipPath: f.str("path"))
                msg = await store.reload() ? "<p class=ok>Restored. Sources, profiles, settings, archives and catalogs are back. The previous state was kept as state.json.before-restore.</p>"
                                           : "<p class=bad>The files were restored but couldn't be loaded. Restart YTArr.</p>"
            } catch { msg = "<p class=bad>\(H.esc(error.localizedDescription))</p>" }
        }
        return html(H.page("Restore", active: "settings", status: await engine.status(),
                           "<h1>Restore backup</h1>\(msg)<p><a class=\"btn\" href=\"/settings#backup\">Back to Settings</a></p>"))
    }
    router.post("/settings/ytdlp-update") { _, _ in await engine.updateYtDlpNow(); return redirect("/settings") }

    // ---- JSON status (handy for the menu-bar app / scripts)
    router.get("/api/status") { _, _ in
        let data = try JSONEncoder().encode(await engine.status())
        return Response(status: .ok, headers: [.contentType: "application/json"], body: ResponseBody(byteBuffer: ByteBuffer(bytes: data)))
    }
    return router
}

/// Runs the web UI until the surrounding task is cancelled.
public func runWebServer(store: Store, engine: Engine, config: WebConfig) async throws {
    let router = makeRouter(store: store, engine: engine, password: config.password, username: config.username,
                            loopbackOnly: ["127.0.0.1", "localhost", "::1"].contains(config.bind))
    let app = Application(router: router,
                          configuration: .init(address: .hostname(config.bind, port: config.port), serverName: "YTArr"))
    try await app.runService()
}
