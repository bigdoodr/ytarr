import Foundation

enum H {
    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static let css = """
    #toast{position:fixed;left:50%;bottom:28px;transform:translateX(-50%);background:rgba(30,30,30,.92);color:#fff;padding:8px 16px;border-radius:99px;font-size:13px;opacity:0;pointer-events:none;transition:opacity .2s;z-index:50}
    #toast.on{opacity:1}
    :root{color-scheme:light dark;--bg:#fff;--fg:#1d1d1f;--mut:#6e6e73;--line:#d2d2d7;--acc:#0a66ff;--card:#f5f5f7;--bad:#c62828;--ok:#2e7d32}
    @media(prefers-color-scheme:dark){:root{--bg:#1c1c1e;--fg:#f5f5f7;--mut:#98989d;--line:#3a3a3c;--acc:#4c9aff;--card:#2c2c2e;--bad:#ef5350;--ok:#66bb6a}}
    *{box-sizing:border-box}body{margin:0;font:15px/1.45 -apple-system,system-ui,sans-serif;background:var(--bg);color:var(--fg)}
    header{display:flex;gap:18px;align-items:center;padding:12px 24px;border-bottom:1px solid var(--line);background:var(--card);flex-wrap:wrap}
    header b{font-size:17px}header a{color:var(--fg);text-decoration:none;padding:4px 2px}header a.on{color:var(--acc);border-bottom:2px solid var(--acc)}
    header .r{margin-left:auto;color:var(--mut);font-size:13px}
    main{max-width:1100px;margin:0 auto;padding:20px 24px}
    h1{font-size:22px;margin:0 0 14px}h2{font-size:17px;margin:26px 0 8px}
    table{width:100%;border-collapse:collapse}th,td{text-align:left;padding:8px 10px;border-bottom:1px solid var(--line);vertical-align:top}
    th{color:var(--mut);font-weight:600;font-size:13px}
    a{color:var(--acc)}.mut{color:var(--mut)}.bad{color:var(--bad)}.ok{color:var(--ok)}
    .btn,button{font:inherit;padding:6px 14px;border-radius:8px;border:1px solid var(--line);background:var(--card);color:var(--fg);cursor:pointer;text-decoration:none;display:inline-block}
    .btn.p,button.p{background:var(--acc);border-color:var(--acc);color:#fff}button.d{color:var(--bad)}
    form.f{display:grid;grid-template-columns:200px 1fr;gap:10px 14px;max-width:820px;align-items:center}
    form.f label{color:var(--mut)}input[type=text],input[type=number],input[type=password],select,textarea{font:inherit;width:100%;padding:6px 8px;border-radius:8px;border:1px solid var(--line);background:var(--bg);color:var(--fg)}
    form.f .full{grid-column:1/-1}.row{display:flex;gap:8px;align-items:center;flex-wrap:wrap}
    pre{background:var(--card);padding:12px;border-radius:8px;overflow:auto;font-size:12.5px;max-height:420px}
    .pill{display:inline-block;padding:1px 8px;border-radius:99px;background:var(--card);border:1px solid var(--line);font-size:12px}
    small{color:var(--mut)}
    .signout{display:inline;margin:0}.signout button{padding:2px 10px;font-size:13px}
    .login{max-width:340px;margin:12vh auto;padding:0 20px}.login h1{text-align:center;margin-bottom:18px}
    .login form{display:grid;gap:12px}.login input[type=text],.login input[type=password]{padding:10px}
    .dl{display:grid;gap:10px;background:var(--card);border:1px solid var(--line);border-radius:10px;padding:12px 14px;margin-bottom:8px}
    .dl form{display:flex;gap:8px;align-items:center;flex-wrap:wrap;margin:0}.dl select,.dl input[type=text]{width:auto}.dl input[type=text]{width:90px}
    .dl .line{display:flex;gap:18px;align-items:center;flex-wrap:wrap}
    .pg{margin:8px 0;color:var(--mut);font-size:13px}.pg b{color:var(--fg)}.pg a{margin:0 2px}
    .slayout{display:flex;gap:28px;align-items:flex-start}
    .snav{display:flex;flex-direction:column;min-width:170px;position:sticky;top:12px}
    .snav a{padding:8px 12px;border-radius:6px;text-decoration:none;color:inherit}
    .snav a:hover{background:rgba(128,128,128,.15)}
    .snav a.on{background:rgba(128,128,128,.25);font-weight:600}
    .spane{display:none;flex:1;min-width:0}.spane.on{display:block}
    .scontent{flex:1;min-width:0}.scontent h2:first-child,.spane h2:first-child{margin-top:0}
    @media(max-width:700px){.slayout{flex-direction:column;gap:10px}.snav{flex-direction:row;flex-wrap:wrap;position:static}}
    .dlbar{position:relative;display:flex;gap:6px;align-items:center}
    .dlbar>form{margin:0}.dlbar button{padding:2px 10px;font-size:13px}
    .dlbar details>summary{list-style:none;cursor:pointer;padding:2px 10px;border-radius:8px;border:1px solid var(--line);background:var(--bg);font-size:13px;white-space:nowrap}
    .dlbar details>summary::-webkit-details-marker{display:none}
    .dlbar .st{font-weight:600}.dlbar .st.paused{color:var(--bad)}.dlbar .st.lim{color:var(--acc)}
    .dlpop{position:absolute;top:calc(100% + 6px);left:0;z-index:40;width:max-content;max-width:92vw;box-shadow:0 8px 24px rgba(0,0,0,.18);background:var(--bg)}
    .qt td:first-child{width:28px;color:var(--mut)}
    """

