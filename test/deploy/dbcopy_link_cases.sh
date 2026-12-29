#!/bin/bash
# db_copy.sh never made to read or write through a link (round P6 — CERT
# POS01-C, CWE-59): the app's folder is the app's to write, and the Update
# button lets the app start a rollback — a link it planted must never make
# root read a file the app can't (its copy later put back as the app's) or
# write one the app can't.
#
# Run as a plain user: links refused (snapshot) / removed first (restore).
# Run as root (ROOT=1): the files in the app's folder read and written AS
# THE APP'S USER (HOODRIDE_APP_USER — here "nobody"): even a link swapped
# in after the check gains nothing.
# Each case prints "case NAME: what happened".
# Usage: dbcopy_link_cases.sh PROJECT
set -u
PROJ="$1"
R="$(mktemp -d)"
trap 'rm -rf "${R:?}"' EXIT
chmod 755 "$R"
DB="$PROJ/deploy/db_copy.sh"
TAG=20261111-090000
# (B5: restore asks systemctl whether the app is stopped — it is, here)
printf '#!/bin/bash\necho inactive\n' > "$R/sc"; chmod 755 "$R/sc"
export HOODRIDE_SYSTEMCTL="$R/sc"

fresh() {
  rm -rf "${R:?}/db" "${R:?}/copies" "${R:?}/secret" "${R:?}/target"
  mkdir -p "$R/db" "$R/copies"
  printf 'only root reads this' > "$R/secret"; chmod 600 "$R/secret"
  printf 'root file before' > "$R/target"; chmod 644 "$R/target"
  if [ "${ROOT:-}" = 1 ]; then chown nobody "$R/db"; fi
}
run() {
  HOODRIDE_DB_DIR="$R/db" HOODRIDE_DB_COPIES="$R/copies" HOODRIDE_DB_FREE_BYTES=999999999 \
    HOODRIDE_APP_USER=nobody bash "$DB" "$@" 2>&1
}
as_app() { if [ "${ROOT:-}" = 1 ]; then runuser -u nobody -- "$@"; else "$@"; fi; }

# 1. the database a link to a file the app can't read: never copied
fresh
ln -s "$R/secret" "$R/db/hoodride.db"
out="$(run snapshot $TAG)"; code=$?
got="$(cat "$R/copies/$TAG/hoodride.db" 2>/dev/null || echo none)"
echo "case snapshot_link: exit $code | copy=$got | $(printf '%s' "$out" | tail -1)"

# 2. a link planted at the staging name: the root file it names untouched,
#    the database put back as a plain file
fresh
printf 'good' | as_app tee "$R/db/hoodride.db" >/dev/null
run snapshot $TAG >/dev/null
printf 'changed' | as_app tee "$R/db/hoodride.db" >/dev/null
as_app ln -s "$R/target" "$R/db/.restoring-hoodride.db"
out="$(run restore $TAG)"; code=$?
echo "case restore_link: exit $code | target=$(cat "$R/target") | db=$(cat "$R/db/hoodride.db") plain=$([ -L "$R/db/hoodride.db" ] && echo no || echo yes) | $(printf '%s' "$out" | tail -1)"

# 3. (root only) the put-back database is the app's: its owner, its mode
if [ "${ROOT:-}" = 1 ]; then
  fresh
  printf 'good' | as_app tee "$R/db/hoodride.db" >/dev/null
  as_app chmod 640 "$R/db/hoodride.db"
  run snapshot $TAG >/dev/null
  printf 'changed' | as_app tee "$R/db/hoodride.db" >/dev/null
  run restore $TAG >/dev/null; code=$?
  echo "case restore_owner: exit $code | $(stat -c '%U %a' "$R/db/hoodride.db") | $(cat "$R/db/hoodride.db")"
fi

