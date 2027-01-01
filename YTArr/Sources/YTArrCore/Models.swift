import Foundation

public enum ProfileKind: String, Codable, CaseIterable, Sendable { case video, audio }
public enum SourceKind: String, Codable, CaseIterable, Sendable { case channel, playlist, other }

/// Which kind of Jellyfin .nfo sidecar to write next to a downloaded video.
public enum NFOStyle: String, Codable, CaseIterable, Sendable {
    case off
    case movie     // <movie>: for Movies / Home Videos libraries
    case episode   // <episodedetails>: for TV Shows libraries
}

/// What to do the first time a source is checked.
public enum BackfillMode: String, Codable, CaseIterable, Sendable {
    case fromNow   // mark everything currently there as "already have it"; only grab new uploads
    case latest    // grab the newest N, mark the rest as already had
    case all       // grab everything
    case nothing   // list everything into the catalog and mark it as "had"; videos are picked by hand later
}

/// Which saved listing of a source we mean.
public enum CatalogKind: String, Codable, Sendable { case videos, playlists }

/// One video (or, for the playlists listing, one playlist) found by a scan, shown on the Browse page.
public struct CatalogEntry: Codable, Identifiable, Hashable, Sendable {
    public var id: String          // video / playlist id
    public var key: String         // yt-dlp extractor key
    public var title: String
    public var duration: String
    public var url: String
    public var downloaded = false
    public var isNew: Bool?        // found by a Monitor-only check and not looked at yet
    public var section: String?    // nil = regular video; "short" or "live" (a channel's Shorts / Live tabs)
    public var date: String?       // upload date, yyyy-MM-dd ("" = couldn't be found)
    public var dateApprox: Bool?   // true while the date is only a rough guess from the channel listing
    public var ignored: Bool?      // hidden from Browse and never downloaded automatically
    public var unavailable: String? // why YouTube won't play it without an account ("age-restricted", "private", ...)

    /// Listed with no title: YouTube shows private and deleted videos that way, so these are looked up first.
    public var untitled: Bool { title == id || ["[private video]", "[deleted video]"].contains(title.lowercased()) }
}

/// A media profile: how yt-dlp should fetch and name things (like a Sonarr quality profile).
public struct Profile: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: ProfileKind
    public var format: String            // yt-dlp -f
    public var mergeFormat: String       // --merge-output-format (video), "" = default
    public var audioFormat: String       // --audio-format (audio), e.g. mp3, m4a
    public var audioQuality: String      // --audio-quality, "0" best
    public var outputTemplate: String    // relative to the destination folder
    public var embedMetadata: Bool
    public var embedThumbnail: Bool
    public var writeInfoJSON: Bool
    public var embedSubs: Bool
    public var sponsorblockRemove: String // e.g. "sponsor,selfpromo"; "" = off
    public var extraArgs: String
    // Optional so state.json files saved before these existed still load (nil = off).
    public var writeThumbnail: Bool?      // save the thumbnail as a .jpg next to the video (Jellyfin artwork)
    public var nfoStyle: NFOStyle?        // write a Jellyfin .nfo (title, description, date, channel)
    public var albumTag: String?          // yt-dlp template for the Album tag, e.g. %(channel,uploader)s (needs Embed metadata)
    public var artistTag: String?         // same for the Artist tag

    public init(id: UUID = UUID(), name: String, kind: ProfileKind, format: String,
                mergeFormat: String = "", audioFormat: String = "", audioQuality: String = "0",
                outputTemplate: String, embedMetadata: Bool = true, embedThumbnail: Bool = false,
                writeInfoJSON: Bool = false, embedSubs: Bool = false,
                sponsorblockRemove: String = "", extraArgs: String = "",
                writeThumbnail: Bool? = nil, nfoStyle: NFOStyle? = nil,
                albumTag: String? = nil, artistTag: String? = nil) {
        self.id = id; self.name = name; self.kind = kind; self.format = format
        self.mergeFormat = mergeFormat; self.audioFormat = audioFormat; self.audioQuality = audioQuality
        self.outputTemplate = outputTemplate; self.embedMetadata = embedMetadata
        self.embedThumbnail = embedThumbnail; self.writeInfoJSON = writeInfoJSON
        self.embedSubs = embedSubs; self.sponsorblockRemove = sponsorblockRemove; self.extraArgs = extraArgs
        self.writeThumbnail = writeThumbnail; self.nfoStyle = nfoStyle
        self.albumTag = albumTag; self.artistTag = artistTag
    }

    public static let builtins: [Profile] = [
        Profile(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                name: "Video - 1080p MP4", kind: .video,
                format: "bestvideo[ext=mp4][vcodec^=avc1][height<=1080]+bestaudio[ext=m4a]/best[ext=mp4][height<=1080]/best[height<=1080]/best",
                mergeFormat: "mp4",
                outputTemplate: "%(channel,uploader)s/%(upload_date)s - %(title)s [%(id)s].%(ext)s",
                writeInfoJSON: true, writeThumbnail: true, nfoStyle: .movie),
        Profile(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                name: "Video - Best quality", kind: .video, format: "bv*+ba/b", mergeFormat: "mkv",
                outputTemplate: "%(channel,uploader)s/%(upload_date)s - %(title)s [%(id)s].%(ext)s",
                writeInfoJSON: true, writeThumbnail: true, nfoStyle: .movie),
        Profile(id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
                name: "Audio - MP3", kind: .audio, format: "bestaudio/best", audioFormat: "mp3",
                outputTemplate: "%(channel,uploader)s/%(title)s [%(id)s].%(ext)s",
                embedThumbnail: true, albumTag: "%(channel,uploader)s", artistTag: "%(channel,uploader)s"),
        Profile(id: UUID(uuidString: "00000000-0000-0000-0000-000000000004")!,
                name: "Podcast - M4A", kind: .audio, format: "bestaudio[ext=m4a]/bestaudio/best", audioFormat: "m4a",
                outputTemplate: "%(channel,uploader)s/%(upload_date)s - %(title)s.%(ext)s",
                embedThumbnail: true, albumTag: "%(channel,uploader)s", artistTag: "%(channel,uploader)s"),
    ]
}

