import Foundation

enum Pages {
    // MARK: Sources
    static func sources(_ st: Store.State, _ status: Engine.Status, feedBase: String? = nil) -> String {
        let rows = st.sources.map { s -> String in
            let p = s.usesRecipe ? "Site recipe: " + (st.recipes?.first { $0.id == s.recipeID }?.name ?? "(missing)")
                : st.profiles.first { $0.id == s.profileID }?.name ?? "(missing)"
            let bad = s.lastStatus.hasPrefix("Error") || s.lastStatus.hasPrefix("Blocked")
            let running = status.running == s.name
            var feed = ""
            if s.podcastFeed == true, let base = feedBase {
                let u = base + s.id.uuidString + "/feed.xml"
                feed = "<br><small>Podcast feed: <a href=\"" + H.esc(u) + "\" data-u=\"" + H.esc(u)
                    + "\" onclick=\"var u=this.dataset.u;if(navigator.clipboard&&navigator.clipboard.writeText){navigator.clipboard.writeText(u).then(function(){ytToast('Feed link copied')},function(){prompt('Copy this feed link',u)})}else{prompt('Copy this feed link',u)}return false\">copy link</a></small>"
            }
            return """
            <tr><td><a href="/sources/\(s.id)">\(H.esc(s.name))</a><br><small>\(H.esc(s.url))</small>\(feed)</td>
            <td>\(H.esc(p))</td><td>\(s.enabled ? "every \(s.intervalMinutes) min" : "<span class=mut>paused</span>")</td>
            <td>\(H.date(s.lastChecked))<br><small>next: \(s.enabled ? H.date(s.nextCheck) : "-")</small></td>
            <td class="\(bad ? "bad" : "")">\(running ? "<b>\(H.esc(status.progress))</b>" : H.esc(s.lastStatus))</td>
            <td><div class="row"><a class="btn" href="/sources/\(s.id)/browse">Browse</a><form method="post" action="/sources/\(s.id)/check"><button>Check now</button></form></div></td></tr>
            """
        }.joined()
        return """
        <div class="row"><h1 style="margin:0">Sources</h1><span style="flex:1"></span>
        <form method="post" action="/check-all"><button>Check all</button></form>
        <a class="btn p" href="/sources/new">Add source</a></div>
        \(st.sources.isEmpty ? "<p class=mut>No sources yet. Add a YouTube channel or playlist to start monitoring it.</p>" :
        "<table><tr><th>Source</th><th>Profile</th><th>Schedule</th><th>Last / next check</th><th>Status</th><th></th></tr>\(rows)</table>")
        """
    }

