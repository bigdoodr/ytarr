import Foundation

extension Pages {
    /// The "Match to Sonarr" preview: proposed renames with a tick box each (confident ones pre-ticked).
    static func sonarrMatch(_ src: Source, show: String, _ renames: [SonarrRename]) -> String {
        let matched = renames.filter { $0.match != nil }
        let unmatched = renames.filter { $0.match == nil }
        func name(_ p: String) -> String { H.esc((p as NSString).lastPathComponent) }
        let rows = matched.sorted { ($0.match!.confidence, $1.path) > ($1.match!.confidence, $0.path) }.map { r -> String in
            let m = r.match!
            let on = m.confidence != .low && !r.clash
            let pill = "<span class=\"pill\(m.confidence == .high ? " ok" : m.confidence == .low ? " bad" : "")\">\(m.confidence.rawValue)</span>"
            return """
            <tr><td><input type="checkbox" name="p" value="\(H.esc(r.path))"\(on ? " checked" : "")\(r.clash ? " disabled" : "")></td>\
            <td>\(name(r.path))<br><small>&rarr; \(name(r.newPath ?? ""))</small>\(r.clash ? "<br><small class=bad>A file with that name already exists</small>" : "")</td>\
            <td>\(pill)<br><small>\(H.esc(m.how))</small></td></tr>
            """
        }.joined()
        var table = "<p class=mut>No downloaded files to rename (files already named for Sonarr are left out).</p>"
        if !matched.isEmpty {
            table = "<form method=\"post\" action=\"/sources/\(src.id)/sonarr\"><table><tr><th></th><th>File</th><th>Match</th></tr>"
            table += rows + "</table><p class=\"row\"><label class=\"row\"><input type=\"checkbox\" name=\"import\" checked> "
            table += "Ask Sonarr to import the renamed files</label><button class=\"p\">Rename selected</button></p></form>"
        }
        let unmatchedRows = unmatched.map { "<tr><td>\(name($0.path))</td><td><small>\(H.esc($0.reason))</small></td></tr>" }.joined()
        return """
        <div class="row"><h1 style="margin:0">Match to Sonarr: \(H.esc(src.name))</h1><span style="flex:1"></span>
        <a class="btn" href="/sources/\(src.id)/browse">Browse</a><a class="btn" href="/sources/\(src.id)">Settings</a></div>
        <p class="mut">Downloaded files of this source matched to <b>\(H.esc(show))</b> episodes in Sonarr, by broadcast number,
        S01E02, air date or title words. Nothing changes until you press Rename. Low-confidence matches start unticked.</p>
        \(table)
        \(unmatched.isEmpty ? "" : "<h2>No match (\(unmatched.count))</h2><table><tr><th>File</th><th>Why</th></tr>\(unmatchedRows)</table>")
        """
    }
}