/// A monitored channel / playlist / URL (like a Sonarr series).
public struct Source: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var name: String
    public var url: String
    public var kind: SourceKind = .channel
    public var profileID: UUID
    public var destination: String = ""      // "" = <libraryRoot>/<profile name>
    public var enabled = true
    public var intervalMinutes = 360
    public var backfillMode: BackfillMode = .nothing
    public var backfillCount = 10
    public var skipShorts = true
    public var skipLive = true
    public var titleRegex = ""
    public var extraArgs = ""
    public var initialSyncDone = false
    public var lastChecked: Date?
    public var lastStatus = ""
    // Library to rescan after new downloads (ids come from the media server's own library list).
    public var jellyfinLibraryID: String?
    public var absLibraryID: String?
    public var maxPerCheck: Int?          // nil or 0 = no limit; a cap lets a big backlog trickle in over several checks
    public var channelID: String?         // YouTube channel id (for the RSS feed), found while scanning
    public var baselinedTabs: [String]?   // tabs ("video", "short", "live") whose existing videos are already marked as had
    public var podcastFeed: Bool?         // serve this source's downloads as a podcast RSS feed
    public var monitorOnly: Bool?         // check for new uploads and tell me, but never download automatically (pick videos on Browse)
    public var keepLast: Int?             // keep only the newest N downloaded videos (nil or 0 = keep all)
    public var saveChannelCover: Bool?    // save the channel picture as cover.jpg in the folder the videos land in
    public var recipeID: UUID?            // a site recipe finds this source's episodes instead of yt-dlp
    public var recipeMisses: [String: Int]? // episodes whose page had no audio yet, and how many checks have tried them
    public var sonarrSeriesID: Int?       // match downloads to this Sonarr series' episodes ("Match to Sonarr")
    public var sonarrShowName: String?    // name used in renamed files; nil = the series title in Sonarr
    public var sonarrAuto: Bool?          // after each download, rename confident matches and ask Sonarr to import them
    public var tunarrPlaylist: String?    // name of the Tunarr playlist this source's videos are sent to (nil = off)
    public var tunarrOrder: TunarrOrder?  // nil = oldest first
    public var tunarrTitle: String?       // only send videos whose title matches this pattern
    public var tunarrShowID: String?      // the playlist YTArr made in Tunarr
    public var tunarrSent: String?        // fingerprint of what was last sent, so an unchanged playlist isn't sent again
    public var tunarrStatus: String?      // how the last send went
    public var fullListAt: Date?          // when every video was last listed (Tunarr sources: finds removed videos)

    /// True when this source's videos also go to a Tunarr playlist. Only YouTube links are sent.
    public var sendsToTunarr: Bool { isYouTube && !(tunarrPlaylist ?? "").isEmpty }

    /// True when a site recipe (not yt-dlp) handles this source.
    public var usesRecipe: Bool { recipeID != nil }

    /// False for sources that never talk to YouTube (site recipes, archive.org searches, other sites yt-dlp supports),
    /// so they keep running while YouTube downloads are paused by a rate limit or bot check.
    public var isYouTube: Bool {
        if usesRecipe { return false }
        let u = url.lowercased()
        return u.contains("youtube.com") || u.contains("youtu.be") || u.contains("youtube-nocookie.com")
    }

    public var nextCheck: Date {
        (lastChecked ?? .distantPast).addingTimeInterval(Double(intervalMinutes) * 60)
    }

    /// Adds https:// to an address typed without a scheme ("archive.org/search?query=x").
    /// Leaves blanks, explicit schemes (http://, https://, ...) and recipe templates ("{url}") alone.
    public static func normalizedURL(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || t.hasPrefix("{") || t.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*://"#, options: .regularExpression) != nil { return t }
        if t.hasPrefix("//") { return "https:" + t }
        return "https://" + t
    }

    public static func detectKind(_ url: String) -> SourceKind {
        let u = url.lowercased()
        if u.contains("list=") || u.contains("/playlist") { return .playlist }
        if u.contains("youtube.com/@") || u.contains("/channel/") || u.contains("/c/") || u.contains("/user/") { return .channel }
        return .other
    }
}

