#!/bin/bash
# Downloads the programs that ship inside the app, at pinned versions, into vendor/.
# To upgrade one: change its version and SHA-256 (GitHub shows it beside each release file).
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/versions.sh
STAMP=$(cat scripts/versions.sh scripts/fetch-tools.sh | shasum -a 256)
if [ "$(cat vendor/.ready 2>/dev/null)" = "$STAMP" ]; then echo "Tools ready"; exit 0; fi
rm -f vendor/.ready
CACHE=vendor/downloads
mkdir -p "$CACHE"

get() { # url sha256 -> prints the path of the checked file
  local f="$CACHE/$2"
  if ! echo "$2  $f" | shasum -a 256 -c - >/dev/null 2>&1; then
    curl -fsSL --retry 3 -o "$f.part" "$1"
    echo "$2  $f.part" | shasum -a 256 -c - >/dev/null || { echo "Checksum mismatch: $1" >&2; rm -f "$f.part"; exit 1; }
    mv "$f.part" "$f"
  fi
  echo "$f"
}

GH=https://github.com
Y=$(get "$GH/yt-dlp/yt-dlp/releases/download/$YTDLP_VERSION/yt-dlp_macos" "$YTDLP_SHA")
F=$(get "$GH/jellyfin/jellyfin-ffmpeg/releases/download/v$FFMPEG_VERSION/jellyfin-ffmpeg_${FFMPEG_VERSION}_portable_macarm64-gpl.tar.xz" "$FFMPEG_SHA")
D=$(get "$GH/denoland/deno/releases/download/v$DENO_VERSION/deno-aarch64-apple-darwin.zip" "$DENO_SHA")
S=$(get "$GH/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz" "$SPARKLE_SHA")

rm -rf vendor/tools vendor/sparkle
mkdir -p vendor/tools vendor/sparkle
cp "$Y" vendor/tools/yt-dlp
tar xf "$F" -C vendor/tools ffmpeg ffprobe 2>/dev/null || tar xf "$F" -C vendor/tools ./ffmpeg ./ffprobe
unzip -qo "$D" deno -d vendor/tools
tar xf "$S" -C vendor/sparkle
chmod +x vendor/tools/*

# The app must be shareable and must not need anything installed on the user's Mac.
for t in ffmpeg ffprobe; do
  info=$("vendor/tools/$t" -version)
  if [[ $info == *--enable-nonfree* ]]; then echo "$t is a nonfree build and can't be shared" >&2; exit 1; fi
done
for t in vendor/tools/*; do
  if otool -L "$t" | grep '^	' | grep -vE '^	(/usr/lib/|/System/Library/)'; then echo "$t needs a library that isn't part of macOS" >&2; exit 1; fi
done
echo "$STAMP" > vendor/.ready
echo "Tools ready"