    // MARK: Browse (Sonarr-style picker)
    static func browse(_ src: Source, videos: [CatalogEntry], playlists: [CatalogEntry], busy: Bool, progress: String,
                       showIgnored: Bool = false) -> String {
        let id = src.id
        let isChannel = src.kind == .channel
        let plScanForm = !isChannel ? "" : "<form method=\"post\" action=\"/sources/\(id)/scan-playlists\" data-busy=\"Scanning...\"><button id=\"plbtn\"" + (busy ? " disabled" : "") + ">Scan playlists</button></form>"
        let busyNote = "<p id=\"scanline\" class=\"scanline\"" + (busy ? "" : " hidden") + "><span class=\"dot\"></span> <b id=\"scantext\">" + H.esc(progress.isEmpty ? "Working..." : progress) + "</b></p>"

        let plSection: String
        if !isChannel {
            plSection = ""
        } else if playlists.isEmpty {
            plSection = "<h2>Playlists</h2><p class=mut>No playlists scanned yet. Use \"Scan playlists\" above.</p>"
        } else {
            var rows = ""
            let sorted = playlists.enumerated().sorted { x, y in
                let dx = x.element.date ?? "", dy = y.element.date ?? ""
                return dx != dy ? dx > dy : x.offset < y.offset
            }.map(\.element)
            for pl in sorted {
                let upd = pl.date ?? ""
                rows += "<tr data-t=\"" + H.esc(pl.title.lowercased()) + "\"><td><input type=\"checkbox\" name=\"pl\" value=\"" + H.esc(pl.id)
                    + "\"></td><td>" + H.esc(pl.title) + "<br><small>" + H.esc(pl.url) + "</small></td><td>" + H.esc(upd) + "</td></tr>"
            }
            plSection = """
            <h2>Playlists (\(playlists.count))</h2>
            <form method="post" action="/sources/\(id)/playlists/add">
            \(pagerControls("pls", submit: "Add selected as sources"))
            <table id="pls"><tr><th></th><th>Playlist</th><th>Last updated</th></tr>\(rows)</table>
            <div class="pg pg-pls"></div>
            <p><small>"Last updated" fills in slowly in the background. Each is added as "Index only", so nothing downloads until you pick videos. It uses this source's profile.</small></p>
            </form>
            """
        }

        // Newest first by date (undated last); the order the listing came in breaks ties.
        func byDate(_ l: [CatalogEntry]) -> [CatalogEntry] {
            l.enumerated().sorted { x, y in
                let dx = x.element.date ?? "", dy = y.element.date ?? ""
                return dx != dy ? dx > dy : x.offset < y.offset
            }.map(\.element)
        }
        func dateCell(_ v: CatalogEntry) -> String {
            guard let d = v.date, !d.isEmpty else { return "" }
            return v.dateApprox == true ? "~" + d : d
        }
        func table(_ tid: String, _ title: String, _ list: [CatalogEntry], empty: String, submit: String,
                   action: String? = nil, extra: String = "", below: String = "") -> String {
            if list.isEmpty { return "<h2>\(title)</h2><p class=mut>\(empty)</p>" }
            let have = list.filter(\.downloaded).count
            let fresh = list.filter { $0.isNew == true }.count
            let rows = byDate(list).map { v in
                """
                <tr data-t="\(H.esc(v.title.lowercased()))"><td><input type="checkbox" name="v" value="\(H.esc(v.id))"></td>\
                <td>\(H.esc(v.title))</td><td>\(H.esc(v.duration))</td><td>\(dateCell(v))</td>\
                <td>\(v.downloaded ? "<span class=\"pill ok\">downloaded</span>" : v.unavailable.map { "<span class=\"pill\">" + H.esc($0) + "</span>" } ?? (v.isNew == true ? "<span class=\"pill\">new</span>" : ""))</td></tr>
                """
            }.joined()
            let seen = fresh > 0 && tid == "vids" ? "<form method=\"post\" action=\"/sources/\(id)/seen\" style=\"margin-bottom:8px\"><button>Mark all as seen</button></form>" : ""
            return """
            <h2>\(title) (\(list.count), \(have) downloaded\(fresh > 0 ? ", \(fresh) new" : ""))</h2>
            \(seen)
            <form method="post" action="\(action ?? "/sources/\(id)/download")">
            \(pagerControls(tid, submit: submit, extra: extra, below: below))
            <table id="\(tid)"><tr><th></th><th>Title</th><th>Length</th><th>Date</th><th></th></tr>\(rows)</table>
            <div class="pg pg-\(tid)"></div>
            </form>
            """
        }
        let ignoreBtn = "<button formaction=\"/sources/\(id)/ignore\" title=\"Hide these and never download them automatically\">Ignore selected</button>"
        func backlogBtn(_ sec: String) -> String {
            "<button formaction=\"/sources/\(id)/download-all/\(sec)\" title=\"Queue every video here that isn't downloaded or ignored (up to 500 per click)\" onclick=\"return confirm('Download everything here that is not downloaded yet (up to 500 at a time, newest first)?')\">Download backlog</button>"
        }
        let live = videos.filter { $0.ignored != true }
        let vids = live.filter { $0.section == nil }
        let shorts = live.filter { $0.section == "short" }
        let streams = live.filter { $0.section == "live" }
        let hidden = videos.filter { $0.ignored == true }
        var panes: [(key: String, label: String, html: String)] = []
        panes.append(("vids", "Videos (\(vids.count))", table("vids", "Videos", vids, empty: "No videos listed yet. Use \"Scan videos\" above; nothing is downloaded by scanning.",
                                                              submit: "Download selected", extra: ignoreBtn, below: backlogBtn("video"))))
        var tables = vids.isEmpty ? [] : ["vids"]
        if isChannel && (!src.skipShorts || !shorts.isEmpty) {
            panes.append(("shorts", "Shorts (\(shorts.count))", table("shorts", "Shorts", shorts, empty: "No Shorts listed yet. Use \"Scan videos\" above.",
                                                                      submit: "Download selected", extra: ignoreBtn, below: backlogBtn("short"))))
            if !shorts.isEmpty { tables.append("shorts") }
        }
        if isChannel && (!src.skipLive || !streams.isEmpty) {
            panes.append(("live", "Live (\(streams.count))", table("live", "Live", streams, empty: "No past live streams listed yet. Use \"Scan videos\" above.",
                                                                   submit: "Download selected", extra: ignoreBtn, below: backlogBtn("live"))))
            if !streams.isEmpty { tables.append("live") }
        }
        if isChannel { panes.append(("pls", "Playlists (\(playlists.count))", plSection)) }
        if !hidden.isEmpty {
            panes.append(("ign", "Ignored (\(hidden.count))", table("ign", "Ignored", hidden, empty: "Nothing is ignored.", submit: "Restore selected",
                                                                     action: "/sources/\(id)/unignore")
                + "<p><small>Restoring only un-hides a video; it stays marked as had, so download it from its tab if you want it.</small></p>"))
            tables.append("ign")
        }
        var tabBar = "<div class=\"tabs\">"
        var paneHTML = ""
        for p in panes {
            tabBar += "<a href=\"#" + p.key + "\" data-tab=\"" + p.key + "\">" + p.label + "</a>"
            paneHTML += "<div class=\"pane\" id=\"pane-" + p.key + "\">" + p.html + "</div>"
        }
        tabBar += "</div>"
        let vidSection: String = tabBar + paneHTML
        var script = playlists.isEmpty || !isChannel ? "" : "initPager('pls');"
        for t in tables { script += "initPager('" + t + "');" }

        return """
        <div class="row"><h1 style="margin:0">\(H.esc(src.name))</h1><span style="flex:1"></span>
        <a class="btn" href="/sources/\(id)">Settings</a>
        <form method="post" action="/sources/\(id)/scan" data-busy="Scanning..."><button id="scanbtn"\(busy ? " disabled" : "")>\(busy ? "Scanning..." : "Scan videos")</button></form>
        \(plScanForm)
        \(isChannel ? "<form method=\"post\" action=\"/sources/\(id)/cover\"><button>Refresh channel cover</button></form>" : "")
        \(src.sonarrSeriesID != nil ? "<a class=\"btn\" href=\"/sources/\(id)/sonarr\">Match to Sonarr</a>" : "")
        \(src.usesRecipe ? "<form method=\"post\" action=\"/sources/\(id)/older\" class=\"row\" data-busy=\"Looking...\"><button title=\"Walks the recipe's older pages and lists what it finds here. Nothing downloads until you pick episodes.\">Find older episodes</button><input type=\"number\" name=\"steps\" value=\"12\" min=\"1\" max=\"240\" style=\"width:80px\"><small>pages or months back</small></form>" : "")</div>
        <p class="mut">Browse what's available and choose what to download. Scanning only lists titles; it never downloads.</p>
        \(tunarrLine(src))
        \(busyNote)
        <style>.tabs{display:flex;gap:6px;flex-wrap:wrap;margin:14px 0;border-bottom:1px solid #8884}.tabs a{padding:8px 14px;border-radius:8px 8px 0 0;text-decoration:none;color:inherit;opacity:.65}.tabs a.on{opacity:1;font-weight:600;border-bottom:3px solid currentColor}.pane{display:none}.pane.on{display:block}.pane>h2{display:none}.scanline{margin:8px 0;padding:8px 12px;border-radius:8px;background:#8881}.dot{display:inline-block;width:9px;height:9px;border-radius:50%;background:#e8a317;animation:yp 1s infinite}.tabs a.act::after{content:'';display:inline-block;width:7px;height:7px;margin-left:6px;border-radius:50%;background:#e8a317;animation:yp 1s infinite}@keyframes yp{50%{opacity:.25}}</style>
        \(vidSection)
        <script>\(pagerScript)\(script)
        (function(){var SID="\(id)",TK='ytarr.'+SID+'.tab';
        var ids=[].map.call(document.querySelectorAll('.tabs a'),function(a){return a.dataset.tab});
        function show(){var k=location.hash.slice(1);
        if(ids.indexOf(k)<0){try{k=sessionStorage.getItem(TK)}catch(e){k=null}}
        if(ids.indexOf(k)<0)k=ids[0];
        try{sessionStorage.setItem(TK,k)}catch(e){}
        ids.forEach(function(i){document.getElementById('pane-'+i).classList.toggle('on',i==k);document.querySelector('.tabs a[data-tab='+i+']').classList.toggle('on',i==k)})}
        window.addEventListener('hashchange',show);show();
        document.querySelectorAll('form[data-busy]').forEach(function(f){f.addEventListener('submit',function(){var b=f.querySelector('button');b.textContent=f.dataset.busy;setTimeout(function(){b.disabled=true},0)})});
        var wasBusy=\(busy ? "true" : "false");
        function paint(d){
          var line=document.getElementById('scanline');line.hidden=!d.busy;
          var p=(d.progress||'').toLowerCase(),t=d.busy?(p.indexOf('short')>=0?'shorts':p.indexOf('live')>=0||p.indexOf('stream')>=0?'live':p.indexOf('playlist')>=0?'pls':p.indexOf('scan')>=0||p.indexOf('index')>=0?'vids':''):'';
          document.getElementById('scantext').textContent=d.progress||(d.busy?'Queued...':'');
          document.querySelectorAll('.tabs a').forEach(function(a){a.classList.toggle('act',a.dataset.tab==t)});
          var b=document.getElementById('scanbtn');if(b){b.disabled=d.busy;b.textContent=d.busy?(t=='shorts'?'Scanning Shorts...':t=='live'?'Scanning Live...':t=='pls'?'Scanning...':'Scanning...'):'Scan videos'}
          var q=document.getElementById('plbtn');if(q)q.disabled=d.busy;
        }
        function poll(){fetch('/sources/'+SID+'/browse-status',{cache:'no-store'}).then(function(r){return r.json()}).then(function(d){
          paint(d);
          if(wasBusy&&!d.busy){location.reload();return}
          wasBusy=d.busy;setTimeout(poll,d.busy?2000:4000)}).catch(function(){setTimeout(poll,5000)})}
        setTimeout(poll,1500)})();</script>
        """
    }

