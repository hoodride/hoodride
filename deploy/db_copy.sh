#!/bin/bash
# The database's copy for each deploy (owner, 2026-11-11). Run by deploy.sh
# (as root, the app STOPPED — nothing writing, so a plain copy is exact):
#
#   db_copy.sh snapshot TAG   copy the database before the new version starts
#   db_copy.sh restore TAG    put that copy back (the new version failed:
#                             its database changes undone, the old version
#                             finds the database exactly as it left it) —
#                             a settled copy refused (round P26) unless
#                             restore --settled TAG
#   db_copy.sh settle TAG     its deploy ended well (live): the copy may be
#                             rotated out like any other
#   db_copy.sh prune N        keep the newest N settled copies (a copy whose
#                             deploy never ended well — cut off, or the
#                             database not put back — is never rotated out:
#                             only age removes it, below)
#   db_copy.sh prune-old D    remove every copy older than D days (finished
#                             or not) — D=13, daily by a timer and at each
#                             deploy: the privacy page says "we keep a copy
#                             of its database for up to 14 days" (13 + the
#                             day between runs; owner, 2026-12-06 — they're
#                             the server's only backups; with no deploy for
#                             months, the newest kept accounts deleted
#                             meanwhile for months)
#
# Why (reproduced 2026-11-11): database changes run when a version starts;
# a new version that changed the database and then failed was switched back
# FROM, but its changes stayed — the old version failed every sign-in.
#
# TAG is the release's name (YYYYMMDD-HHMMSS). A copy is used only if it
# finished (its "complete" list): a half-made copy is never put back. The
# -shm file is the database's scratch index, rebuilt on open: never copied.
set -euo pipefail
# names compared byte by byte, whatever the server's language (round 13)
export LC_ALL=C

DIR="${HOODRIDE_DB_DIR:-/var/lib/hoodride}"
COPIES="${HOODRIDE_DB_COPIES:-/var/lib/hoodride-copies}"
DB=hoodride.db
FILES=("$DB" "$DB-wal")
# (a test machine's stand-in: HOODRIDE_SYSTEMCTL — sudo's env_reset never
# lets it through to the root helper)
SYSTEMCTL="${HOODRIDE_SYSTEMCTL:-systemctl}"

fail() { echo "db_copy: $*" >&2; exit 1; }

tag_ok() { [[ "${1:-}" =~ ^[0-9]{8}-[0-9]{6}$ ]] || fail "not a release name: '${1:-}'"; }

# (round P6 — CERT POS01-C, CWE-59; least privilege) the app's folder is
# the app's to write, and the admin panel's Update lets the app start a
# rollback: root never opens a file there itself. Each file there is read
# and written AS THE APP'S USER — a link the app planted (even swapped in
# after a check: cron is any user's) reaches nothing the app couldn't
# already; and anything not a plain file is refused or removed first. (A
# test machine — not root, or no such user — runs them as itself.)
APP_USER="${HOODRIDE_APP_USER:-hoodride}"
as_app() {
  if [ "$(id -u)" = 0 ] && id "$APP_USER" >/dev/null 2>&1; then runuser -u "$APP_USER" -- "$@"; else "$@"; fi
}
# a plain file of the app's (never a link, a folder, a pipe)
plain() { [ -f "$1" ] && [ ! -L "$1" ]; }
# (round P7 — open(2)/fifo(7): a pipe opened to read waits for a writer)
# read without waiting: a pipe swapped in after the check ends or fails at
# once — never an update stuck; written only as a NEW file (O_EXCL: never
# onto anything there — a pipe, a link)
# (bs=1M — dd's own 512-byte blocks made the copy, app downtime, ~10x slower)
# (round P8: at most COUNT bytes when given — the size checked before the
# copy; an endless file swapped in never fills root's disk)
read_app() {
  if [ -n "${2:-}" ]; then as_app dd if="$1" iflag=nonblock,count_bytes,fullblock count="$2" bs=1M status=none
  else as_app dd if="$1" iflag=nonblock bs=1M status=none; fi
}
write_app() { as_app sh -c 'umask 077; exec dd of="$1" conv=excl bs=1M status=none' sh "$1"; }
# (round P29 — reproduced with a power cut: the kernel holds writes ~30 s;
# the copy's files and its "complete" list came back EMPTY, and restore then
# "put back" no files — the live database deleted. Standard (crash-
# consistent apps): the data flushed BEFORE the record that says it's done,
# that record flushed after.) `sync -f DIR`: everything on the filesystem
# holding DIR flushed to disk — its files and folder entries (syncfs(2))
# a file's permission bits alone (never setuid/setgid/sticky onto a copy)
perms() { printf '%o' $((0$(stat -c %a -- "$1") & 0777)); }

