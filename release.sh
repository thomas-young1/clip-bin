#!/bin/bash
# Publishes a new version to GitHub Releases from this Mac.
#   ./release.sh 1.2.0             test, build, sign, publish
#   ./release.sh 1.2.0 --dry-run   everything except publishing
# The notes come from the version's section in CHANGELOG.md. The signing key is in this Mac's keychain.
set -euo pipefail
cd "$(dirname "$0")"
REPO=thomas-young1/clip-bin; ACCOUNT=clip-bin; U=dist/updates
V="${1:-}"; DRY="${2:-}"
die() { echo "✗ $*" >&2; exit 1; }
[[ "$V" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && ( -z "$DRY" || "$DRY" = --dry-run ) ]] || die "Usage: ./release.sh 1.2.0 [--dry-run]"

# Check everything that could stop a release before doing any slow work.
NOTES=$(awk -v v="$V" '/^## /{on=($2==v); next} on' CHANGELOG.md)
[[ "$NOTES" =~ [^[:space:]] ]] || die "Add a \"## $V\" section to CHANGELOG.md first"
gh auth status >/dev/null 2>&1 || die "Sign in first: gh auth login"
TAGS=$(gh release list -R "$REPO" --exclude-drafts --limit 3 --json tagName --jq '.[].tagName')
LAST=$(gh release list -R "$REPO" --exclude-drafts --json tagName,isLatest --jq '.[]|select(.isLatest).tagName')
[ "$LAST" != "v$V" ] || die "$V is already published"
[ -z "$LAST" ] || [ "$(printf '%s\n' "${LAST#v}" "$V" | sort -V | tail -1)" = "$V" ] || die "$V is older than ${LAST#v}"
if [ -z "$DRY" ]; then
  [ "$(git branch --show-current)" = main ] || die "Switch to main first"
  [ -z "$(git status --porcelain)" ] || die "Commit your changes first"
  git fetch -q origin main
  git merge-base --is-ancestor origin/main HEAD || die "GitHub has newer commits. Pull first"
fi
COMMIT=$(git rev-parse HEAD)

echo "Testing and building ${V}…"
scripts/fetch-tools.sh
LOGS=$(mktemp -d); trap 'rm -rf "$LOGS"' EXIT
./build.sh "$V" >"$LOGS/build" 2>&1 & B=$!
./test.sh >"$LOGS/offline" 2>&1 & O=$!
./test.sh live hd audio bad >"$LOGS/live" 2>&1 & L=$!
BAD=""
wait $B || BAD+=" build"; wait $O || BAD+=" offline"; wait $L || BAD+=" live"
for f in $BAD; do echo "--- $f"; cat "$LOGS/$f"; done
[ -z "$BAD" ] || die "Not released. Failed:$BAD"

echo "Signing…"
WANT=$(/usr/libexec/PlistBuddy -c "Print SUPublicEDKey" "dist/Clip Bin.app/Contents/Info.plist")
[ "$(vendor/sparkle/bin/generate_keys --account "$ACCOUNT" -p)" = "$WANT" ] || die "The keychain key doesn't match the app's"
mkdir -p "$U"
cp dist/Clip-Bin.zip "$U/"
printf '%s\n' "$NOTES" > "$U/Clip-Bin.md"
# With recent versions at hand, Sparkle makes small updates holding only what changed.
for T in $TAGS; do gh release download "$T" -R "$REPO" -p Clip-Bin.zip -O "$U/old-$T.zip"; done
vendor/sparkle/bin/generate_appcast --account "$ACCOUNT" --embed-release-notes --maximum-versions 1 \
  --download-url-prefix "https://github.com/$REPO/releases/download/v$V/" "$U"
for need in "<sparkle:version>$V</sparkle:version>" "releases/download/v$V/Clip-Bin.zip" "sparkle:edSignature="; do
  grep -qF "$need" "$U/appcast.xml" || die "The update feed is wrong: no $need"
done
FILES=("$U/Clip-Bin.zip" "$U/appcast.xml")
for d in "$U"/*.delta; do [ ! -e "$d" ] || FILES+=("$d"); done
du -h "${FILES[@]}"
[ -z "$DRY" ] || { echo "✓ Dry run finished. Nothing was published."; exit 0; }

echo "Publishing…"
git push -q origin "$COMMIT:refs/heads/main"
# GitHub creates the tag only when the release goes live, so a failed upload leaves nothing to undo.
gh release create "v$V" "${FILES[@]}" -R "$REPO" --target "$COMMIT" --title "Clip Bin $V" --notes "$NOTES"
git fetch -q origin "refs/tags/v$V:refs/tags/v$V"
echo "✓ Clip Bin $V is out"
