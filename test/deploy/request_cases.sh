#!/bin/bash
# The Update request is always removed — whatever the app put there (round
# P9: as the app's own user, a folder tree it locked could never be removed:
# the button, sudo hoodride-update and setup.sh's recovery all stuck). The
# standard spool layout (a root-owned parent, the user's own folder under
# it): root removes entries there, and GNU rm -rf never follows a link.
# Each removal line — the unit's ExecStartPre, update.sh's, setup.sh's —
# read from its file and RUN as root against a request the app's user
# ("nobody") made as hard to remove as it can.
# Each case prints "case NAME: what is left".
# Usage (as root): request_cases.sh PROJECT
set -u
PROJ="$1"
[ "$(id -u)" = 0 ] || { echo "case request: not root — not run"; exit 0; }
R="$(mktemp -d)"
trap 'chmod -R u+rwX "$R" 2>/dev/null; rm -rf "${R:?}"' EXIT
chmod 755 "$R"
D="$R/app"; REQ="$D/update-request"

plant() {
  rm -rf "${D:?}"; mkdir -p "$D"; chown nobody "$D"
  printf 'root file before' > "$R/target"; chmod 644 "$R/target"
  case "$1" in
    # a folder tree locked by its owner
    locked) runuser -u nobody -- sh -c "mkdir -p '$REQ/in'; touch '$REQ/in/x'; chmod 0500 '$REQ/in' '$REQ'" ;;
    # a link to a root file: the link goes, never the file
    link) runuser -u nobody -- ln -s "$R/target" "$REQ" ;;
    # a plain empty file, as the app makes it
    plain) runuser -u nobody -- touch "$REQ" ;;
    # (round P10) a pipe; a socket; a tree 300 deep; a link INSIDE a folder
    fifo) runuser -u nobody -- mkfifo "$REQ" ;;
    socket) runuser -u nobody -- python3 -c "import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])" "$REQ" ;;
    deep) runuser -u nobody -- sh -c "d='$REQ'; for i in \$(seq 300); do d=\$d/d; done; mkdir -p \$d" ;;
    inner) runuser -u nobody -- sh -c "mkdir '$REQ'; ln -s '$R/target' '$REQ/a'" ;;
  esac
}
left() { echo "$([ -e "$REQ" ] || [ -L "$REQ" ] && echo LEFT || echo gone) target=$(cat "$R/target" 2>/dev/null || echo GONE)"; }

# (the app's user is "nobody" here, wherever a line names hoodride)
app() { sed "s|/var/lib/hoodride/update-request|$REQ|g; s|\"\$REQUEST\"|'$REQ'|g; s|hoodride|nobody|g"; }
# (systemd's own prefix characters — "-": a failure ignored — are its, not
# the command's: taken off as systemd does)
unit="$(sed -n 's/^ExecStartPre=[-@:+!]*//p' "$PROJ/deploy/hoodride-update.service" | app)"
upd="$(grep -E 'rm -rf -- "\$REQUEST"' "$PROJ/deploy/update.sh" | head -1 | sed 's/^ *//' | app)"
setup="$(grep -E '^(runuser -u hoodride -- )?rm -rf -- /var/lib/hoodride/update-request( \|\| .*)?$' "$PROJ/deploy/setup.sh" | head -1 | app)"
# (round P14) …and the boot-time one: setup.sh's tmpfiles.d line, RUN by
# systemd-tmpfiles --remove as boot runs it (skipped, and said, without it)
rule="$(sed -n "s/^printf '\\([A-Za-z][A-Za-z!+-]* [^\\]*\\)\\\\n' > \\/etc\\/tmpfiles.d\\/hoodride-update.conf$/\\1/p" "$PROJ/deploy/setup.sh" | app)"
tmp=""
if [ -n "$rule" ] && command -v systemd-tmpfiles >/dev/null 2>&1; then
  printf '%s\n' "$rule" > "$R/t.conf"
  tmp="systemd-tmpfiles --remove '$R/t.conf'"
elif [ -z "$rule" ]; then
  echo "case tmp_line: missing"
else
  echo "case tmp: no systemd-tmpfiles — not run"
fi
for name in unit upd setup tmp; do
  [ "$name" = tmp ] && [ -z "$tmp" ] && continue
  cmd="${!name}"
  [ -n "$cmd" ] || { echo "case ${name}_line: missing"; continue; }
  for kind in locked link plain fifo socket deep inner; do
    plant "$kind"
    # (round P11) nothing planted: said — never a removal "proven" on nothing
    [ -e "$REQ" ] || [ -L "$REQ" ] || { echo "case ${name}_$kind: NOT PLANTED"; continue; }
    # (round P14: limited — a removal line that started READING the request
    # would block on a pipe: said, never a hang)
    timeout -k 5 20 bash -c "$cmd" >/dev/null 2>&1; rc=$?
    if [ "$rc" = 124 ] || [ "$rc" = 137 ]; then echo "case ${name}_$kind: TIMED OUT"; continue; fi
    echo "case ${name}_$kind: $(left)"
  done
done