# (the 80-item check, B1 — reproduced: putting back killed between its
# renames left the copy's database beside the live -wal: "database disk image
# is malformed" — sqlite.org/wal.html: a database separated from its WAL may
# be corrupted. dpkg's way: an operation's state written before it acts, and
# nothing goes on until it's run again) the mark in the database's folder
# while the files are renamed, naming the copy: hoodride.service won't start
# on it (AssertPathExists=!), no copy is made from it; putting back again
# finishes the job and removes it
MARK="$DIR/.putting-back"
# the copy the mark names — "" when it names none (junk, unreadable)
marked() {
  local t
  t="$(read_app "$MARK" 64 2>/dev/null | tr -cd '0-9-')" || t=""
  [[ "$t" =~ ^[0-9]{8}-[0-9]{6}$ ]] && echo "$t"
  return 0
}
cut_off() {
  local t
  as_app test -e "$MARK" || return 0
  t="$(marked)"
  t="${t:-TAG}"
  fail "putting back copy $t was cut off — put it back again first: sudo hoodride-db-copy restore $t"
}
unmark() { as_app rm -f -- "$MARK" && as_app sync -f -- "$DIR"; }

snapshot() {
  tag_ok "$1"
  cut_off
  local to="$COPIES/$1"
  # room for it, and as much again to spare — else refused before writing
  # anything (a full disk breaks the running app's every write)
  local need=0 free
  declare -A size=()
  for f in "${FILES[@]}"; do
    if [ -e "$DIR/$f" ] || [ -L "$DIR/$f" ]; then
      plain "$DIR/$f" || fail "$DIR/$f isn't a plain file — nothing copied"
      size[$f]="$(stat -c %s "$DIR/$f")"
      need=$((need + size[$f]))
    fi
  done
  # (the 80-item check, A37 — reproduced: measured on the copies folder's
  # parent, a copies folder on a disk of its own was judged by the wrong
  # disk) where the copy goes: the copies folder, or — before the first
  # copy makes it — its parent
  local on="$COPIES"
  [ -d "$on" ] || on="$(dirname "$COPIES")"
  free="${HOODRIDE_DB_FREE_BYTES:-$(df --output=avail -B1 "$on" | tail -1 | tr -d ' ')}"
  [ "$free" -ge $((2 * need)) ] || fail "not enough free disk for the copy: $need bytes, and as much again to spare — $free free"
  rm -rf "$to"
  mkdir -p "$to"
  chmod 700 "$COPIES" "$to"
  # (round P8 — a pre-upgrade copy rotated out only once its upgrade ended
  # well: kept through a cut-off or failed one, until age removes it.
  # Round P9: marked FIRST — a copy killed part way, its cleanup never run,
  # never takes a settled copy's place in "keep the newest N")
  : > "$to/unsettled"
  # failing half-way: its half removed (else it'd sit there until prune or
  # prune-old reached it)
  # (its path written into the cleanup now: a failed step exits after this
  # function is gone, its variables with it)
  trap "rm -rf $(printf '%q' "$to")" EXIT
  local copied=()
  for f in "${FILES[@]}"; do
    if [ -e "$DIR/$f" ]; then
      # read by the app's user; its mode kept (put back with it)
      read_app "$DIR/$f" "${size[$f]:-0}" > "$to/$f" || fail "couldn't copy $f"
      read_app "$DIR/$f" | cmp -s - "$to/$f" || fail "the copy of $f differs from it"
      # (still a plain file once read — nothing swapped in meanwhile)
      plain "$DIR/$f" || fail "$DIR/$f isn't a plain file — nothing copied"
      chmod "$(perms "$DIR/$f")" "$to/$f"
      copied+=("$f")
    fi
  done
  # (none on the very first deploy: putting it back = no database again)
  # (the 80-item check, B3 — a cut between writing "complete" and its
  # flush could leave it EMPTY beside the copied files. LWN, the ext4
  # rename debate: write a temp file, flush, rename, flush again) the copy
  # and its list on disk first (round P29) — only then the list named
  # "complete": it exists only whole
  printf '%s\n' "${copied[@]+"${copied[@]}"}" > "$to/complete.tmp"
  sync -f -- "$to" || fail "couldn't flush the copy to disk"
  mv -f -- "$to/complete.tmp" "$to/complete"
  sync -f -- "$to" || fail "couldn't flush the copy to disk"
  trap - EXIT
  echo "database copied: $to (${#copied[@]} file(s))" 2>/dev/null || true
}

