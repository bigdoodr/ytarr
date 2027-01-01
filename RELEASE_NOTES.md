# YTArr

A native macOS menu-bar app that watches YouTube channels and playlists (and other sites yt-dlp supports) and downloads new videos on a schedule, managed from a web UI.

## Highlights
- New in 1.6.0: Tunarr playlists. Give a source a Tunarr playlist name and its videos go there in the order you choose, so Tunarr channels can stream them from YouTube with nothing downloaded.
- New in 1.6.0: videos that YouTube lists without a title are looked up first, so Browse says whether they are private, removed or unavailable.
- New in 1.5.1: age-restricted and private videos no longer pause all YouTube work. They are skipped and named in the log, repeated YouTube blocks wait longer each time, and background date lookups ask far less often.
- New in 1.4.0: beta builds. Turn on Get Beta Updates in the menu bar to get test builds of upcoming changes through Check for YTArr Updates; releases now publish automatically.
- New in 1.3.0: site recipes. Point YTArr at a podcast or radio show's web pages with your own link pattern, test it in place, and it downloads and tags new episodes. "Find older episodes" backfills the archive.
- New in 1.3.0: archive.org search links work as sources, and "Match to Sonarr" renames downloads to Sonarr's episodes (by air date, episode number or guest) and imports them, automatically for confident matches if you like.
- New in 1.3.0: a YouTube bot check or rate limit only pauses YouTube work; recipes, archive.org and other sites keep running. Videos you picked keep their place and download when the pause ends.
- New in 1.3.0: the media server and phone notification Test buttons show results without leaving Settings, and source addresses typed without https:// get it added.
- 1.2.1: the Browse page stays on your tab (and page) across scans, hide/restore and reloads; scans show a status line, a busy Scan button and a dot on the tab being scanned.
- 1.2.1: the running version shows in the menu-bar menu, the web header and Settings.
- Add channels and playlists in the browser; per-source media profiles (MP4, MKV, MP3, M4A, fully editable).
- First check can be Index only, new videos only, newest N, or everything. Browse a source and download only the videos you pick.
- Option to "Monitor-only" to let you choose to download or not.
- yt-dlp installs and updates itself (SHA-256 verified, with rollback).
- Jellyfin and Audiobookshelf rescans, `.nfo` sidecars, thumbnails and channel covers.
- Login page for LAN use, Keychain-stored password, notifications for new downloads and errors.
- Backs off automatically when YouTube rate-limits or asks for a bot check.
- Browse tabs (Videos, Shorts, Live, Playlists, Ignored), hide videos you don't want, and download a tab's backlog on request.
- Download controls like SABnzbd: pause, temporary speed limit, weekly schedule, and a Pause Downloads item in the menu bar.
- Disk-space guard, activity log saved to disk, and backup/restore of your sources and settings.
- Optional per-source podcast feed, optional phone notifications (ntfy or Pushover), and "keep only the newest N videos".
- Settings page split into sections.
- Built-in updates: Check for YTArr Updates in the menu bar (Sparkle).

## Install
1. Download `YTArr.zip` from the release assets, unzip, and drag YTArr to Applications.
2. Open it. Right-click > Open the first time if Gatekeeper asks.
3. `brew install ffmpeg` (and `deno` if YouTube extraction asks for a JavaScript runtime).
4. Click the menu-bar icon > Open Web UI (http://localhost:8686).

Requires macOS 14 or later. Only for content you have the right to download.
