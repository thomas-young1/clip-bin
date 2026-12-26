#!/bin/bash
# ./test.sh                 offline tests
# ./test.sh live [cases]    real downloads (hd, hd60, uhd, audio, bad, playlist, cancel)
set -euo pipefail
cd "$(dirname "$0")"
scripts/fetch-tools.sh
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
SRC=(); for f in Sources/*.swift; do case $f in */App.swift|*/Updater.swift) ;; *) SRC+=("$f");; esac; done
swiftc -swift-version 5 -target arm64-apple-macosx15.0 "${SRC[@]}" Tests/main.swift -o "$WORK/enginetest"
# A bare environment and a throwaway home folder: nothing installed on this Mac can help or be touched.
run() { mkdir -p "$WORK/home-$1" "$WORK/$1"; env -i HOME="$WORK/home-$1" CFFIXED_USER_HOME="$WORK/home-$1" PATH=/usr/bin:/bin TMPDIR="${TMPDIR:-/tmp}" \
  CLIPBIN_TOOLS="$PWD/vendor/tools" "$WORK/enginetest" "$1" "$WORK/$1"; }
# Parts are independent, so they run side by side; output is shown part by part.
if [ "${1:-}" = live ]; then shift; PARTS=("$@"); [ $# -gt 0 ] || PARTS=(hd audio bad playlist cancel)
else PARTS=(convert rest); fi
PIDS=(); for p in "${PARTS[@]}"; do run "$p" > "$WORK/$p.log" 2>&1 & PIDS+=($!); done
STATUS=0; for i in "${!PARTS[@]}"; do
  wait "${PIDS[$i]}" || STATUS=1
  echo "== ${PARTS[$i]}"; cat "$WORK/${PARTS[$i]}.log"
done
exit $STATUS