# the live database's files exactly the copy's: each file the copy has, the
# same bytes; each it hasn't, not there (the scratch index aside)
same_as_live() {
  local f
  for f in "${FILES[@]}"; do
    if grep -qxF -- "$f" "$1/complete"; then
      read_app "$DIR/$f" 2>/dev/null | cmp -s -- "$1/$f" - || return 1
    else
      ! as_app test -e "$DIR/$f" || return 1
    fi
  done
}

restore() {
  tag_ok "$1"
  local from="$COPIES/$1"
  [ -f "$from/complete" ] || fail "no finished copy for $1 — nothing put back"
  # (the 80-item check, B3) a database file in the copy its list doesn't
  # name — the list cut short (a copy made before the fix above): putting
  # it back would remove that live file, never bring it back
  local f
  for f in "${FILES[@]}"; do
    if [ -e "$from/$f" ] && ! grep -qxF -- "$f" "$from/complete"; then
      fail "copy $1 holds database files its finished list doesn't name — nothing put back"
    fi
  done
  # (the 80-item check, B5 — reproduced: a restore while the app still ran
  # said "put back", and the app's writes after it were lost. GitLab's
  # restore: stop what uses the database first, and check it's down; SQLite
  # howtocorrupt §2: never under open connections. As migrate.sh, round B6:
  # only "inactive" or "failed" is stopped — an app restarting after a crash
  # says "activating"; no answer at all: not known to be stopped)
  local state
  state="$("$SYSTEMCTL" show -p ActiveState --value hoodride 2>/dev/null)" ||
    fail "couldn't tell whether the app is stopped — nothing put back"
  case "$state" in
    inactive|failed) ;;
    *) fail "the app is ${state:-in an unknown state} — stop it first: sudo systemctl stop hoodride. Nothing put back" ;;
  esac
  # (round P26 — as `zfs rollback` refuses to go past newer snapshots
  # unless asked with -r) a settled copy — the app answered after it, it was
  # put back already, or settled by hand: no longer the way back — never put
  # back unasked (round P27: the refusal says the fact, not which of these)
  # (round P27 — idempotent, as zfs: refused only when something would be
  # lost) the live database already exactly the copy (put back before —
  # the runbook's step 4 begun again): nothing to put back, done
  if [ ! -e "$from/unsettled" ] && [ "${2:-}" != settled ]; then
    if same_as_live "$from"; then
      unmark || fail "couldn't remove $MARK"
      echo "database already as it was before $1 — nothing put back" 2>/dev/null || true
      return 0
    fi
    # (test-gap review, 2026-12-29 — the refusal's own command was refused)
    # begun already and cut off: finished, whatever its copy's mark
    [ "$(marked)" = "$1" ] ||
      fail "copy $1 is settled — no longer marked as the way back; putting it back loses everything written after it. Nothing put back (on purpose: sudo hoodride-db-copy restore --settled $1)"
  fi
  # every file staged next to the live ones and checked FIRST; only then the
  # live ones replaced (renames: instant). Failing before that — a full
  # disk, a missing file — leaves the live database exactly as it was
  # (a global, not local: the cleanup can run after this function is gone)
  STAGED=()
  # (facts — review of 2026.12.6: a put-back cut off before this one left a
  # mix there, never "untouched")
  local asis="the database untouched"
  if as_app test -f "$MARK"; then asis="the database still half put back from before: do this again"; fi
  # (round P8: as the app's user too — its folder)
  trap 'as_app rm -f -- "${STAGED[@]/#/$DIR/.restoring-}"' EXIT
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    STAGED+=("$f")
    # written by the app's user, as a new file (anything at that name —
    # a link planted there — removed first, never written through)
    as_app rm -rf -- "$DIR/.restoring-$f"
    write_app "$DIR/.restoring-$f" < "$from/$f" || fail "couldn't copy $f back — $asis"
    read_app "$DIR/.restoring-$f" | cmp -s "$from/$f" - || fail "$f copied back differs — $asis"
    as_app chmod "$(perms "$from/$f")" "$DIR/.restoring-$f"
  done < "$from/complete"
  # (round P29) the staged files on disk before they're renamed over the
  # live ones (else a power cut can leave a live name holding no data)
  as_app sync -f -- "$DIR" || fail "couldn't flush the copy to disk — $asis"
  # then: the scratch index and any live file the copy doesn't have (its
  # -wal) go; each copy is RENAMED over its live file — never deleted
  # first: no moment without a database (a crash then, and the next start
  # would make an empty one)
  # (not to be cut off between the renames: a Ctrl-C now waits)
  trap '' INT TERM HUP
  # (B1) marked first, on disk before any live file is touched
  # (review of 2026.12.6 — reproduced: removed, then written again; that
  # failing, or killed in between, a half put-back database had no mark) one
  # already there stays: naming this copy, as it is (flushed above); naming
  # another, replaced the standard way — written beside, flushed, renamed
  # over it, flushed — never a moment without one
  if [ "$(marked)" != "$1" ]; then
    as_app rm -rf -- "$MARK.new"
    # (review of 2026.12.7 — reproduced: a folder there, a mistake by hand,
    # and no put-back could finish — `mv` never replaces one) it names no
    # copy: cleared
    if as_app test -d "$MARK" && ! as_app test -L "$MARK"; then as_app rm -rf -- "$MARK"; fi
    { printf '%s\n' "$1" | write_app "$MARK.new" && as_app sync -f -- "$DIR" &&
      as_app mv -fT -- "$MARK.new" "$MARK" && as_app sync -f -- "$DIR"; } || {
      as_app rm -f -- "$MARK.new"
      [ "$asis" != "the database untouched" ] || as_app rm -f -- "$MARK"
      fail "couldn't mark the put-back on disk — $asis"
    }
  fi
  as_app rm -f -- "$DIR/$DB-shm"
  for f in "${FILES[@]}"; do
    [[ " ${STAGED[*]+"${STAGED[*]}"} " == *" $f "* ]] || as_app rm -f -- "$DIR/$f"
  done
  for f in "${STAGED[@]+"${STAGED[@]}"}"; do as_app mv -f -- "$DIR/.restoring-$f" "$DIR/$f"; done
  STAGED=()
  trap - EXIT
  # (round P29) the put-back database on disk before the copy stops being
  # the way back
  # (the 80-item check, B2) its own exit code, 3: put back — switch.sh says
  # so, never "couldn't put the database back"
  as_app sync -f -- "$DIR" || { echo "db_copy: database put back, but couldn't flush it to disk — copy $1 kept as the way back" >&2; exit 3; }
  # (B1) whole on disk: the mark goes — before the copy stops being the way
  # back (a mark left only asks for the put-back again)
  unmark || { echo "db_copy: database put back, but couldn't remove $MARK — copy $1 kept as the way back" >&2; exit 3; }
  # (put back: the database is as it was — nothing more to keep it for)
  rm -f -- "$from/unsettled"
  echo "database put back as it was before $1" 2>/dev/null || true
}

