#!/bin/bash
# (round D1) run with sh (dash: no BASH_SOURCE) — handed to bash first
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# Download a released version from GitHub, check it was signed with the
# project's key, and unpack it into a new folder (deploy.sh VERSION):
#
#   deploy/fetch_release.sh 2026.12.0 /opt/hoodride/releases/NEW COMMIT
#
# COMMIT: the commit the project here is at (git rev-parse HEAD).
# The key it trusts is the one setup.sh installed (root's,
# /usr/local/share/hoodride/release.pub) — never one that came with the
# download. The signature also names the version, the file and the commit
# it was built from (minisign's trusted comment, signed with them): another
# version's file, renamed, is refused — and so is a release built from
# another commit than the one whose scripts install it (round E2 — TUF's
# mix-and-match). Unpacked beside the folder (FOLDER.part) and renamed to it only
# once all of it checks out: an interrupted run leaves no half release.
set -euo pipefail
V="${1:-}"; DEST="${2:-}"; COMMIT="${3:-}"
[ -n "$DEST" ] && [[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] ||
  { echo "usage: fetch_release.sh VERSION FOLDER COMMIT"; exit 2; }
# a version is YEAR.MONTH.COUNT, like 2026.12.0 (owner, 2026-12-22)
[[ "$V" =~ ^20[0-9]{2}\.(1[0-2]|[1-9])\.(0|[1-9][0-9]*)$ ]] ||
  { echo "fetch: \"$V\" isn't a version (like 2026.12.0)"; exit 2; }
[ ! -e "$DEST" ] && [ ! -e "$DEST.part" ] || { echo "fetch: $DEST already exists"; exit 2; }
# (round E9) releases are built for x86-64 (GitHub's ubuntu-24.04 runner):
# another processor is refused here, never after a switch that can't start
[ "$(uname -m)" = x86_64 ] ||
  { echo "fetch: releases are built for x86-64 (amd64) servers — this one is $(uname -m)"; exit 1; }

KEY=/usr/local/share/hoodride/release.pub
FROM=https://github.com/hoodride/hoodride/releases/download
PROTO="=https"
# (tests only — round E1: a key or a source left set by mistake never
# changes what a deploy trusts)
if [ -n "${HOODRIDE_TEST:-}" ]; then
  KEY="${HOODRIDE_RELEASE_KEY:-$KEY}"; FROM="${HOODRIDE_RELEASES:-$FROM}"; PROTO="=https,file"
fi
command -v minisign >/dev/null ||
  { echo "fetch: minisign isn't installed — run first: sudo bash deploy/setup.sh"; exit 1; }
[ -r "$KEY" ] ||
  { echo "fetch: the project's key ($KEY) isn't installed — run first: sudo bash deploy/setup.sh"; exit 1; }

F="hoodride-$V.tar.gz"
REPORT=" — don't install it: report it (SECURITY.md)"
WORK="$(mktemp -d)"
# (round E8) its own .part made writable first: a file whose folders only
# their owner may read (0500) can't otherwise be removed. (Round E9) Only
# a .part THIS run made — never one another run is filling meanwhile
made=""
trap 'rm -rf "$WORK"; [ -z "$made" ] || { chmod -R u+rwX "$DEST.part" 2>/dev/null || true; rm -rf "$DEST.part"; }' EXIT
for file in "$F" "$F.minisig"; do
  # (curl's own advice) a time limit to connect, and a stalled download
  # (under 1 KB/s for a minute) given up — never a deploy hanging while it
  # holds the deploy lock: 30 minutes a try (--max-time starts again on
  # each retry), and no retry begun after 30 minutes (--retry-max-time —
  # round E7); HTTPS only, redirects included
  curl -fsSL --proto "$PROTO" --proto-redir "$PROTO" --connect-timeout 30 \
    --speed-limit 1024 --speed-time 60 --max-time 1800 --retry 3 --retry-max-time 1800 \
    -o "$WORK/$file" "$FROM/v$V/$file" ||
    { echo "fetch: couldn't download $file of version $V — nothing changed."
      # (round E13) the next step said: a tag comes before its release
      echo "  Is version $V on https://github.com/hoodride/hoodride/releases yet (a version's tag comes before its release)? If it is: check this server's connection, then run the same command again."
      exit 1; }
done

# minisign prints the trusted comment only once the signature holds
said="$(minisign -V -p "$KEY" -m "$WORK/$F" -x "$WORK/$F.minisig" 2>&1)" ||
  { echo "fetch: $F isn't signed with the project's key — not installed."
    # (round E13) a download damaged on the way says the same: once more, then report
    echo "  Run the same command again (a download damaged on the way looks the same). If it says this again: don't install it — report it (SECURITY.md)."
    exit 1; }
grep -qxF "Trusted comment: hoodride $V $F $COMMIT" <<<"$said" ||
  { echo "fetch: $F was signed for something else ($(grep '^Trusted comment:' <<<"$said" || true)) — not installed."
    # (round E14) the next step said
    echo "  Signed by the project, but not for this version and commit$REPORT."; exit 1; }

# (round E14) never another run's FOLDER.part, made meanwhile: not taken over.
# (Round E15 — facts, not reasons) said so only when it IS there; any other
# failure (no space, no permission) in mkdir's own words
if ! err="$(mkdir "$DEST.part" 2>&1)"; then
  if [ -e "$DEST.part" ]; then
    echo "fetch: $DEST.part appeared meanwhile — not installed; run the same command again"
  else
    echo "fetch: couldn't make $DEST.part — not installed: ${err#mkdir: }"
  fi
  exit 1
fi
made=1
tar xzf "$WORK/$F" -C "$DEST.part" --no-same-owner ||
  { echo "fetch: $F didn't unpack — not installed."
    echo "  Check the free space (df -h $(printf '%q' "$(dirname "$DEST")")), then run the same command again."; exit 1; }
# readable by the app's user, written by no one else — whatever the modes
# in the file (GNU tar keeps them, less this user's umask); set before the
# checks below, so a refused release is always removed whole (round E8)
chmod -R u+rwX,go+rX,go-w "$DEST.part"
[ -x "$DEST.part/bin/hoodride" ] && [ -d "$DEST.part/lib/hoodride-$V" ] ||
  { echo "fetch: $F isn't Hood Ride $V — not installed."
    echo "  Signed with the project's key, yet not this version's release$REPORT."; exit 1; }
# (round E4) the commit it was built from — checked above — kept with it:
# the next deploy tells newer from older by it (commit_check.sh). Never
# written through a link the file might carry (round E6 — CERT POS01-C)
rm -f "$DEST.part/COMMIT"
printf '%s\n' "$COMMIT" > "$DEST.part/COMMIT"
chmod 0644 "$DEST.part/COMMIT"
# (round E9 — GNU mv -T) renamed to FOLDER, never moved inside one that
# appeared meanwhile; (round E10 — rename(2)) nor over an empty one
[ ! -e "$DEST" ] || { echo "fetch: $DEST appeared meanwhile — not installed"; exit 1; }
mv -T "$DEST.part" "$DEST"
# (round E16) renamed: FOLDER.part is no longer this run's — never removed at exit
made=""
echo "fetch: Hood Ride $V, signed with the project's key"
