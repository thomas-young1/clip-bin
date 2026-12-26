#!/bin/bash
# Signs dist/Clip-Bin.zip, writes the update feed and publishes a GitHub release. Run by release.yml.
set -euo pipefail
cd "$(dirname "$0")/.."
V="$1"; REPO="$GITHUB_REPOSITORY"; U=dist/updates
[ -n "$SPARKLE_PRIVATE_KEY" ] || { echo "SPARKLE_PRIVATE_KEY is missing" >&2; exit 1; }
rm -rf "$U" && mkdir -p "$U"
awk -v v="$V" '/^## /{on=($2==v); next} on' CHANGELOG.md > "$U/Clip-Bin.md"
grep -q '[^[:space:]]' "$U/Clip-Bin.md" || { echo "CHANGELOG.md has no section for $V" >&2; exit 1; }
cp dist/Clip-Bin.zip "$U/"
# Recent versions are needed to make small updates containing only what changed.
for T in $(gh release list -R "$REPO" --exclude-drafts --limit 3 --json tagName --jq '.[].tagName'); do
  [ "$T" = "v$V" ] || gh release download "$T" -R "$REPO" -p Clip-Bin.zip -O "$U/old-$T.zip" || true
done
printf '%s' "$SPARKLE_PRIVATE_KEY" | vendor/sparkle/bin/generate_appcast --ed-key-file - --embed-release-notes \
  --maximum-versions 1 --download-url-prefix "https://github.com/$REPO/releases/download/v$V/" "$U"
# Refuse to publish a feed that would strand people on their current version.
grep -q "<sparkle:version>$V</sparkle:version>" "$U/appcast.xml"
grep -q "releases/download/v$V/Clip-Bin.zip" "$U/appcast.xml"
grep -q 'sparkle:edSignature=' "$U/appcast.xml"
cat "$U/appcast.xml"
FILES=("$U/Clip-Bin.zip" "$U/appcast.xml"); for d in "$U"/*.delta; do [ -e "$d" ] && FILES+=("$d"); done
gh release create "v$V" "${FILES[@]}" -R "$REPO" --verify-tag --title "Clip Bin $V" --notes-file "$U/Clip-Bin.md"