# the copies there are, oldest first, one name a line — none: nothing, and
# no failure (grep finding nothing failed the whole script under pipefail:
# the daily timer shown failed every day once every copy had aged out —
# round 11 review)
copies() {
  [ -d "$COPIES" ] || return 0
  ls -1 "$COPIES" | { grep -E '^[0-9]{8}-[0-9]{6}$' || true; } | sort
}
# those that may be pruned: never the copy a put-back cut off still needs
# (its mark names it) — held until it's put back, as zfs holds a snapshot in
# use (test-gap review, 2026-12-29 — reproduced: a deploy prunes before its
# own copy, whose refusal then said "put it back again first": it was gone)
prunable() {
  local held=""
  if as_app test -e "$MARK"; then
    # (which one, unknown: none — a copy kept costs space, that one gone
    # costs the database)
    held="$(marked)"
    [ -n "$held" ] || return 0
  fi
  copies | while read -r c; do [ "$c" = "$held" ] || echo "$c"; done
}

settle() {
  tag_ok "$1"
  rm -f -- "$COPIES/$1/unsettled"
}

# (round P8) the newest N of the settled ones — an unsettled copy neither
# counted nor removed
prune() {
  local keep="${1:-}"
  [[ "$keep" =~ ^[1-9][0-9]*$ ]] || fail "keep how many? '$keep'"
  prunable | while read -r c; do [ -e "$COPIES/$c/unsettled" ] || echo "$c"; done | head -n -"$keep" | while read -r old; do
    rm -rf "${COPIES:?}/$old"
  done
}