# 4. (round P7) a pipe in a database file's place: refused at once, never
#    an update waiting on it
fresh
printf 'good' | as_app tee "$R/db/hoodride.db" >/dev/null
as_app mkfifo "$R/db/hoodride.db-wal"
out="$(timeout 20 bash -c 'HOODRIDE_DB_DIR="$1/db" HOODRIDE_DB_COPIES="$1/copies" HOODRIDE_DB_FREE_BYTES=999999999 HOODRIDE_APP_USER=nobody bash "$2" snapshot "$3" 2>&1' _ "$R" "$DB" "$TAG")"; code=$?
echo "case snapshot_fifo: exit $code | $(printf '%s' "$out" | tail -1 | sed "s|$R|R|")"

# 5. (round P7) special bits (setuid/setgid) never carried onto a copy or
#    back: the permission bits alone
fresh
printf 'good' | as_app tee "$R/db/hoodride.db" >/dev/null
as_app chmod 2750 "$R/db/hoodride.db" 2>/dev/null || as_app chmod 0750 "$R/db/hoodride.db"
run snapshot $TAG >/dev/null
printf 'changed' | as_app tee "$R/db/hoodride.db" >/dev/null
run restore $TAG >/dev/null; code=$?
echo "case special_bits: exit $code | copy=$(stat -c %a "$R/copies/$TAG/hoodride.db") db=$(stat -c %a "$R/db/hoodride.db")"

# 6. (round P7) a database file the app's user can't read: refused, and the
#    half-made copy removed (as root: a root-only file — read AS THE APP,
#    never by root; as a plain user: one with no permissions)
fresh
printf 'good' | as_app tee "$R/db/hoodride.db" >/dev/null
printf 'wal' > "$R/db/hoodride.db-wal"; chmod 000 "$R/db/hoodride.db-wal"
[ "${ROOT:-}" = 1 ] && chmod 600 "$R/db/hoodride.db-wal"
out="$(run snapshot $TAG)"; code=$?
echo "case snapshot_unreadable: exit $code | left=$([ -e "$R/copies/$TAG" ] && echo yes || echo no) | $(printf '%s' "$out" | tail -1)"
chmod 600 "$R/db/hoodride.db-wal" 2>/dev/null

# 7. (round P7) a link to nothing in the database's place: refused — never
#    a copy of "no database" (putting that back would delete it)
fresh
ln -s "$R/nowhere" "$R/db/hoodride.db"
out="$(run snapshot $TAG)"; code=$?
echo "case snapshot_dangling: exit $code | $(printf '%s' "$out" | tail -1 | sed "s|$R|R|")"

# 8. (round P7) the database put back with its own permission bits — the
#    copy's, whatever they were
fresh
printf 'good' | as_app tee "$R/db/hoodride.db" >/dev/null
as_app chmod 604 "$R/db/hoodride.db"
run snapshot $TAG >/dev/null
printf 'changed' | as_app tee "$R/db/hoodride.db" >/dev/null
as_app chmod 640 "$R/db/hoodride.db"
run restore $TAG >/dev/null; code=$?
echo "case restore_mode: exit $code | $(stat -c %a "$R/db/hoodride.db") | $(cat "$R/db/hoodride.db")"

# ---- (round P8) the swaps AFTER the checks — made at a fixed moment by
# stand-ins on PATH (a race made exact): what each later protection holds
mkdir -p "$R/bin"; chmod 755 "$R/bin"
runp() {
  PATH="$R/bin:$PATH" HOODRIDE_DB_DIR="$R/db" HOODRIDE_DB_COPIES="$R/copies" HOODRIDE_DB_FREE_BYTES=999999999 \
    HOODRIDE_APP_USER=nobody timeout 20 bash "$DB" "$@" 2>&1
}