    /// How the source's Tunarr playlist is doing, with a button to send it now.
    private static func tunarrLine(_ src: Source) -> String {
        guard src.sendsToTunarr else { return "" }
        let s = src.tunarrStatus ?? "not sent yet"
        return """
        <div class="row"><span class="\(s.hasPrefix("Error") ? "bad" : "mut")">Tunarr: \(H.esc(s))</span>
        <form method="post" action="/sources/\(src.id)/tunarr" data-busy="Sending..."><button title="Updates the playlist from the list below. It doesn't contact YouTube.">Send to Tunarr</button></form></div>
        """
    }

    /// Filter box, selection helpers and a submit button for a paged table (`id` = table id).
    private static func pagerControls(_ id: String, submit: String, extra: String = "", below: String = "") -> String {
        """
        <div class="row" style="margin-bottom:6px">
        <input type="text" placeholder="Filter by title" oninput="pagers.\(id).filter(this.value)" style="max-width:320px">
        <button type="button" onclick="pagers.\(id).selectPage(true)">Select page</button>
        <button type="button" onclick="pagers.\(id).selectAll()">Select all matching</button>
        <button type="button" onclick="pagers.\(id).clear()">Clear</button>
        <button class="p">\(submit)</button>\(extra)</div>
        \(below.isEmpty ? "" : "<div style=\"margin:0 0 8px\">" + below + "</div>")
        <div class="pg pg-\(id)"></div>
        """
    }

    /// Client-side paging so ticked boxes survive page changes and the filter covers every row.
    /// Rows are `tr[data-t]` (lowercased title); each table's page size is remembered in localStorage.
    private static let pagerScript = """
    var pagers={};
    function initPager(id){
      var rows=[].slice.call(document.querySelectorAll('#'+id+' tr[data-t]'));
      var key='ytarr.'+id+'.size';
      var pk='ytarr.'+location.pathname+'.'+id+'.page',st0=0;try{st0=parseInt(sessionStorage.getItem(pk))||0}catch(e){}
      var st={size:parseInt(localStorage.getItem(key))||25,page:st0,q:'',m:rows};
      function checked(r){return r.querySelector('input').checked}
      function render(){
        st.m=rows.filter(function(r){return r.dataset.t.indexOf(st.q)>=0});
        var pages=Math.max(1,Math.ceil(st.m.length/st.size));
        st.page=Math.min(Math.max(st.page,0),pages-1);
        var a=st.page*st.size,b=Math.min(a+st.size,st.m.length);
        var on=new Set(st.m.slice(a,b));
        rows.forEach(function(r){r.style.display=on.has(r)?'':'none'});
        var sizes=[10,25,50,100].map(function(n){return n==st.size?'<b>'+n+'</b>':'<a href="#" data-n="'+n+'">'+n+'</a>'}).join(' | ');
        var h='Showing '+(st.m.length?a+1:0)+'&ndash;'+b+' of '+st.m.length+(st.m.length<rows.length?' (filtered from '+rows.length+')':'');
        h+=' &middot; View '+sizes;
        h+=' &middot; <a href="#" data-go="first">First</a> <a href="#" data-go="prev">Prev</a> Page '+(st.page+1)+' of '+pages+' <a href="#" data-go="next">Next</a> <a href="#" data-go="last">Last</a>';
        h+=' &middot; <b>'+rows.filter(checked).length+'</b> selected';
        document.querySelectorAll('.pg-'+id).forEach(function(el){el.innerHTML=h});
        try{sessionStorage.setItem(pk,st.page)}catch(e){}
      }
      document.addEventListener('click',function(e){
        var el=e.target.closest('.pg-'+id+' a');
        if(!el)return;
        e.preventDefault();
        if(el.dataset.n){st.size=parseInt(el.dataset.n);localStorage.setItem(key,st.size);st.page=0}
        var go=el.dataset.go,pages=Math.max(1,Math.ceil(st.m.length/st.size));
        if(go=='first')st.page=0;else if(go=='prev')st.page--;else if(go=='next')st.page++;else if(go=='last')st.page=pages-1;
        render();
      });
      document.getElementById(id).addEventListener('change',render);
      pagers[id]={
        filter:function(q){st.q=q.toLowerCase();st.page=0;render()},
        selectPage:function(on){rows.forEach(function(r){if(r.style.display!=='none')r.querySelector('input').checked=on});render()},
        selectAll:function(){st.m.forEach(function(r){r.querySelector('input').checked=true});render()},
        clear:function(){rows.forEach(function(r){r.querySelector('input').checked=false});render()}
      };
      render();
    }
    """

