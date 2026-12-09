# YTArr

[![Tests](https://github.com/bigdoodr/ytarr/actions/workflows/test.yml/badge.svg)](https://github.com/bigdoodr/ytarr/actions/workflows/test.yml)

A Sonarr/Radarr-style manager for YouTube channels and playlists (and anything else yt-dlp supports), as a native macOS menu-bar app with a built-in web UI. No Docker.

Add channels and playlists in the browser, pick a media profile for each (best MP4, MP3-only for podcast players, and so on), and YTArr checks them on a schedule and downloads new videos. yt-dlp keeps itself up to date.

## Features
- **Sources and profiles:** channels, playlists and other yt-dlp sites, each with its own media profile, check interval, filters and destination. Choose what the first check does: index only, new videos only, the newest N, or everything.
- **Monitor only:** get told about new uploads and download only the videos you pick on Browse.
- **Browse:** tabs for Videos, Shorts, Live, Playlists and Ignored, with dates and lengths. Download single videos or a tab's whole backlog, and hide videos you never want.
- **Download controls:** pause, a temporary or standing speed limit, and a weekly schedule (pause, limit or full speed by time of day), from the Downloads menu at the top of every web page or from the menu bar. The Activity page shows what is downloading and what is queued, with Recent downloads (paged) and the Log beside it. A free-disk-space guard keeps downloads from filling the drive.
- **Keep the newest N:** optionally trim each source to its newest N downloads. Older ones go to the Trash and are not downloaded again.
- **Notifications:** Mac notifications, plus optional phone alerts through [ntfy](https://ntfy.sh) or Pushover, with a Test button before you save.
- **Library tools:** Jellyfin and Audiobookshelf rescans, `.nfo` sidecars, thumbnails and channel covers.
- **Podcast feed (optional, off by default):** serve a source's downloads as a podcast RSS feed. The links contain a private key and use plain HTTP, and other devices can reach them only if you turn on network access in the menu bar and make the Mac reachable yourself. If you already run a podcast or audiobook server, you may not need this.
- **Housekeeping:** backup and restore of your sources and settings, an activity log saved to `~/Library/Logs/YTArr/`, and automatic yt-dlp updates.
- **Updates:** YTArr checks for new releases itself (Sparkle). Use "Check for YTArr Updates..." in the menu bar.

## Layout
- `ytarr.xcodeproj` and `MyApp/`: the menu-bar app (SwiftUI, macOS 14+)
- `YTArr/`: the Swift package with the engine, web server (Hummingbird) and tests. See [YTArr/README.md](YTArr/README.md) for concepts, Settings, security notes and prerequisites.

## Install
Grab the notarized `YTArr.zip` from [Releases](../../releases), drag the app to Applications, and install ffmpeg (`brew install ffmpeg`). See [RELEASE_NOTES.md](RELEASE_NOTES.md).

## Build
1. `brew install ffmpeg` (and `deno` if YouTube extraction asks for a JavaScript runtime).
2. Open `ytarr.xcodeproj` in Xcode, set your own signing team, and build or archive. Swift Package Manager fetches Sparkle on first build.
   If you fork this, replace `SUPublicEDKey` and `SUFeedURL` in `ytarr-Info.plist` with your own (see [RELEASING.md](RELEASING.md)); releases are published only by the tag workflow.
3. Tests: `cd YTArr && swift test`.

Distributed outside the App Store (Developer ID + notarization): a yt-dlp front end isn't App Store material, and the app runs unsandboxed.

Use it only for content you have the right to download.

## License
MIT. See [LICENSE](LICENSE). yt-dlp and ffmpeg are separate projects with their own licenses; YTArr downloads and runs them but does not bundle them.