# 9. the -wal swapped for a pipe right after its size was taken: never
#    waited on (read without waiting), and never a finished copy holding an
#    empty -wal (checked again once read)
fresh; rm -f "${R:?}/bin/"*
printf 'good' | as_app tee "$R/db/hoodride.db" >/dev/null
printf 'wal' | as_app tee "$R/db/hoodride.db-wal" >/dev/null
cat > "$R/bin/stat" <<EOF
#!/bin/bash
if [ "\$*" = "-c %s $R/db/hoodride.db-wal" ]; then
  rm -f "${R:?}/db/hoodride.db-wal"; mkfifo -m 666 "${R:?}/db/hoodride.db-wal"; echo 3; exit 0
fi
exec /usr/bin/stat "\$@"
EOF
chmod 755 "$R/bin/stat"
out="$(runp snapshot $TAG)"; code=$?
echo "case swap_fifo: exit $code | complete=$([ -e "$R/copies/$TAG/complete" ] && echo yes || echo no) | $(printf '%s' "$out" | tail -1 | sed "s|$R|R|")"

# 10. a link planted at the staging name right after it was removed: never
#     written through (only ever a NEW file there)
fresh; rm -f "${R:?}/bin/"*
# (writable by the app's user too: only "a NEW file only" protects it)
chmod 666 "$R/target"
printf 'good' | as_app tee "$R/db/hoodride.db" >/dev/null
runp snapshot $TAG >/dev/null
printf 'changed' | as_app tee "$R/db/hoodride.db" >/dev/null
cat > "${R:?}/bin/rm" <<EOF
#!/bin/bash
/bin/rm "\$@"; rc=\$?
for a in "\$@"; do case "\$a" in *.restoring-hoodride.db) ln -s "$R/target" "\$a" ;; esac; done
exit \$rc
EOF
chmod 755 "${R:?}/bin/rm"
out="$(runp restore $TAG)"; code=$?
echo "case swap_link: exit $code | target=$(cat "$R/target") | db=$(cat "$R/db/hoodride.db") | $(printf '%s' "$out" | tail -1)"
rm -f "${R:?}/bin/"*

# 11. (round P9) the copy killed part way (SIGKILL — its cleanup can't run):
#     the half copy marked unsettled from the start, so it never takes a
#     settled copy's place in "keep the newest N" — only age removes it
#     (as the plain user only: there the copy's own reader may kill it)
if [ "${ROOT:-}" != 1 ]; then
fresh; rm -f "${R:?}/bin/"*
printf 'good' | as_app tee "$R/db/hoodride.db" >/dev/null
cat > "$R/bin/dd" <<'EOF'
#!/bin/bash
# the first read of the copy: the whole db_copy run killed there
# (round P10: its parent — this run's own db_copy, never another's)
kill -KILL "$PPID"; exit 1
EOF
chmod 755 "$R/bin/dd"
( runp snapshot $TAG >/dev/null ) 2>/dev/null; code=$?
echo "case killed_copy: exit $code | complete=$([ -e "$R/copies/$TAG/complete" ] && echo yes || echo no) unsettled=$([ -e "$R/copies/$TAG/unsettled" ] && echo yes || echo no)"
rm -f "${R:?}/bin/"*
fi

# 12. (round P9) the -wal grown after its size was taken (5 MB more): the
#     copy reads only the size checked — a copy that differs, refused —
#     never 5 MB more onto root's disk
fresh; rm -f "${R:?}/bin/"*
printf 'good' | as_app tee "$R/db/hoodride.db" >/dev/null
printf 'wal' | as_app tee "$R/db/hoodride.db-wal" >/dev/null
cat > "$R/bin/stat" <<STANDIN
#!/bin/bash
if [ "\$*" = "-c %s $R/db/hoodride.db-wal" ]; then
  head -c 5000000 /dev/zero >> "$R/db/hoodride.db-wal"; echo 3; exit 0
fi
exec /usr/bin/stat "\$@"
STANDIN
chmod 755 "$R/bin/stat"
out="$(runp snapshot $TAG)"; code=$?
echo "case swap_grow: exit $code | complete=$([ -e "$R/copies/$TAG/complete" ] && echo yes || echo no) | $(printf '%s' "$out" | tail -1)"
rm -f "${R:?}/bin/"*