    /// What the source form needs to draw a media-server library picker.
    struct MediaChoices {
        var configured = false
        var libraries: [MediaLibrary] = []
        var error: String?
    }

    /// Library picker for one media server. Always submits a value (hidden when the list can't be shown),
    /// so saving the form never wipes a library that was chosen earlier.
    private static func mediaField(_ label: String, _ name: String, _ server: String, current: String?, _ c: MediaChoices,
                                   none: String? = nil) -> String {
        let cur = current ?? ""
        let keep = "<input type=\"hidden\" name=\"\(name)\" value=\"\(H.esc(cur))\">"
        if !c.configured {
            return "<label>\(label)</label><div>\(keep)<small>Not connected. Add \(server) under Settings to pick a library.</small></div>"
        }
        if let e = c.error {
            return "<label>\(label)</label><div>\(keep)<small class=\"bad\">Couldn't load \(server) libraries: \(H.esc(e))</small></div>"
        }
        var opts = [("", none ?? "Don't notify \(server)")] + c.libraries.map { ($0.id, $0.kind.isEmpty ? $0.name : "\($0.name) (\($0.kind))") }
        if !cur.isEmpty && !c.libraries.contains(where: { $0.id == cur }) { opts.append((cur, "(no longer on \(server)) \(cur)")) }
        return H.select(label, name, opts, selected: cur)
    }

    static func sourceForm(_ st: Store.State, _ s: Source?, isNew: Bool,
                           jellyfin: MediaChoices, audiobookshelf: MediaChoices, sonarr: MediaChoices = MediaChoices(),
                           feedURL: String? = nil) -> String {
        let src = s ?? Source(name: "", url: "", profileID: st.profiles.first?.id ?? UUID())
        let profiles = st.profiles.map { ($0.id.uuidString, $0.name) }
        let intervals = [(30, "30 minutes"), (60, "1 hour"), (180, "3 hours"), (360, "6 hours"), (720, "12 hours"), (1440, "Daily")]
        let ivOpts = intervals.map { (String($0.0), $0.1) }
        let action = isNew ? "/sources" : "/sources/\(src.id)"
        return """
        <h1>\(isNew ? "Add source" : H.esc(src.name))</h1>
        \(isNew ? "" : "<p><a class=\"btn\" href=\"/sources/\(src.id)/browse\">Browse videos &amp; playlists</a></p>")
        <form class="f" method="post" action="\(action)">
        \(H.input("Name", "name", src.name, hint: "A label for this source"))
        \(H.input("URL", "url", src.url, hint: "Channel (youtube.com/@name), playlist, an archive.org search link (archive.org/search?query=...), or any site yt-dlp supports. With a site recipe: the page the recipe reads ({url}), or blank if the recipe has its own."))
        \(H.select("Find episodes with", "recipe", [("", "yt-dlp")] + (st.recipes ?? []).map { ($0.id.uuidString, "Site recipe: " + $0.name) }, selected: src.recipeID?.uuidString ?? ""))
        \(H.select("Profile", "profile", profiles, selected: src.profileID.uuidString))
        \(H.input("Folder", "destination", src.destination, hint: "Where this source's files go. Blank = library root / profile name. Use a full path (or ~/...) to put them anywhere, e.g. a Jellyfin or Audiobookshelf library folder; the profile's file name template adds subfolders inside it."))
        \(mediaField("Jellyfin library", "jellyfinLibrary", "Jellyfin", current: src.jellyfinLibraryID, jellyfin))
        \(mediaField("Audiobookshelf library", "absLibrary", "Audiobookshelf", current: src.absLibraryID, audiobookshelf))
        \(mediaField("Sonarr series", "sonarrSeries", "Sonarr", current: src.sonarrSeriesID.map(String.init), sonarr, none: "None (don't match to Sonarr)"))
        \(H.input("Show name for Sonarr", "sonarrShowName", src.sonarrShowName ?? "", hint: "Used in renamed files: Show - S01E02 - Title. Blank = the series title in Sonarr."))
        \(H.check("Rename and import after each download", "sonarrAuto", src.sonarrAuto ?? false))
        \(H.input("Tunarr playlist", "tunarrPlaylist", src.tunarrPlaylist ?? "", hint: Tunarr.configured(st.settings)
            ? "A name for a new playlist in Tunarr. Its channels can then stream this source's videos from YouTube, with nothing downloaded. Works best with Monitor only. Blank = don't send."
            : "Not connected. Add Tunarr's address under Settings, Media servers, to use this."))
        \(H.select("Order in Tunarr", "tunarrOrder", TunarrOrder.allCases.map { ($0.rawValue, $0.label) }, selected: (src.tunarrOrder ?? .oldest).rawValue))
        \(H.input("Only send titles matching", "tunarrTitle", src.tunarrTitle ?? "", hint: "Optional regex, case-insensitive, for the Tunarr playlist only"))
        \(H.check("Monitor only (no auto-download)", "monitorOnly", src.monitorOnly ?? false))
        \(H.check("Serve a podcast feed", "podcastFeed", src.podcastFeed ?? false))
        \(feedURL.map { "<label>Feed link</label><div><input type=\"text\" readonly value=\"" + H.esc($0) + "\" onclick=\"this.select()\"><small>Add this in a podcast app. Anyone with the link can listen, so keep it private. Other devices need network access turned on in the menu bar Settings.</small></div>" } ?? "")
        \(H.select("Check every", "interval", ivOpts, selected: String(src.intervalMinutes)))
        \(H.select("First check", "backfill", [("nothing", "Index only - download nothing, I'll pick videos"), ("fromNow", "Only new videos from now on"), ("latest", "Newest N videos, then new ones"), ("all", "Everything")], selected: src.backfillMode.rawValue))
        \(H.input("N (for 'Newest N')", "count", String(src.backfillCount), type: "number"))
        \(H.input("Max downloads per check", "maxPerCheck", src.maxPerCheck.map(String.init) ?? "", hint: "Blank = no limit. A cap keeps a big backlog from hammering YouTube: the rest follows on later checks (each check then looks through the whole channel, not only the newest videos).", type: "number"))
        \(H.input("Keep only the newest N videos", "keepLast", src.keepLast.map(String.init) ?? "", hint: "Blank = keep everything. After each download, older videos from this source (and their .nfo, thumbnail and subtitle files) are moved to the Trash. They stay in the download archive, so they are not downloaded again. Changing this does not delete anything until the next download.", type: "number"))
        \(H.check("Save channel picture as cover.jpg", "channelCover", src.saveChannelCover ?? false))
        \(H.check("Skip Shorts", "skipShorts", src.skipShorts))
        \(H.check("Skip live streams", "skipLive", src.skipLive))
        \(H.input("Title must match", "titleRegex", src.titleRegex, hint: "Optional regex, case-insensitive"))
        \(H.input("Extra yt-dlp args", "extraArgs", src.extraArgs))
        \(H.check("Enabled", "enabled", src.enabled))
        <div class="full row"><button class="p">Save</button><a class="btn" href="/">Cancel</a></div>
        </form>
        \(isNew ? "" : "<form method=\"post\" action=\"/sources/\(src.id)/delete\" onsubmit=\"return confirm('Remove this source? Downloaded files are kept.')\" style=\"margin-top:20px\"><button class=\"d\">Remove source</button></form>")
        """
    }

