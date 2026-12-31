# YTArr

A Sonarr/Radarr-style manager for YouTube channels and playlists (and anything else yt-dlp supports).
Native Swift, no Docker. It runs a small web server; you add sources in the browser and it
downloads new videos on a schedule using media profiles.

## Concepts
- **Source**: a channel, playlist or URL to monitor (like a Sonarr series).
- **Profile**: how to download and name things (like a quality profile). Built in:
  Video 1080p MP4, Video best (MKV), Audio MP3, Podcast M4A. Fully editable (`-f` format, merge
  container, audio format, output template, metadata/thumbnail/subtitles, SponsorBlock, extra args).
- **First check** per source: *index only* (the default: list everything, download nothing, pick videos on the
  Browse page), *only new videos from now on* (existing videos are pre-marked as downloaded), *newest N*, or *everything*.
- Each source has its own yt-dlp download archive, so nothing is downloaded twice.
  Channels stop scanning at the first video already downloaded; playlists rely on the archive only.
- **yt-dlp self-updates**: the app installs the official standalone `yt-dlp_macos` (SHA-256 verified)
  into `~/Library/Application Support/YTArr/bin/`, then runs `yt-dlp --update-to <channel>` every N
  hours (default 24, stable/nightly/master selectable). A backup is kept and restored if an update
  breaks the binary. A yt-dlp you point to yourself or one from Homebrew is left for its owner to update.

## Run it
Requirements: macOS 14+, `brew install ffmpeg` (needed to merge streams and convert audio).
YouTube extraction may also want a JavaScript runtime in recent yt-dlp releases (`brew install deno`);
the engine adds `/opt/homebrew/bin` to the child PATH so it's found.

**Menu-bar app (recommended on the Mac mini):** create a macOS App target in Xcode, add
`MenuBarApp/YTArrMenuApp.swift`, add this folder as a local Swift package and link `YTArrCore`,
set `LSUIElement` = YES, App Sandbox OFF, sign with Developer ID. Menu: Open Web UI, Check All,
Update yt-dlp, Settings, Launch at Login, Quit. The Settings window (menu bar icon > Settings...) sets network access,
port, the web UI username and password (stored in the Keychain), and notifications; changes apply after a restart.

**Headless:** `swift build -c release` then `.build/release/ytarrd`. For the LAN:
`YTARR_BIND=0.0.0.0 YTARR_USER=... YTARR_PASSWORD=... ytarrd`. A launchd template is in `deploy/`.

Web UI: http://localhost:8686 (Sources, Profiles, Activity, Settings).

## Security notes
- Default bind is `127.0.0.1`. If you bind to the LAN, set a username and password. The web UI then shows a login page
  (like Sonarr's "Forms" option) and keeps you signed in with a cookie ("Remember me" = 30 days, otherwise until the
  browser closes; restarting YTArr signs everyone out). Five wrong attempts in a minute pause sign-in for the rest of it.
  Scripts can still send HTTP Basic with the same username and password (`/api/status`). The password and cookie travel
  in clear text over your LAN, so don't expose the port beyond it.
- The UI can run arbitrary yt-dlp arguments (extra args), which is effectively command execution for
  anyone who can log in. Keep the password strong and the port off the internet.

