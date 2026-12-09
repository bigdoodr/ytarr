#!/bin/bash
# Prints the next version after the newest vX.Y.Z tag. Usage: next-version.sh patch|minor|major
set -euo pipefail
LAST="$(git tag --list 'v[0-9]*.[0-9]*.[0-9]*' --sort=-v:refname | head -1)"
LAST="${LAST#v}"; LAST="${LAST:-0.0.0}"
IFS=. read -r MA MI PA <<<"$LAST"
case "${1:-patch}" in
  major) echo "$((MA + 1)).0.0" ;;
  minor) echo "$MA.$((MI + 1)).0" ;;
  *) echo "$MA.$MI.$((PA + 1))" ;;
esac