    // MARK: Profiles
    static func profiles(_ st: Store.State) -> String {
        let rows = st.profiles.map { p in
            let used = st.sources.filter { $0.profileID == p.id }.count
            return "<tr><td><a href=\"/profiles/\(p.id)\">\(H.esc(p.name))</a></td><td>\(p.kind.rawValue)</td><td><small>\(H.esc(p.format))</small></td><td>\(used)</td></tr>"
        }.joined()
        return """
        <div class="row"><h1 style="margin:0">Profiles</h1><span style="flex:1"></span><a class="btn p" href="/profiles/new">New profile</a></div>
        <p class="mut">A profile decides what yt-dlp downloads and how files are named, like a quality profile in Sonarr.</p>
        <table><tr><th>Name</th><th>Type</th><th>Format</th><th>Sources</th></tr>\(rows)</table>
        """
    }

    static func profileForm(_ p: Profile?, isNew: Bool, inUse: Bool) -> String {
        let pr = p ?? Profile(name: "", kind: .video, format: "bv*+ba/b", mergeFormat: "mp4",
                              outputTemplate: "%(channel,uploader)s/%(upload_date)s - %(title)s [%(id)s].%(ext)s")
        let action = isNew ? "/profiles" : "/profiles/\(pr.id)"
        return """
        <h1>\(isNew ? "New profile" : H.esc(pr.name))</h1>
        <form class="f" method="post" action="\(action)">
        \(H.input("Name", "name", pr.name))
        \(H.select("Type", "kind", [("video", "Video"), ("audio", "Audio only")], selected: pr.kind.rawValue))
        \(H.input("Format (-f)", "format", pr.format, hint: "yt-dlp format selector"))
        \(H.input("Merge container", "mergeFormat", pr.mergeFormat, hint: "Video: mp4, mkv, ... (blank = yt-dlp default)"))
        \(H.input("Audio format", "audioFormat", pr.audioFormat, hint: "Audio: mp3, m4a, opus, flac, ..."))
        \(H.input("Audio quality", "audioQuality", pr.audioQuality, hint: "0 = best ... 10 = worst, or a bitrate like 192K"))
        \(H.input("File name template", "outputTemplate", pr.outputTemplate, hint: "yt-dlp output template, relative to the folder"))
        \(H.check("Embed metadata", "embedMetadata", pr.embedMetadata))
        \(H.input("Album tag", "albumTag", pr.albumTag ?? "", hint: "yt-dlp template such as %(channel,uploader)s (no colons). Needs Embed metadata. Blank = leave as is."))
        \(H.input("Artist tag", "artistTag", pr.artistTag ?? "", hint: "Same idea for the Artist tag."))
        \(H.check("Embed thumbnail", "embedThumbnail", pr.embedThumbnail))
        \(H.check("Write .info.json", "writeInfoJSON", pr.writeInfoJSON))
        \(H.check("Save thumbnail file (.jpg)", "writeThumbnail", pr.writeThumbnail ?? false))
        \(H.select("Jellyfin .nfo file", "nfoStyle", [("off", "None"), ("movie", "Movie (Movies / Home Videos libraries)"), ("episode", "Episode (TV Shows libraries)")], selected: (pr.nfoStyle ?? .off).rawValue))
        \(H.check("Embed English subtitles", "embedSubs", pr.embedSubs))
        \(H.input("SponsorBlock remove", "sponsorblock", pr.sponsorblockRemove, hint: "e.g. sponsor,selfpromo (blank = off)"))
        \(H.input("Extra yt-dlp args", "extraArgs", pr.extraArgs))
        <div class="full row"><button class="p">Save</button><a class="btn" href="/profiles">Cancel</a></div>
        </form>
        \(isNew ? "" : inUse ? "<p class=mut>This profile is used by a source and can't be deleted.</p>" :
        "<form method=\"post\" action=\"/profiles/\(pr.id)/delete\" style=\"margin-top:20px\"><button class=\"d\">Delete profile</button></form>")
        """
    }