## Browsing and picking videos
A source's first check can be **Index only**: it lists everything, marks it all as already had (nothing downloads),
and later checks still grab new uploads. **Browse** on a source lists its videos (and a channel's playlists) with paging,
a title filter and checkboxes: *Download selected* fetches just those, and playlists can be added as their own sources.

## Monitor only
Tick **Monitor only (no auto-download)** on a source (it's also on the Add source form) and scheduled checks just look for
new uploads: they're added to the source's Browse page with a **new** badge, you get one notification, and nothing downloads
until you tick videos there and press *Download selected*. The first check lists everything without flagging it, so only
uploads after that show as new. Channels are checked by looking at the newest 100 videos. "Mark all as seen" clears the badges.
Switching a source back to normal makes it download new uploads again (the backlog stays marked as already had).

## Site recipes (pages yt-dlp doesn't handle)
Some shows only publish their audio on a web page: a page that lists episodes, and an episode page with an audio link.
A **site recipe** (Recipes tab) teaches YTArr to read such a site, and a source can use a recipe instead of yt-dlp:
- **Listing page**: the page with the newest episodes. Leave it blank to use each source's own URL, so one recipe
  serves every source on the same site. Placeholders: `{url}` (the source's URL), `{page}`, `{year}`, `{month}` (08),
  `{m}` (8), `{monthname}` (august), `{mon}` (aug), `{lastday}`. With a month placeholder a check reads this month's
  and last month's page.
- **Episode link pattern**: a regular expression for each episode's link on the listing page. Use a `(?<url>...)` group
  (or the first group); optional `(?<title>...)` and `(?<date>...)` groups fill in the Browse list.
- **Audio pattern**: where the audio is on the episode's page (blank = any .mp3/.m4a/.aac/.mp4 link). Tick
  **Every audio link is a part** for episodes split into several files. **Skip audio matching** drops excerpts.
- **Older pages**: a `{page}` or month template that **Find older episodes** (on the Browse page) walks back through, to
  list episodes you missed. Found episodes are only listed; tick them and press *Download selected*.
- **Test recipe** reads the listing, the first episode's page and an older page and shows what the recipe finds,
  without downloading anything. Use it after writing a recipe and whenever a site changes its layout.

Recipe sources download the audio directly (no yt-dlp), name files `<date> - <title>.<ext>`, and write title, album,
artist (the source's name), date, description and the episode picture into the file with ffmpeg. Everything else works as
for other sources: First check, Monitor only, Browse, max per check, keep last N, podcast feed, media server rescans and
notifications. If an episode's page has no audio yet, it is tried again on the next checks (up to 8). Recipe sources (like
all non-YouTube sources) keep running while YouTube downloads are paused by a rate limit. Recipes are stored in `state.json` only, not in the app.

## archive.org searches
Paste an archive.org search link (`https://archive.org/search?query=...`, filters such as media type are kept) as a
source's URL. YTArr lists the results through archive.org's search API (newest uploads first, up to 5,000) into the
Browse page, and downloads items with yt-dlp using the source's profile. First check, Monitor only, max per check and
the rest work as for YouTube sources, so new uploads that match the search come in on their own.

## Match to Sonarr
For shows whose uploads are named by air date, broadcast number or guests instead of S01E02 (common on archive.org):
add Sonarr's address and API key under Settings > Media servers, then pick the **Sonarr series** on the source.
**Match to Sonarr** (Browse page) lists the source's downloaded video files with the episode each one matches and how
sure it is: a broadcast number ("No 83", counted in air-date order), S01E02 in the name, a written or numeric air date,
or guest/title words within the year in the name. Nothing changes until you tick files and press **Rename selected**:
the video and its sidecars become `Show - S01E02 - Title.ext`, and Sonarr is asked to import them (Move).
Low-confidence matches start unticked. **Rename and import after each download** (on the source) does this for
high-confidence matches only; anything else waits on the Match to Sonarr page.

## YouTube rate limits
Downloads are paced (a pause between requests and between videos, set in Settings). If YouTube still starts refusing
("rate-limited by YouTube", or a "not a bot" check), YTArr stops the run at once and pauses all YouTube work for 60 minutes
(30 for a bot check) instead of failing through every remaining video, which only makes the block last longer. Each stop in
a row waits twice as long, up to 4 hours, until a video comes through again or a day passes. The log says what was
running when YouTube refused.
The header shows "Paused until ...", the source stays due, and checks resume by themselves. Sources that don't use YouTube (site recipes, archive.org, other sites) keep running. Anything that didn't finish
isn't marked as downloaded. Videos you picked on the Browse page that hadn't downloaded yet are kept (even across a
restart) and download by themselves when the pause ends. Age-restricted, private, members-only and removed videos don't
cause a pause: they are skipped, named in the log, and not kept for later. A browser-cookies setting (Settings) helps with bot checks.

Upload dates are looked up in the background, five videos every 10 minutes, and not at all for 6 hours after YouTube refuses
something. Videos listed without a title go first, because YouTube lists private and deleted videos that way: Browse then says why
("private", "removed", "unavailable"). Untick **Look up upload dates in the background** (Settings) to do without all this. The "First check" choice
only applies once per source: **Everything** downloads the whole channel, so use **Index only** for big channels and
pick videos on the Browse page.

## Where files go
Each source has a **Folder** (blank = library root / profile name; any full path or `~/...` works, so a source can
write straight into a Jellyfin or Audiobookshelf library folder). The profile's file name template adds subfolders inside it.

## Jellyfin and Audiobookshelf
Settings > Media servers takes each server's address and API key/token (use **Test saved media server connections**
after saving). The libraries are read live from the servers, and each source picks which one to refresh; after a source
downloads something, YTArr asks that library to rescan. Audiobookshelf's token must belong to an admin to trigger scans.
The keys are stored in plain text in `state.json`, like the web password; keep that file private.
Note: plain `http://` to a LAN address is fine, but macOS App Transport Security can block plain http to a custom
domain name from the menu-bar app (use the IP, a `.local` name, or https).

## Tunarr channels that stream from YouTube
[Tunarr](https://tunarr.com) can play YouTube videos on its channels without a local file ("remote streams"). YTArr can fill
in the list: a source's videos become a **Tunarr playlist**, in the order you choose, and stay up to date.

1. In Tunarr: set the yt-dlp path (Settings > FFmpeg > Remote Stream Tools), and turn on **Use ErsatzTV next Backend** for
   each channel that will play these videos (channel > Streaming). Tunarr can't play remote streams without it.
2. In YTArr: add Tunarr's address under Settings > Media servers, and press Test.
3. On a source: give it a **Tunarr playlist** name, an order (oldest first, newest first, as listed on YouTube, or shuffled)
   and, if you like, a pattern the titles must match. **Monitor only** fits best, so new uploads are added and not downloaded.
4. In Tunarr: schedule the playlist in a slot. With **Rebuild each cycle** on, the channel picks up later changes by itself.

To play videos in blocks, use one source per block: a YouTube playlist can be its own source (Browse > Playlists).

After each check YTArr sends only what changed; adding videos to Tunarr doesn't contact YouTube. Ignored videos, and ones known to
be age-restricted, private, members only or removed, are left out, and so are videos whose length isn't known yet. A channel is
listed in full once a week to drop videos that are gone. If a playlist would suddenly lose more than a quarter of its videos,
it is left alone until you press **Send to Tunarr** on the Browse page.

YTArr only writes to playlists it made and never deletes anything in Tunarr. Videos that drop out of a playlist stay under
Library > Remote Streams there, and so does the playlist itself if you clear the name or remove the source. Tunarr asks YouTube
for each video when it plays, from the same connection as YTArr, and doesn't know when YTArr is paused by a rate limit.

## Big backlogs
**Max downloads per check** (on the source) caps how many videos one check downloads. The rest follow on later checks,
so a backlog trickles in instead of hammering YouTube. With a cap, each check looks through the whole channel (it can't
stop at the first video it already has), so use a longer "Check every" for very large channels.

## Show covers and tags
**Save channel picture as cover.jpg** (on the source) fetches the channel's picture once and saves it as `cover.jpg`
in the folder each download lands in, unless one is already there. Audiobookshelf and Jellyfin show it for that folder.
**Refresh channel cover** on the Browse page replaces it. It needs a channel source (a `youtube.com/@name` URL).
Profiles also have **Album tag** and **Artist tag** (yt-dlp templates, no colons); the two audio profiles use the
channel name for both, which is what Audiobookshelf groups podcast episodes by.

## Metadata
Every built-in profile embeds yt-dlp's metadata (title, uploader, date, description) in the file's tags. Video profiles
can also **save the thumbnail as a .jpg** and write a **Jellyfin .nfo** (`movie` for Movies / Home Videos libraries,
`episode` for TV Shows libraries) holding the title, description, date and channel. Audio profiles embed the thumbnail
as cover art. The two built-in video profiles have the .jpg and a `movie` .nfo on by default.

## State
`~/Library/Application Support/YTArr/state.json` (settings, profiles, sources, history), `archives/` and `catalogs/`
(the Browse lists). If state.json can't be read, a `.corrupt-<timestamp>` copy is kept before a fresh one is created.

## Status
`swift test` covers argument building, URL normalisation, form parsing, .nfo output and loading older state files.
Not built yet: web-UI add-from-URL title lookup, a calendar/"wanted" view, notifications, per-source progress history.

## Security notes
- The web UI rejects cross-site form posts (Origin/Host check). When bound to loopback it also rejects non-loopback Host headers (DNS rebinding).
- Extra yt-dlp args cannot use `--exec*`, `--config-locations`, `--plugin-dirs`, `--netrc-cmd` or `--use-postprocessor`; they are silently dropped.
- Menu bar > Settings sets LAN access, port and password. The password lives in the Keychain. LAN access is refused without a password. Changes apply after a restart.
- Scripts that POST to the UI must send an `Origin` header matching the Host.

## Prerequisites on the Mac mini
`brew install ffmpeg` (needed for mp3 and merging). Recent yt-dlp may also want a JS runtime for YouTube: `brew install deno`.
