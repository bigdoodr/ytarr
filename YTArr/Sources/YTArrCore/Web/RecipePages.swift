import Foundation

extension Pages {
    // MARK: Site recipes

    static func recipes(_ st: Store.State) -> String {
        let list = st.recipes ?? []
        let rows = list.map { r in
            let used = st.sources.filter { $0.recipeID == r.id }.count
            let older = RecipeEngine.olderTemplate(r) != nil ? "yes" : "<span class=mut>no</span>"
            return "<tr><td><a href=\"/recipes/\(r.id)\">\(H.esc(r.name))</a><br><small>\(H.esc(r.listURL.isEmpty ? "(uses each source's URL)" : r.listURL))</small></td><td>\(older)</td><td>\(used)</td></tr>"
        }.joined()
        return """
        <div class="row"><h1 style="margin:0">Site recipes</h1><span style="flex:1"></span><a class="btn p" href="/recipes/new">New recipe</a></div>
        <p class="mut">A recipe teaches YTArr to find episodes on a web page that yt-dlp doesn't handle: a page that lists
        episodes, a pattern that picks out each episode's link, and (optionally) where the audio is on the episode's page.
        Pick a recipe on a source instead of yt-dlp. Recipes are kept only in this Mac's YTArr settings.</p>
        \(list.isEmpty ? "<p class=mut>No recipes yet.</p>" :
        "<table><tr><th>Name</th><th>Can find older episodes</th><th>Sources</th></tr>\(rows)</table>")
        """
    }

    static func recipeForm(_ r: SiteRecipe?, isNew: Bool, inUse: Bool, testURL: String = "", test: RecipeTestResult? = nil,
                           error: String? = nil) -> String {
        let rc = r ?? SiteRecipe(name: "", linkPattern: "")
        let action = isNew ? "/recipes" : "/recipes/\(rc.id)"
        let placeholders = "Placeholders: {url} the source's URL, {page} page number, {year} 2026, {month} 08, {m} 8, {monthname} august, {mon} aug, {lastday} 31."
        return """
        <h1>\(isNew ? "New recipe" : H.esc(rc.name))</h1>
        \(error.map { "<p class=bad>\(H.esc($0))</p>" } ?? "")
        <form class="f" method="post" action="\(action)">
        <input type="hidden" name="id" value="\(rc.id)">
        <input type="hidden" name="isNew" value="\(isNew ? "1" : "")">
        \(H.input("Name", "name", rc.name, hint: "A label, e.g. the site's name"))
        \(H.input("Listing page", "listURL", rc.listURL, hint: "The page that lists the newest episodes. Blank = each source's own URL, so one recipe can serve many sources on the same site. " + placeholders))
        \(H.input("Episode link pattern", "linkPattern", rc.linkPattern, hint: "Regular expression run on the listing page. The <code>(?&lt;url&gt;...)</code> group (or the first group) is the episode's page; optional <code>(?&lt;title&gt;...)</code> and <code>(?&lt;date&gt;...)</code> groups fill in the Browse list. Relative links are fine."))
        \(H.input("Date format", "dateFormat", rc.dateFormat, hint: "How a captured date is written, e.g. MMMM d, yyyy. Blank = ISO dates and the common written forms."))
        \(H.input("Audio pattern", "mediaPattern", rc.mediaPattern, hint: "Regular expression for the audio link on an episode's page (first group, or the whole match). Blank = any .mp3 / .m4a / .aac / .mp4 link."))
        \(H.input("Skip audio matching", "mediaExclude", rc.mediaExclude, hint: "Audio links matching this are ignored, e.g. segments (blank = none)."))
        \(H.check("Every audio link is a part", "allMedia", rc.allMedia))
        \(H.input("Remove from titles", "titleCleanup", rc.titleCleanup, hint: "Regular expression removed from page titles, e.g. \\s*-\\s*Site Name$"))
        \(H.input("Older pages", "olderURL", rc.olderURL, hint: "Page template for \"Find older episodes\". Blank = the listing page, when it has a {page} or month placeholder. " + placeholders))
        \(H.input("Older pages link pattern", "olderLinkPattern", rc.olderLinkPattern, hint: "Only if older pages are laid out differently. Blank = the episode link pattern."))
        \(H.input("First page number", "firstPage", String(rc.firstPage), hint: "The {page} value of the newest page (usually 1).", type: "number"))
        \(H.input("User agent", "userAgent", rc.userAgent, hint: "Blank = Safari's. Some sites refuse unknown clients."))
        <label>Test with URL</label><div><input type="text" name="testURL" value="\(H.esc(testURL))"><small>A source URL to try the recipe on ({url}); not saved. Testing reads a few pages and downloads nothing.</small></div>
        <div class="full row"><button class="p">Save</button><button formaction="/recipes/test#results" onclick="var b=this;b.textContent='Testing...';document.getElementById('testing').hidden=false;setTimeout(function(){b.disabled=true},0)">Test recipe</button><a class="btn" href="/recipes">Cancel</a></div>
        <p id="testing" class="full" hidden><span class="tdot"></span> <b>Testing the recipe: reading the listing, an episode page and an older page...</b></p>
        <style>.tdot{display:inline-block;width:9px;height:9px;border-radius:50%;background:#e8a317;animation:tp 1s infinite}@keyframes tp{50%{opacity:.25}}</style>
        </form>
        \(test.map { testReport($0) } ?? "")
        \(isNew ? "" : inUse ? "<p class=mut>This recipe is used by a source and can't be deleted.</p>" :
        "<form method=\"post\" action=\"/recipes/\(rc.id)/delete\" style=\"margin-top:20px\"><button class=\"d\">Delete recipe</button></form>")
        """
    }

    static func testReport(_ t: RecipeTestResult) -> String {
        var s = "<h2 id=\"results\">Test results</h2>"
        if !t.pages.isEmpty { s += "<p><small>Listing page\(t.pages.count > 1 ? "s" : ""): " + t.pages.map { H.esc($0) }.joined(separator: ", ") + "</small></p>" }
        if let e = t.error { s += "<p class=bad>\(H.esc(e))</p>" }
        if !t.items.isEmpty {
            let rows = t.items.prefix(25).map { i in
                "<tr><td>\(H.esc(i.title ?? "(no title captured)"))<br><small>\(H.esc(i.url))</small></td><td style=\"white-space:nowrap\">\(H.esc(i.date ?? ""))</td><td><small>\(H.esc(RecipeEngine.entryID(i.url)))</small></td></tr>"
            }.joined()
            s += "<p class=ok>\(t.items.count) episode link\(t.items.count == 1 ? "" : "s") found\(t.items.count > 25 ? " (first 25 shown)" : "").</p>"
            s += "<table><tr><th>Episode</th><th>Date</th><th>Id</th></tr>\(rows)</table>"
        }
        if let u = t.episodeURL {
            s += "<h2>First episode's page</h2><p><small>\(H.esc(u))</small></p>"
            if let e = t.episodeError { s += "<p class=bad>\(H.esc(e))</p>" }
            if let ep = t.episode {
                s += "<p>Title: <b>\(H.esc(ep.title ?? "(none)"))</b><br>Date: \(H.esc(ep.date ?? "(none)"))<br>Picture: \(ep.image == nil ? "none" : "yes")</p>"
                if ep.media.isEmpty {
                    s += "<p class=bad>No audio link found on this page. Check the audio pattern (or the page may not have its audio yet).</p>"
                } else {
                    s += "<p class=ok>Audio:</p><ul>" + ep.media.map { "<li><small>\(H.esc($0))</small></li>" }.joined() + "</ul>"
                }
            }
        }
        if t.olderPages.isEmpty {
            s += "<p class=mut>No older-pages template, so \"Find older episodes\" isn't available with this recipe.</p>"
        } else {
            s += "<h2>Older pages</h2><p><small>" + t.olderPages.map { H.esc($0) }.joined(separator: "<br>") + "<br>...</small></p>"
            if let e = t.olderError { s += "<p class=bad>Second older page: \(H.esc(e))</p>" }
            if let n = t.olderCount { s += "<p class=\(n > 0 ? "ok" : "bad")>Second older page: \(n) episode link\(n == 1 ? "" : "s") found.</p>" }
        }
        return s
    }
}