# a copy's name is when its deploy started (YYYYMMDD-HHMMSS, the release's —
# UTC; the copy itself is made minutes later, so it's never older than that):
# older than DAYS days goes, and says so. (HOODRIDE_NOW, the same form: the
# tests' clock)
prune_old() {
  local days="${1:-}"
  # (at most 4 digits: a count `date` can't hold made a negative year, and
  # the compare then removed NEW copies — round 12)
  [[ "$days" =~ ^[1-9][0-9]{0,3}$ ]] || fail "older than how many days? '$days'"
  local now="${HOODRIDE_NOW:-$(date -u +%Y%m%d-%H%M%S)}"
  tag_ok "$now"
  local cutoff
  cutoff="$(date -u -d "${now:0:4}-${now:4:2}-${now:6:2} ${now:9:2}:${now:11:2}:${now:13:2} UTC $days days ago" +%Y%m%d-%H%M%S)"
  prunable | while read -r copy; do
    if [[ "$copy" < "$cutoff" ]]; then
      rm -rf "${COPIES:?}/$copy"
      echo "removed database copy $copy (older than $days days)"
    fi
  done
}

case "${1:-}" in
  snapshot) snapshot "${2:-}" ;;
  restore) if [ "${2:-}" = --settled ]; then restore "${3:-}" settled; else restore "${2:-}"; fi ;;
  settle) settle "${2:-}" ;;
  prune) prune "${2:-}" ;;
  prune-old) prune_old "${2:-}" ;;
  *) fail "usage: db_copy.sh snapshot|restore [--settled]|settle TAG · prune N · prune-old DAYS" ;;
esac
