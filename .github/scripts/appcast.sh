#!/bin/bash
# Signs YTArr.zip for Sparkle and writes a one-item appcast.
# Usage: appcast.sh OUT.xml DOWNLOAD_URL BUILD DISPLAY_VERSION NOTES_URL
# Needs SPARKLE_ED_PRIVATE_KEY and GH_TOKEN in the environment. Exits 3 when there is no key (nothing written).
set -euo pipefail
OUT="$1"; URL="$2"; BUILD="$3"; SHOWN="$4"; NOTES="$5"
if [ -z "${SPARKLE_ED_PRIVATE_KEY:-}" ]; then echo "No SPARKLE_ED_PRIVATE_KEY secret; skipping appcast."; exit 3; fi
TOOLS="$RUNNER_TEMP/sparkle"
if [ ! -x "$TOOLS/bin/sign_update" ]; then
  mkdir -p "$TOOLS"
  (cd "$TOOLS" && gh release download --repo sparkle-project/Sparkle --pattern 'Sparkle-2*.tar.xz' && tar -xf Sparkle-2*.tar.xz)
fi
SIG="$(printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | "$TOOLS/bin/sign_update" --ed-key-file - "$GITHUB_WORKSPACE/YTArr.zip")"
echo "$SIG" | sed -E 's/sparkle:edSignature="[^"]+"/sparkle:edSignature="(hidden)"/'
cat > "$OUT" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschek.com/xml-namespaces/sparkle">
  <channel>
    <title>YTArr</title>
    <item>
      <title>Version $SHOWN</title>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$SHOWN</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <pubDate>$(date -u +"%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:releaseNotesLink>$NOTES</sparkle:releaseNotesLink>
      <enclosure url="$URL" type="application/octet-stream" $SIG/>
    </item>
  </channel>
</rss>
XML
