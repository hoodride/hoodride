#!/bin/bash
# deploy/fetch_release.sh unpacking AS ROOT (round P13 — the updater's
# download runs as root): GNU tar keeps an archive's modes for root, setuid
# and setgid included; a release never leaves one behind. A throwaway key,
# a release served from a folder (file://), real minisign.
# Each case prints "case NAME: what happened".
# Usage (as root): unpack_cases.sh PROJECT MINISIGN
set -u
PROJ="$1"
[ "$(id -u)" = 0 ] || { echo "case unpack: not root — not run"; exit 0; }
M="${2:-$(command -v minisign || true)}"
[ -x "$M" ] || { echo "case unpack: no minisign — not run"; exit 0; }
R="$(mktemp -d)"
trap 'chmod -R u+rwX "${R:?}" 2>/dev/null; rm -rf "${R:?}"' EXIT
mkdir -p "$R/bin" "$R/tmp"; ln -s "$M" "$R/bin/minisign"
export PATH="$R/bin:$PATH"
C=1111111111111111111111111111111111111111
minisign -G -W -p "$R/key.pub" -s "$R/key.key" >/dev/null

v=2026.12.0; f="hoodride-$v.tar.gz"; app="$R/app"; dir="$R/served/v$v"
mkdir -p "$app/bin" "$app/lib/hoodride-$v" "$dir"
printf '#!/bin/sh\necho hoodride\n' > "$app/bin/hoodride"; chmod 0755 "$app/bin/hoodride"
printf '#!/bin/sh\n' > "$app/bin/helper"; chmod 4755 "$app/bin/helper"
mkdir -p "$app/lib/hoodride-$v/shared"; chmod 2775 "$app/lib/hoodride-$v/shared"
tar czf "$dir/$f" -C "$app" .
minisign -S -s "$R/key.key" -m "$dir/$f" -x "$dir/$f.minisig" -t "hoodride $v $f $C" >/dev/null

out="$(HOODRIDE_TEST=1 HOODRIDE_RELEASE_KEY="$R/key.pub" HOODRIDE_RELEASES="file://$R/served" TMPDIR="$R/tmp" \
  bash "$PROJ/deploy/fetch_release.sh" "$v" "$R/dest" "$C" 2>&1)"; code=$?
echo "case root_unpack: exit $code | helper=$(stat -c %a "$R/dest/bin/helper" 2>/dev/null || echo none) shared=$(stat -c %a "$R/dest/lib/hoodride-$v/shared" 2>/dev/null || echo none) | $(printf '%s' "$out" | tail -1)"