    // MARK: Activity
    private static let activityTabs = [("queue", "Activity", "/activity"), ("history", "Recent downloads", "/activity/history"), ("log", "Log", "/activity/log")]

    /// What is running now and what is waiting.
    static func activity(_ status: Engine.Status) -> String {
        let now: String
        if let r = status.running {
            let kind = status.currentIsDownload ? "Downloading" : "Working on"
            now = """
            <table class="qt"><tr><th></th><th>Source</th><th>Progress</th><th></th></tr>
            <tr><td>&#9654;</td><td><b>\(H.esc(r))</b><br><small>\(kind)</small></td><td>\(H.esc(status.progress))</td>
            <td><form method="post" action="/activity/cancel"><button class="d">Cancel</button></form></td></tr></table>
            """
        } else if status.updating {
            now = "<p>Updating yt-dlp...</p>"
        } else { now = "<p class=mut>Nothing running.</p>" }
        let held = status.downloadsPaused ? " <span class=pill>held while downloads are paused</span>" : ""
        let queued: String
        if status.waiting.isEmpty { queued = "<p class=mut>Nothing queued.</p>" }
        else {
            let rows = status.waiting.enumerated().map { i, q in
                "<tr><td>\(i + 1)</td><td>\(H.esc(q.source))</td><td>\(H.esc(q.what))\(q.held ? held : "")</td></tr>"
            }.joined()
            queued = "<table class=\"qt\"><tr><th></th><th>Source</th><th>Waiting to</th></tr>\(rows)</table>"
        }
        var note = ""
        if let p = status.pausedUntil { note = "<p class=bad>YouTube asked YTArr to slow down. YouTube work waits until \(H.date(p)).</p>" }
        else if status.downloadsPaused { note = "<p class=bad>\(H.esc(status.downloadsNote)). Use Resume at the top of the page to start again.</p>" }
        return "<h1>Activity</h1>" + H.subnav(activityTabs, active: "queue", """
        \(note)<h2>Running now</h2>\(now)
        <h2>Queued\(status.waiting.isEmpty ? "" : " (\(status.waiting.count))")</h2>\(queued)
        <p><small>Picked downloads and listing run first, then scheduled source checks.</small></p>
        """)
    }

    static let historyPageSize = 25

    /// The download history, newest first, one page at a time.
    static func history(_ st: Store.State, page requested: Int) -> String {
        let total = st.history.count
        let pages = max(1, (total + historyPageSize - 1) / historyPageSize)
        let page = min(max(requested, 1), pages)
        let slice = st.history.dropFirst((page - 1) * historyPageSize).prefix(historyPageSize)
        let rows = slice.map {
            "<tr><td>\(H.date($0.date))</td><td>\(H.esc($0.sourceName))</td><td>\(H.esc($0.title))<br><small>\(H.esc($0.path))</small></td></tr>"
        }.joined()
        func link(_ p: Int, _ label: String) -> String { "<a href=\"/activity/history?page=\(p)\">\(label)</a>" }
        var pager = ""
        if pages > 1 {
            var parts: [String] = []
            parts.append(page > 1 ? link(1, "&laquo; First") + " " + link(page - 1, "&lsaquo; Prev") : "<span>&laquo; First &lsaquo; Prev</span>")
            let lo = max(1, page - 3), hi = min(pages, page + 3)
            parts.append((lo...hi).map { $0 == page ? "<b>\($0)</b>" : link($0, "\($0)") }.joined(separator: " "))
            parts.append(page < pages ? link(page + 1, "Next &rsaquo;") + " " + link(pages, "Last &raquo;") : "<span>Next &rsaquo; Last &raquo;</span>")
            pager = "<div class=\"pg\">\(parts.joined(separator: " &nbsp; ")) &nbsp; <span>Page \(page) of \(pages), \(total) downloads</span></div>"
        }
        let body = total == 0 ? "<p class=mut>Nothing downloaded yet.</p>" : """
        \(pager)<table><tr><th>When</th><th>Source</th><th>Video</th></tr>\(rows)</table>\(pager)
        <p><small>The last 500 downloads are kept here. A source's podcast feed and keep-last-N cleanup keep their own full lists.</small></p>
        """
        return "<h1>Activity</h1>" + H.subnav(activityTabs, active: "history", "<h2>Recent downloads</h2>" + body)
    }

    static func log(_ log: [String]) -> String {
        "<h1>Activity</h1>" + H.subnav(activityTabs, active: "log", """
        <h2>Log</h2>
        <p><small>The last 200 lines, newest first. The activity log is also saved to <code>~/Library/Logs/YTArr/ytarr.log</code> (older entries in <code>ytarr.1.log</code>). Backups and restore: <a href="/settings#backup">Settings, Backup and logs</a>.</small></p>
        <pre style="max-height:70vh">\(H.esc(log.joined(separator: "\n")))</pre>
        """)
    }

    // MARK: Settings
    private static let dayNames = [(2, "Mon"), (3, "Tue"), (4, "Wed"), (5, "Thu"), (6, "Fri"), (7, "Sat"), (1, "Sun")]
    private static var dayChecks: String {
        dayNames.map { "<label style=\"display:inline-block;margin-right:10px\"><input type=\"checkbox\" name=\"day\" value=\"\($0.0)\" checked> \($0.1)</label>" }.joined()
    }