    /// Set when a password is configured, so every page offers Sign out.
    nonisolated(unsafe) static var showSignOut = false

    static func page(_ title: String, active: String, status: Engine.Status, refresh: Bool = false, _ body: String) -> String {
        func nav(_ id: String, _ label: String, _ href: String) -> String {
            "<a href=\"\(href)\"\(active == id ? " class=\"on\"" : "")>\(label)</a>"
        }
        let state: String
        if status.updating { state = "Updating yt-dlp..." }
        else if let p = status.pausedUntil { state = "Paused until \(date(p)) (YouTube rate limit)" }
        else if let r = status.running { state = "Running: \(esc(r))" }
        else { state = "Idle" }
        let ver = "YTArr \(esc(AppInfo.version)) &middot; " + (status.ytdlpVersion.map { "yt-dlp \(esc($0))" } ?? "yt-dlp not installed")
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(esc(title)) - YTArr</title><style>\(css)</style></head><body>
        <header><b>YTArr</b>\(nav("sources", "Sources", "/"))\(nav("profiles", "Profiles", "/profiles"))\(nav("recipes", "Recipes", "/recipes"))\(nav("activity", "Activity", "/activity"))\(nav("settings", "Settings", "/settings"))
        \(downloadsBar(status))
        <span class="r">\(state) &middot; \(ver)\(showSignOut ? " &middot; <form class=\"signout\" method=\"post\" action=\"/logout\"><button>Sign out</button></form>" : "")</span></header><main>\(body)</main><div id=\"toast\"></div><script>function ytToast(m){var t=document.getElementById(\"toast\");t.textContent=m;t.className=\"on\";clearTimeout(window.__tt);window.__tt=setTimeout(function(){t.className=\"\"},1800)}function ytTest(b,id){var o=document.getElementById(id);if(!window.fetch||!o)return true;o.innerHTML='<p class=mut>Testing...</p>';b.disabled=true;fetch(b.formAction+'?inline=1',{method:'POST',credentials:'same-origin',body:new URLSearchParams(new FormData(b.form))}).then(function(r){return r.text()}).then(function(t){o.innerHTML=t}).catch(function(e){o.innerHTML='<p class=bad>Test failed: '+e+'</p>'}).then(function(){b.disabled=false});return false}\(refresh ? autoRefresh : "")</script></body></html>
        """
    }

    /// Reloads every 5 s, but not while something is being typed or the Downloads menu is open.
    private static let autoRefresh = "setInterval(function(){var a=document.activeElement;if(a&&/^(INPUT|SELECT|TEXTAREA)$/.test(a.tagName))return;if(document.querySelector('details[open]'))return;location.reload()},5000);"

    /// Download controls in the top bar on every page (like SABnzbd): one-click pause or resume, plus a
    /// menu with timed pause and a temporary speed limit. The forms post back to the page they came from.
    static func downloadsBar(_ status: Engine.Status) -> String {
        let label: String
        if status.downloadsPaused { label = "<span class=\"st paused\">Paused</span>" }
        else if !status.downloadsNote.isEmpty { label = "<span class=\"st lim\">\(esc(status.downloadsNote))</span>" }
        else { label = "<span class=\"st\">Full speed</span>" }
        let quick = status.downloadsPaused
            ? "<form method=\"post\" action=\"/downloads/resume\"><button class=\"p\" title=\"Resume downloads\">Resume</button></form>"
            : "<form method=\"post\" action=\"/downloads/pause\"><input type=\"hidden\" name=\"m\" value=\"0\"><button title=\"Pause downloads until you resume\">Pause</button></form>"
        return """
        <div class="dlbar">\(quick)
        <details><summary>Downloads: \(label) &#9662;</summary>
        <div class="dl dlpop">
        <div>\(status.downloadsNote.isEmpty ? "Downloads are allowed at full speed." : "<b>" + esc(status.downloadsNote) + "</b>")</div>
        <div class="line">
        <form method="post" action="/downloads/pause">
        <select name="m"><option value="15">15 minutes</option><option value="60">1 hour</option><option value="180">3 hours</option><option value="360">6 hours</option><option value="0">Until I resume</option></select>
        <button>Pause downloads</button></form>
        \(status.downloadsPaused ? "<form method=\"post\" action=\"/downloads/resume\"><button class=\"p\">Resume</button></form>" : "")</div>
        <div class="line">
        <form method="post" action="/downloads/limit">
        <span>Limit to</span><input type="text" name="mb" placeholder="MB/s">
        <span>for</span><select name="m"><option value="30">30 minutes</option><option value="60">1 hour</option><option value="180">3 hours</option><option value="0">until cleared</option></select>
        <button>Set limit</button></form>
        \(status.tempLimited ? "<form method=\"post\" action=\"/downloads/limit-clear\"><button>Clear limit</button></form>" : "")</div>
        <small>Pausing stops the current download (it picks up where it left off) and holds the queue; listing and Monitor-only checks keep running. The standing limit and schedule are in <a href="/settings#downloads">Settings, Downloads</a>.</small>
        </div></details></div>
        """
    }

    /// A left-hand list of sub-pages beside the page body, as on Settings. Each item is (id, label, href).
    static func subnav(_ items: [(String, String, String)], active: String, _ body: String) -> String {
        let links = items.map { "<a href=\"\($0.2)\"\($0.0 == active ? " class=\"on\"" : "")>\(esc($0.1))</a>" }.joined()
        return "<div class=\"slayout\"><nav class=\"snav\">\(links)</nav><div class=\"scontent\">\(body)</div></div>"
    }

    static func loginPage(error: String?, next: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Sign in - YTArr</title><style>\(css)</style></head><body>
        <div class="login"><h1>YTArr</h1>
        \(error.map { "<p class=\"bad\">\(esc($0))</p>" } ?? "")
        <form method="post" action="/login">
        <input type="hidden" name="next" value="\(esc(next))">
        <input type="text" name="username" placeholder="Username" autocomplete="username" autocapitalize="none" autocorrect="off" autofocus required>
        <input type="password" name="password" placeholder="Password" autocomplete="current-password" required>
        <label class="row"><input type="checkbox" name="remember" checked> Remember me</label>
        <button class="p">Sign in</button>
        </form></div></body></html>
        """
    }

    static let df: DateFormatter = { let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short; return f }()
    static func date(_ d: Date?) -> String { d.map { df.string(from: $0) } ?? "never" }

    static func input(_ label: String, _ name: String, _ value: String, hint: String = "", type: String = "text") -> String {
        "<label>\(label)</label><div><input type=\"\(type)\" name=\"\(name)\" value=\"\(esc(value))\">\(hint.isEmpty ? "" : "<small>\(hint)</small>")</div>"
    }
    static func check(_ label: String, _ name: String, _ on: Bool) -> String {
        "<label>\(label)</label><div><input type=\"checkbox\" name=\"\(name)\"\(on ? " checked" : "")></div>"
    }
    static func select(_ label: String, _ name: String, _ options: [(String, String)], selected: String) -> String {
        let opts = options.map { "<option value=\"\(esc($0.0))\"\($0.0 == selected ? " selected" : "")>\(esc($0.1))</option>" }.joined()
        return "<label>\(label)</label><div><select name=\"\(name)\">\(opts)</select></div>"
    }
}

/// Parses application/x-www-form-urlencoded bodies.
struct Form {
    private var values: [String: String] = [:]
    private var multi: [String: [String]] = [:]
    init(_ body: String) {
        for pair in body.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let k = kv.first else { continue }
            func dec(_ s: Substring) -> String {
                s.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(s)
            }
            let v = kv.count > 1 ? dec(kv[1]) : ""
            values[dec(k)] = v
            multi[dec(k), default: []].append(v)
        }
    }
    /// Every value submitted under this name (e.g. a list of checked boxes).
    func all(_ k: String) -> [String] { multi[k] ?? [] }
    /// The value exactly as submitted (passwords must not be trimmed).
    func raw(_ k: String) -> String { values[k] ?? "" }
    func str(_ k: String) -> String { (values[k] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    func bool(_ k: String) -> Bool { values[k] != nil }
    func int(_ k: String, default d: Int) -> Int { Int(str(k)) ?? d }
    mutating func set(_ k: String, _ v: String) { values[k] = v; multi[k] = [v] }
}
