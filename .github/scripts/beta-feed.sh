#!/bin/bash
# Publishes FILE as appcast-beta.xml on the "beta-feed" pre-release, the fixed address that
# YTArr reads when "Get Beta Updates" is on. Creates that pre-release the first time.
# Needs GH_TOKEN and GITHUB_REPOSITORY.
set -euo pipefail
FILE="$1"
[ "$(basename "$FILE")" = appcast-beta.xml ] || { cp "$FILE" appcast-beta.xml; FILE=appcast-beta.xml; }
if ! gh release view beta-feed --repo "$GITHUB_REPOSITORY" >/dev/null 2>&1; then
  gh release create beta-feed --repo "$GITHUB_REPOSITORY" --prerelease --target main \
    --title "Beta update feed" \
    --notes "Holds appcast-beta.xml, the update feed YTArr uses when Get Beta Updates is on. It always lists the newest pull-request build or release. Not an app download."
fi
gh release upload beta-feed "$FILE" --repo "$GITHUB_REPOSITORY" --clobber