    private static func scheduleTable(_ s: Settings) -> String {
        let rules = s.schedule ?? []
        if rules.isEmpty { return "<p class=mut>No schedule entries.</p>" }
        var rows = ""
        for r in rules {
            let days = dayNames.filter { r.days.contains($0.0) }.map(\.1).joined(separator: " ")
            let what: String
            switch r.action {
            case .pause: what = "Pause downloads"
            case .unlimited: what = "Full speed"
            case .limit: what = "Limit to " + DownloadSchedule.rateText(r.limitKBps ?? 0)
            }
            let time = String(format: "%02d:%02d", r.minute / 60, r.minute % 60)
            rows += "<tr><td>" + days + "</td><td>" + time + "</td><td>" + what
                + "</td><td><form method=\"post\" action=\"/schedule/delete\"><input type=\"hidden\" name=\"id\" value=\"" + r.id.uuidString
                + "\"><button class=\"d\">Delete</button></form></td></tr>"
        }
        return "<table><tr><th>Days</th><th>At</th><th>Then</th><th></th></tr>" + rows + "</table>"
    }

    static func settings(_ st: Store.State, _ status: Engine.Status) -> String {
        let s = st.settings
        let ff = status.ffmpegDir.map { "found in \(H.esc($0))" } ?? "<span class=bad>not found - run <code>brew install ffmpeg</code> (needed to merge video/audio and convert audio)</span>"
        let general = """
        <h2>yt-dlp</h2>
        <p>Version: <b>\(H.esc(status.ytdlpVersion ?? "not installed"))</b> <small>\(H.esc(status.ytdlpPath ?? ""))</small><br>
        ffmpeg: \(ff)<br>
        <small>Last update check: \(H.date(s.lastUpdateCheck)) \(H.esc(s.lastUpdateResult))</small></p>
        <div class="row">
        <form method="post" action="/settings/ytdlp-update"><button class="p">\(status.ytdlpVersion == nil ? "Install yt-dlp" : "Update now")</button></form>
        \(status.updating ? "<span class=mut>Working...</span>" : "")</div>
        <h2>General</h2>
        <form class="f" method="post" action="/settings">
        <input type="hidden" name="section" value="general">
        \(H.input("Library folder", "libraryRoot", s.libraryRoot, hint: "Default download location; each profile gets a subfolder"))
        \(H.check("Update yt-dlp automatically", "autoUpdate", s.autoUpdate))
        \(H.check("Look up upload dates in the background", "fillDates", s.fillDates != false))
        \(H.input("Check for updates every (hours)", "updateIntervalHours", String(s.updateIntervalHours), type: "number"))
        \(H.select("Update channel", "updateChannel", [("stable", "stable"), ("nightly", "nightly"), ("master", "master")], selected: s.updateChannel))
        \(H.input("Cookies from browser", "cookiesBrowser", s.cookiesBrowser, hint: "safari, chrome, firefox... Helps when YouTube asks to prove you're not a bot"))
        \(H.input("Cookies file", "cookiesFile", s.cookiesFile, hint: "Netscape cookies.txt (overrides the browser option)"))
        \(H.input("Sleep between videos: min (s)", "sleepMin", String(s.sleepMinSeconds), type: "number"))
        \(H.input("Sleep between videos: max (s)", "sleepMax", String(s.sleepMaxSeconds), type: "number"))
        \(H.input("Global extra yt-dlp args", "globalExtraArgs", s.globalExtraArgs))
        \(H.input("yt-dlp path override", "ytdlpPathOverride", s.ytdlpPathOverride, hint: "Blank = managed copy, then Homebrew"))
        <div class="full row"><button class="p">Save</button></div>
        </form>
        <p class="mut">The web sign-in (username and password), port and network access are in the YTArr menu bar icon, under Settings...</p>
        """
        let downloads = """
        <h2>Limits</h2>
        <form class="f" method="post" action="/settings">
        <input type="hidden" name="section" value="downloads">
        \(H.input("Speed limit (MB/s)", "speedLimitMB", s.speedLimitKBps.map { String(format: "%g", Double($0) / 1000) } ?? "", hint: "Blank = unlimited. A schedule or a temporary limit from the Downloads menu at the top of every page can override it."))
        \(H.input("Minimum free disk space (GB)", "minFreeGB", String(s.minFreeGB ?? 5), hint: "Downloads are skipped when the download folder has less than this free. 0 turns the check off.", type: "number"))
        <div class="full row"><button class="p">Save</button></div>
        </form>
        <h2>Download schedule</h2>
        <p class="mut">Like SABnzbd: at a set time on the chosen days, downloads pause, are limited, or go back to full speed, and that stays until the next entry. Times are this Mac's local time. Pausing never stops listing or Monitor-only checks.</p>
        \(scheduleTable(s))
        <form class="f" method="post" action="/schedule/add">
        <label>Days</label><div>\(dayChecks)</div>
        <label>At</label><div><input type="time" name="time" value="22:00"></div>
        \(H.select("Then", "action", [("pause", "Pause downloads"), ("limit", "Limit speed"), ("unlimited", "Full speed")], selected: "pause"))
        \(H.input("Limit (MB/s)", "mb", "", hint: "Only for \"Limit speed\""))
        <div class="full row"><button class="p">Add entry</button></div>
        </form>
        """
        let media = """
        <h2>Media servers</h2>
        <p class="mut">Optional. After a source downloads something, YTArr asks the server to rescan the library you pick for that source (on the source's page, once connected here).</p>
        <form class="f" method="post" action="/settings">
        <input type="hidden" name="section" value="media">
        \(H.input("Jellyfin address", "jellyfinURL", s.jellyfinURL ?? "", hint: "e.g. http://mac-mini.local:8096"))
        \(H.input("Jellyfin API key", "jellyfinAPIKey", "", hint: (s.jellyfinAPIKey ?? "").isEmpty ? "Create one in Jellyfin: Dashboard, API Keys" : "A key is saved. Leave blank to keep it.", type: "password"))
        \(H.input("Audiobookshelf address", "absURL", s.absURL ?? "", hint: "e.g. http://mac-mini.local:13378"))
        \(H.input("Tunarr address", "tunarrURL", s.tunarrURL ?? "", hint: "Optional, for sending sources to Tunarr playlists. e.g. http://mac-mini.local:8000. Tunarr needs yt-dlp set up, and its channels need the ErsatzTV next backend."))
        \(H.input("Sonarr address", "sonarrURL", s.sonarrURL ?? "", hint: "Optional, for Match to Sonarr. e.g. http://mac-mini.local:8989"))
        \(H.input("Sonarr API key", "sonarrAPIKey", "", hint: (s.sonarrAPIKey ?? "").isEmpty ? "Sonarr: Settings, General, API Key" : "A key is saved. Leave blank to keep it.", type: "password"))
        \(H.input("Audiobookshelf API token", "absAPIToken", "", hint: (s.absAPIToken ?? "").isEmpty ? "A user's API token in Audiobookshelf (an admin user is needed to scan)" : "A token is saved. Leave blank to keep it.", type: "password"))
        <div class="full row"><button class="p">Save</button> <button formaction="/settings/media-test" onclick="return ytTest(this,'mediaTestOut')">Test</button></div>
        <div class="full" id="mediaTestOut" aria-live="polite"></div>
        </form>
        """
        let notifications = """
        <h2>Phone notifications</h2>
        <p class="mut">Optional. Sends the same alerts as the Mac notifications (new downloads, new videos in Monitor-only sources, problems) to your phone through ntfy (free, ntfy.sh or your own server) or Pushover. Use Test to try the details before saving.</p>
        <form class="f" method="post" action="/settings">
        <input type="hidden" name="section" value="notifications">
        \(H.select("Service", "pushService", [("", "Off"), ("ntfy", "ntfy"), ("pushover", "Pushover")], selected: s.pushService ?? ""))
        \(H.input("ntfy server", "ntfyServer", s.ntfyServer ?? "", hint: "Blank = https://ntfy.sh"))
        \(H.input("ntfy topic", "ntfyTopic", s.ntfyTopic ?? "", hint: "Pick a long, hard-to-guess name and subscribe to it in the ntfy app"))
        \(H.input("ntfy access token", "ntfyToken", "", hint: (s.ntfyToken ?? "").isEmpty ? "Only for protected topics" : "A token is saved. Leave blank to keep it.", type: "password"))
        \(H.input("Pushover user key", "pushoverUserKey", "", hint: (s.pushoverUserKey ?? "").isEmpty ? "From the Pushover app or website" : "A key is saved. Leave blank to keep it.", type: "password"))
        \(H.input("Pushover app token", "pushoverAppToken", "", hint: (s.pushoverAppToken ?? "").isEmpty ? "Create an application at pushover.net/apps/build" : "A token is saved. Leave blank to keep it.", type: "password"))
        \(H.check("Notify when videos are downloaded", "pushOnDownload", s.pushOnDownload != false))
        \(H.check("Notify about new videos (Monitor only)", "pushOnNew", s.pushOnNew != false))
        \(H.check("Notify about problems", "pushOnProblem", s.pushOnProblem != false))
        <div class="full row"><button class="p">Save</button> <button formaction="/settings/push-test" onclick="return ytTest(this,'pushTestOut')">Test</button></div>
        <div class="full" id="pushTestOut" aria-live="polite"></div>
        </form>
        """
        let podcast = """
        <h2>Podcast feeds</h2>
        <p class="mut">Turn on "Serve a podcast feed" on a source to follow its downloads in a podcast app. The links contain a private key. If one leaks, reset it (every feed link changes). Other devices can only reach a feed when network access is on in the menu bar Settings.</p>
        <form method="post" action="/settings/feed-token-reset" onsubmit="return confirm('Every feed link will change. Continue?')"><button>Reset feed links</button></form>
        """
        let backup = """
        <h2>Backup and logs</h2>
        <p><a class="btn" href="/backup">Download backup (.zip)</a>
        <small>Sources, profiles, settings, history, download archives and browse lists. It includes any media-server keys, so keep it private.</small></p>
        <form method="post" action="/backup/restore" class="row">
        <input type="text" name="path" placeholder="Path to a backup .zip, e.g. ~/Downloads/YTArr-backup-2026-11-29.zip" style="min-width:360px">
        <button>Restore</button></form>
        <p><small>The activity log is also saved to <code>~/Library/Logs/YTArr/ytarr.log</code> (older entries in <code>ytarr.1.log</code>).</small></p>
        <h2>About</h2>
        <p>YTArr \(H.esc(AppInfo.display))</p>
        """
        let panes: [(String, String, String)] = [
            ("general", "General", general), ("downloads", "Downloads", downloads),
            ("media", "Media servers", media), ("notifications", "Notifications", notifications),
            ("podcast", "Podcast feeds", podcast), ("backup", "Backup and logs", backup),
        ]
        var nav = ""
        var body = ""
        for (id, title, html) in panes {
            nav += "<a href=\"#\(id)\" data-p=\"\(id)\">\(title)</a>"
            body += "<section class=\"spane\" id=\"sp-\(id)\">\(html)</section>"
        }
        return """
        <h1>Settings</h1>
        <div class="slayout">
        <nav class="snav">\(nav)</nav>
        <div style="flex:1;min-width:0">\(body)</div>
        </div>
        <script>
        (function(){
          var ids=["general","downloads","media","notifications","podcast","backup"];
          function show(){
            var h=(location.hash||"").replace("#","");
            if(ids.indexOf(h)<0)h="general";
            ids.forEach(function(i){
              document.getElementById("sp-"+i).classList.toggle("on",i===h);
              document.querySelector('.snav a[data-p="'+i+'"]').classList.toggle("on",i===h);
            });
          }
          window.addEventListener("hashchange",show);show();
        })();
        </script>
        """
    }
}
