#!/bin/bash
# (round D1) run with sh (dash: no BASH_SOURCE) — handed to bash first
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# The project's release key (deploy/release.pub) installed as root's copy —
# the one fetch_release.sh checks every release with. Run by setup.sh.
#
#   deploy/release_key.sh                    installs it; the same key: nothing to do
#   deploy/release_key.sh --new-release-key  replaces a DIFFERENT installed key
#   deploy/release_key.sh --check [--new-release-key]
#                                            only says whether it would stop —
#                                            setup.sh asks FIRST, before it
#                                            changes anything (round E2)
#
# A different key is never replaced silently (round E1 — apt pins one key
# per source; a project announces a new one): without the flag it stops,
# showing both keys' ids.
set -euo pipefail
HERE="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null && pwd)"
TO=/usr/local/share/hoodride/release.pub
# (tests only: another place, no root)
[ -n "${HOODRIDE_TEST:-}" ] && TO="${HOODRIDE_KEY_TO:-$TO}"
FROM="$HERE/release.pub"
[ -r "$FROM" ] || { echo "release key: $FROM is missing — this copy of the project isn't whole"; exit 1; }
# (round E11 — minisign's format) a key's id is IN the key: bytes 2-9 of
# its second line, stored lowest first; the first line is free text.
# (Round E12) A file it can't be read from: "unreadable"
key_id() { local id; id="$(sed -n 2p "$1" 2>/dev/null | base64 -d 2>/dev/null | od -An -tx1 -j2 -N8 2>/dev/null | tr -d ' \n' | fold -w2 | tac | tr -d '\n' | tr a-f A-F)" || true; [ "${#id}" = 16 ] || id=unreadable; echo "$id"; }
CHECK=""; NEW=""
for arg in "$@"; do
  case "$arg" in
    --check) CHECK=1 ;;
    --new-release-key) NEW=1 ;;
    *) echo "usage: release_key.sh [--check] [--new-release-key]"; exit 2 ;;
  esac
done

# (round E4) its folder never a link: install would change whatever it
# points at (GNU install follows it)
[ ! -L "$(dirname "$TO")" ] || { echo "release key: $(dirname "$TO") is a link — not installed"; exit 1; }
if [ -e "$TO" ] && ! cmp -s "$FROM" "$TO"; then
  if [ -z "$NEW" ]; then
    echo "release key: the installed key ($(key_id "$TO")) isn't this version's ($(key_id "$FROM")) — left as is."
    echo "  Only if the project announced a new key: sudo bash $(printf '%q' "$HERE/setup.sh") --new-release-key"
    # (round E16 — TUF: a key change nobody announced is never trusted)
    echo "  Otherwise — no new key announced on the releases page: don't install it, report it (SECURITY.md)."
    exit 1
  fi
  [ -n "$CHECK" ] || echo "release key: $(key_id "$TO") replaced with $(key_id "$FROM")"
fi
[ -z "$CHECK" ] || exit 0
if [ -n "${HOODRIDE_TEST:-}" ]; then
  install -d -m 0755 "$(dirname "$TO")"
  install -m 0644 "$FROM" "$TO"
else
  install -d -o root -g root -m 0755 "$(dirname "$TO")"
  install -o root -g root -m 0644 "$FROM" "$TO"
fi
echo "release key: $(key_id "$TO")"