public struct DownloadRecord: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var date: Date
    public var sourceName: String
    public var videoID: String
    public var title: String
    public var path: String
}

public struct Settings: Codable, Hashable, Sendable {
    public var libraryRoot: String = "~/Movies/YTArr"
    public var cookiesBrowser: String = ""      // e.g. safari, chrome, firefox
    public var cookiesFile: String = ""
    public var sleepMinSeconds = 5
    public var sleepMaxSeconds = 15
    public var globalExtraArgs: String = ""
    public var ytdlpPathOverride: String = ""
    public var autoUpdate = true
    public var updateIntervalHours = 24
    public var updateChannel: String = "stable"  // stable | nightly | master
    public var lastUpdateCheck: Date?
    public var lastUpdateResult: String = ""
    // Media servers to ask for a library rescan after downloads (optional, so old state files still load).
    public var feedToken: String?               // secret in podcast feed links (the feeds are the only pages open without sign-in)
    public var speedLimitKBps: Int?             // standing download speed limit (nil = unlimited)
    public var schedule: [ScheduleRule]?        // download schedule (pause / limit / full speed by time of day)
    public var minFreeGB: Int?                  // skip downloads when the destination has less free space (nil = 5, 0 = off)
    public var fillDates: Bool?                 // look up exact upload dates in the background (nil = on)
    public var pushService: String?             // "ntfy" | "pushover" | nil = off
    public var ntfyServer: String?              // blank = https://ntfy.sh
    public var ntfyTopic: String?
    public var ntfyToken: String?
    public var pushoverUserKey: String?
    public var pushoverAppToken: String?
    public var pushOnDownload: Bool?            // nil = on
    public var pushOnNew: Bool?
    public var pushOnProblem: Bool?
    public var jellyfinURL: String?
    public var jellyfinAPIKey: String?
    public var absURL: String?
    public var absAPIToken: String?
    public var tunarrURL: String?
    public var sonarrURL: String?
    public var sonarrAPIKey: String?
}


/// The running app's version, set by the app at launch (the command-line build reports "dev").
public enum AppInfo {
    nonisolated(unsafe) public static var version = "dev"
    nonisolated(unsafe) public static var build = ""
    public static var display: String { build.isEmpty ? version : "\(version) (\(build))" }
}
