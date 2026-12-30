#!/bin/bash
# (round D1) run with sh (dash: no BASH_SOURCE) — handed to bash first
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# The updater (wizard part 2, owner 2026-12-25): installs the NEWEST
# released version — from the admin panel's Update button or from a
# terminal. Installed root-owned as /usr/local/sbin/hoodride-update
# (sudo_rules.sh); run by systemd as hoodride-update.service:
#
#   sudo hoodride-update     starts it and prints its steps as they go
#                            (one already running: that one followed)
#   hoodride-update --run    the service's own job (systemd runs it — never
#                            by hand: one at a time, a second refused)
#   hoodride-update --stopped  after it, however it ended (ExecStopPost):
#                            a run cut off still saying "running" — a kill,
#                            a stop timed out — marked "interrupted"
#   hoodride-update --started  after each start of the app
#                            (hoodride-verify.service): once it answers, a
#                            database copy kept from a stopped update is
#                            settled — never named to put back again
#
# The panel never runs it: the app (no sudo — NoNewPrivileges) only makes
# the file /var/lib/hoodride/update-request; hoodride-update.path starts
# the service when it's there. The file says nothing: this READS nothing
# the app wrote — it only removes it (a link removed is just the link).
#
# What runs as root, and what doesn't (CERT POS01-C: a root process never
# writes by name into a folder another user can change — /opt/hoodride is
# the admin's): as root only the download, its signature check (the key
# root installed) and the system settings (the release's own setup.sh, from
# a root-only copy, like a Debian package's own install scripts). The
# switch runs AS THE ADMIN, as deploy.sh always has — the same few sudo
# rules — from the same checked copy.
#
# Each step is written to /var/lib/hoodride-update/status (root's folder,
# read by the app): renamed into place whole, never read half-written. It
# names the boot it ran in (the kernel's boot_id): a "running" from an
# earlier boot is one a reboot or power cut stopped — the app says so.
#
# Stopped (a shutdown, `systemctl stop`): it doesn't stop half way — the
# signal is ignored and it runs to its end, the switch's rollback included
# (hoodride-update.service: KillMode=mixed; TimeoutStopSec=1800, as Ubuntu
# 24.04's unattended-upgrades.service has). A shutdown, though, stops the app
# alongside: the switch then switches back, and the app's start is refused
# until the reboot — the version before runs after it.
# The new version failing its check: switched back once (switch.sh), never
# again (AWS: no rollback loops) — said so.
#
# (Its outside pieces can be replaced, for the tests — only with
#  HOODRIDE_TEST set: HOODRIDE_APP, HOODRIDE_STATE, HOODRIDE_REQUEST,
#  HOODRIDE_LATEST (the newest version's address), HOODRIDE_FETCH,
#  HOODRIDE_SYSTEMCTL, HOODRIDE_AS (runs a command as the admin),
#  HOODRIDE_WAIT (seconds for the service to start), HOODRIDE_BOOT_ID (the
#  file naming this boot), HOODRIDE_HEALTH (prints the app's health answer;
#  unset: never answering), HOODRIDE_COPIES (the database copies' folder);
#  file:// allowed.)

main() {
  set -euo pipefail
  APP=/opt/hoodride
  STATE=/var/lib/hoodride-update
  REQUEST=/var/lib/hoodride/update-request
  LATEST=https://api.github.com/repos/hoodride/hoodride/releases/latest
  FETCH=/usr/local/sbin/hoodride-fetch
  SYSTEMCTL=systemctl
  PROTO="=https"
  WAIT=30
  BOOT_ID_FILE=/proc/sys/kernel/random/boot_id
  # db_copy.sh's copies (a copy still the way back: its "unsettled" mark)
  COPIES=/var/lib/hoodride-copies
  # the app's own health answer, asked as the tunnel asks it (switch.sh's
  # check: 200 = it answers, its database writable)
  HEALTH=(timeout 10 runuser -u cloudflared -- /usr/local/sbin/hoodride-socket-get --status /api/health)
  TEST="${HOODRIDE_TEST:-}"
  if [ -n "$TEST" ]; then
    APP="${HOODRIDE_APP:-$APP}"; STATE="${HOODRIDE_STATE:-$STATE}"
    REQUEST="${HOODRIDE_REQUEST:-$REQUEST}"; LATEST="${HOODRIDE_LATEST:-$LATEST}"
    FETCH="${HOODRIDE_FETCH:-$FETCH}"; SYSTEMCTL="${HOODRIDE_SYSTEMCTL:-$SYSTEMCTL}"
    PROTO="=https,file"; WAIT="${HOODRIDE_WAIT:-$WAIT}"
    BOOT_ID_FILE="${HOODRIDE_BOOT_ID:-$BOOT_ID_FILE}"; COPIES="${HOODRIDE_COPIES:-$COPIES}"
    HEALTH=("${HOODRIDE_HEALTH:-false}")
  fi
  STATUS="$STATE/status"
  [ "$(id -u)" = 0 ] || [ -n "$TEST" ] || { echo "run with sudo: sudo hoodride-update"; exit 1; }

  case "$#:${1:-}" in
    0:) follow ;;
    1:--run) run ;;
    1:--stopped) stopped ;;
    1:--started) started ;;
    *) echo "usage: sudo hoodride-update"; exit 2 ;;
  esac
}

# ---- the status file: KEY=VALUE lines, words from a fixed list only
#   id      this run (its start, in seconds, and its process number)
#   state   running | done | newest | switched_back | down | not_stopped |
#           left_stopped | failed | built_here | interrupted — (round P4,
#           AWS ECS: each way a rollback ends its own word) down: switched
#           back, and the version before didn't answer either; not_stopped:
#           the app couldn't be stopped — the database not put back (the
#           new release in place only once switched to); left_stopped:
#           the app left stopped (the database not put back, or nothing to
#           switch back to); interrupted: cut off — --stopped
#   step    check | download | verify | settings | install | copy |
#           changes | start | health — in that order: the step running, or
#           the one it ended at; (the 80-item check, C11) answers, before
#           check, only in a run carrying a copy: the app asked if it answers
#   from    the version that was running · to: the newest
#   boot    the boot it ran in (the kernel's boot_id)
#   copy    (round P16) its database copy, once made (YYYYMMDD-HHMMSS)
#   orig    (round P17 — dpkg's way: the tool keeps what an unfinished job
#           needs, carried from run to run until one goes live) "COPY FROM":
#           the copy from before the database was first changed and not put
#           back, and the version then running — what to put back if nothing
#           answers (SELF_HOSTING "If an update was stopped part way")
put() {
  local tmp
  tmp="$(mktemp "$STATE/.status.XXXXXX")"
  {
    echo "id=$ID"
    echo "state=$S_STATE"
    echo "step=$S_STEP"
    echo "from=$S_FROM"
    echo "to=$S_TO"
    echo "at=$S_AT"
    echo "boot=$S_BOOT"
    echo "copy=$S_COPY"
    echo "orig=$S_ORIG"
  } > "$tmp"
  chmod 0644 "$tmp"
  # (rename(2) in the same folder: a reader sees the old file or the new
  # one, never half of one)
  mv -f "$tmp" "$STATUS"
}
step() { S_STEP="$1"; put; echo "update: $(label "$1")"; }
finish() { S_STATE="$1"; put; }

label() {
  case "$1" in
    answers) echo "checking the app answers" ;;
    check) echo "finding the newest version" ;;
    download) echo "downloading $S_TO" ;;
    verify) echo "checking its signature" ;;
    settings) echo "system settings" ;;
    install) echo "installing $S_TO" ;;
    copy) echo "copying the database" ;;
    changes) echo "database changes" ;;
    start) echo "starting $S_TO" ;;
    health) echo "checking it answers" ;;
    *) echo "$1" ;;
  esac
}

STEPS="check download verify settings install copy changes start health"

# (round P16 — the standard: the tool says where a stopped run got to, the
# runbook only reads it — SELF_HOSTING "If an update was stopped part way")
# a run that never ended (killed: "interrupted"; a power cut: still
# "running" — this run holds the lock, so none is going): where it got to,
# from what, and its database copy — before this run's status replaces it
said_stopped() {
  local snap="$1" st sp fr to cp
  st="$(sed -n 's/^state=//p' <<<"$snap")"
  case "$st" in running | interrupted) ;; *) return 0 ;; esac
  sp="$(sed -n 's/^step=//p' <<<"$snap")"
  case " $STEPS " in *" $sp "*) ;; *) return 0 ;; esac
  fr="$(sed -n 's/^from=//p' <<<"$snap")"; version_ok "$fr" || fr="?"
  to="$(sed -n 's/^to=//p' <<<"$snap")"; version_ok "$to" || to="?"
  cp="$(copy_made "$snap")"
  echo "update: the update before this one was stopped at: $(S_TO="$to" label "$sp") (from $fr to $to)${cp:+; its database copy: $cp}"
}

# (round P18 — systemd's boot assessment judges a boot only once it has
# finished starting) the app answers its health check — asked once if it
# isn't running; running, up to 30 times a second apart (switch.sh's
# healthy()): (round P19 — systemd.service: Type=simple is "active" once
# forked, before it answers — right after a reboot or a restart; a crash
# loop is "activating")
app_answers() {
  local tries=1 _
  case "$("$SYSTEMCTL" show -p ActiveState --value hoodride 2>/dev/null || true)" in
    active | activating | reloading) tries="${1:-30}" ;;
  esac
  for _ in $(seq 1 "$tries"); do
    [ "$("${HEALTH[@]}" 8<&- 2>/dev/null || true)" = 200 ] && return 0
    [ "$tries" = 1 ] || sleep 1
  done
  return 1
}

# (round P17) a status's "orig", checked: "COPY FROM" — or nothing
# (round P19 — the copy's own mark says if it's still the way back, as dpkg
# keeps each package's state with it: restore settles the copy it puts back,
# a deploy that went live settles its own, prune removes settled ones) a
# copy put back or gone: nothing — never named again, never put back twice
orig_of() {
  local o
  o="$(sed -n 's/^orig=//p' <<<"$1" | head -1)"
  if [[ "$o" =~ ^[0-9]{8}-[0-9]{6}\ (.*)$ ]] && version_ok "${BASH_REMATCH[1]}" \
    && [ -e "$COPIES/${o%% *}/unsettled" ]; then echo "$o"; fi
}
# (round P27) the carried copy settled — its mark removed, as --started
# does: wherever a run finds the app answered after it (at its start, or
# live), the copy is no way back any more; dropped from the status alone,
# db_copy.sh restore would still put it back over what was written since
settle_orig() {
  [ -z "$S_ORIG" ] || rm -f -- "$COPIES/${S_ORIG%% *}/unsettled"
  # (the 80-item check, A4/A9 — reproduced: a run cut off after its own
  # copy, carrying an earlier one, left its own copy marked, named nowhere)
  # the app answered after it too: settled with it
  [ -z "$S_CUT" ] || rm -f -- "$COPIES/$S_CUT/unsettled"
}
# the copy of a run cut off after it, beside the earlier one it carried —
# the status's own copy=, checked, when it isn't the carried one
cut_copy() {
  local c
  c="$(copy_made "$1")"
  [ -n "$c" ] && [ "$c" != "${2%% *}" ] && [ -e "$COPIES/$c/unsettled" ] && echo "$c"
  return 0
}
# a status's own copy=, once it's a finished one (db_copy.sh's "complete":
# one that can be put back) — its name is written before it's made
copy_made() {
  local c
  c="$(sed -n 's/^copy=//p' <<<"$1" | head -1)"
  [[ "$c" =~ ^[0-9]{8}-[0-9]{6}$ ]] && [ -e "$COPIES/$c/complete" ] && echo "$c"
  return 0
}
# what a run carries in from the status before it: its "orig" — else (a run
# cut off in its changes, or after them, has no "orig" of its own yet: its
# copy and version are it — cut off right after its copy too: switch.sh may
# have begun the changes before this run heard of them) that run's own copy
carried() {
  local o
  o="$(orig_of "$1")"
  if [ -z "$o" ]; then
    # (the 80-item check, A6 — reproduced: killed right after the switch
    # printed its copy, before it was written down — the changes begun, the
    # copy named nowhere) its name is written BEFORE it's made (switch.sh's
    # "::copying"; test-gap review, 2026-12-29: guessed from the status
    # file's time, a later deploy's copy was taken for it): cut off at that
    # step, it counts only once finished
    case "$(sed -n 's/^state=//p' <<<"$1"):$(sed -n 's/^step=//p' <<<"$1")" in
      running:copy | interrupted:copy)
        o="$(orig_of "orig=$(copy_made "$1") $(sed -n 's/^from=//p' <<<"$1" | head -1)")" ;;
      running:changes | running:start | running:health | \
        interrupted:changes | interrupted:start | interrupted:health)
        o="$(orig_of "orig=$(sed -n 's/^copy=//p' <<<"$1" | head -1) $(sed -n 's/^from=//p' <<<"$1" | head -1)")" ;;
    esac
  fi
  echo "$o"
}
said_orig() {
  [ -n "$1" ] || return 0
  echo "update: if the app doesn't answer, the database from before: copy ${1%% *}, of version ${1#* } (SELF_HOSTING.md: If an update was stopped part way)"
}

# (round P5) how a switch that didn't go live ended — what became of the
# new version, by the step it ended at, then what was done (the panel says
# the same, AdminUpdateController)
ending() {
  local became done
  case "$S_STEP" in
    changes) became="$S_TO's database changes failed." ;;
    start) became="$S_TO didn't start." ;;
    *) became="$S_TO didn't answer." ;;
  esac
  case "$1" in
    switched_back) done="Switched back to $S_FROM." ;;
    down) done="Switched back to $S_FROM, which didn't answer." ;;
    not_stopped) done="The app couldn't be stopped, so nothing was switched back." ;;
    left_stopped) done="The app was left stopped." ;;
  esac
  echo "$became $done"
}

# a version is YEAR.MONTH.COUNT, like 2026.12.0 (fetch_release.sh's form)
# — and short (20 characters at most: the status file stays a few short
# lines, far under the 1 KB the app reads — Limits.admin_update_status_bytes)
version_ok() { [ "${#1}" -le 20 ] && [[ "$1" =~ ^20[0-9]{2}\.(1[0-2]|[1-9])\.(0|[1-9][0-9]*)$ ]]; }

# newer: compared number by number, never as text (2026.12.10 > 2026.12.9)
newer() {
  local a b i
  IFS=. read -r -a a <<<"$1"
  IFS=. read -r -a b <<<"$2"
  for i in 0 1 2; do
    ((10#${a[$i]} > 10#${b[$i]})) && return 0
    ((10#${a[$i]} < 10#${b[$i]})) && return 1
  done
  return 1
}

# the admin: whoever owns the releases folder (setup.sh made it theirs) —
# never root, and a real account. (Round P1 — CERT POS01-C) the app
# folder and its releases folder real folders, never links: the admin can
# point a link anywhere, and root would then act there
admin() {
  local who
  [ -d "$APP" ] && [ ! -L "$APP" ] && [ -d "$APP/releases" ] && [ ! -L "$APP/releases" ] || return 1
  who="$(stat -c %U "$APP/releases" 2>/dev/null || true)"
  [ -n "$who" ] && [ "$who" != root ] && [ "$who" != UNKNOWN ] && id -u "$who" >/dev/null 2>&1 || return 1
  echo "$who"
}

# a few bytes of a file in the admin's folder, read AS THE ADMIN (round P1
# — CERT: drop privileges to open a file another user controls: a link to
# a root-only file reads nothing root could, a swap between look and read
# gains nothing) and given up after 5 s (a FIFO there blocks its open)
admin_read() {
  as_admin timeout 5 head -c "$1" -- "$2" 2>/dev/null || true
}

# as the admin (root drops to them for everything in their folder)
as_admin() {
  if [ -n "$TEST" ] && [ -n "${HOODRIDE_AS:-}" ]; then
    "$HOODRIDE_AS" "$@" 8<&-
  else
    # (round P4) the run lock's descriptor closed for the admin's commands —
    # one of them could release root's lock (flock(2): any copy does)
    runuser -u "$ADMIN" -- "$@" 8<&-
  fi
}

run() {
  install -d -m 0755 "$STATE"
  # (round P3 — flock(1)) one run at a time: a second (a --run typed by hand
  # beside the service's) stops here, before it touches anything — the
  # lock in root's own folder, held until this run ends
  # (opened to READ: the switch, run as the admin, inherits it — never a
  # root file it could write)
  # (round P4 — flock(2) locks a file opened only to read: anyone who could
  # open it could hold it, and block every update) root's alone, 0600 —
  # set again on a server that made it before
  ( umask 077; : >> "$STATE/.run.lock" )
  chmod 0600 "$STATE/.run.lock"
  exec 8<"$STATE/.run.lock"
  # (the 80-item check, A3 — reproduced: asked within milliseconds of an
  # app start, the lock held a moment by --started's read refused the run,
  # its request used up) a moment's hold waited for — 5 s at most, as
  # --stopped waits; a run that holds it is still refused
  flock -w 5 8 || { echo "update: an update is already running"; exit 1; }
  local prev
  prev="$(cat -- "$STATUS" 2>/dev/null || true)"
  said_stopped "$prev"
  ID="$(date +%s)-$$"; S_STATE=running; S_STEP=check; S_FROM=""; S_TO=""; S_COPY=""; S_AT="$(date +%s)"
  S_ORIG="$(carried "$prev")"
  S_CUT=""; [ -z "$S_ORIG" ] || S_CUT="$(cut_copy "$prev" "$S_ORIG")"
  S_BOOT="$(head -c 64 "$BOOT_ID_FILE" 2>/dev/null | tr -cd '0-9a-f-' || true)"
  WORK="$STATE/work"
  # however it ends: root's copy removed, and never left saying "running"
  # (a step that stopped it unexpectedly: failed, at that step)
  trap 'rm -rf -- "$WORK" 2>/dev/null || true; [ "$S_STATE" != running ] || finish failed; said_orig "$S_ORIG"' EXIT
  # (round P1 — systemd.kill: a stop sends SIGTERM to this, the main
  # process, only — KillMode=mixed): ignored, the run goes to its end.
  # (INT, HUP: a `sudo hoodride-update --run` typed by hand, its terminal
  # closed or Ctrl-C — the same: never cut off half-way)
  trap '' TERM INT HUP
  # FIRST the status (round P1: before anything that can fail), then the
  # request used up — one request, one run (systemd checks the path again
  # when this ends: still there, it starts again at once). Whatever is
  # there — a link removed as a link, a folder whole
  # (the 80-item check, C11 — reproduced: up to 30 s of asking the app said
  # as "finding the newest version") a run carrying a copy asks the app first:
  # said as that, its own step (Amex/SAP progress guidance: the current
  # step's label, true as it changes)
  local asks=""
  [ -z "$S_ORIG" ] || asks=1
  if [ -n "$asks" ]; then step answers; else step check; fi
  # (round P9 — the standard spool layout: root removes entries in a folder
  # the user owns whose parent is root's, so the folder itself can't be
  # swapped — /var/lib/hoodride under /var/lib; GNU rm -rf never follows a
  # link — gnulib fts O_NOFOLLOW. Removed as the app's user instead (round P8),
  # a folder tree the app locked could never go: the button, sudo
  # hoodride-update and setup.sh all stuck)
  # (Round P11 — systemd.service: a step that isn't essential gets the "-"
  # prefix, its failure never blocking the run. The updater reads nothing in
  # the request, so one it can't remove — an app taken over keeping it alive —
  # never stops an update: a request left only starts the updater again,
  # until the path unit's limit (10 a minute) stops it, and sudo hoodride-update always runs.)
  rm -rf -- "$REQUEST" || echo "update: the request couldn't be removed — going on"
  # (round P18 — the A/B update standard: Android's update_verifier, systemd's
  # boot assessment — a change stays tentative, its way back kept, until the
  # running system is checked good; then the way back is dropped, however it
  # got there: a reboot, a deploy by hand, the admin starting it) the app
  # answering now: what came before is settled — nothing to put back
  # (round P19: asked only once this run's status is written — sudo
  # hoodride-update waits WAIT seconds for it; the drop written at once)
  if [ -n "$asks" ]; then
    if app_answers; then
      settle_orig; S_ORIG=""; put
      echo "update: the app answers — nothing from an earlier update to put back"
    fi
    step check
  fi
  rm -rf -- "$WORK"

  ADMIN="$(admin)" || { echo "update: $APP/releases isn't a folder of the admin's (setup.sh makes it theirs; never a link)"; finish failed; exit 1; }

  # the running version — read as the admin, a few bytes; a version only
  S_FROM="$(admin_read 64 "$APP/current/releases/start_erl.data" | cut -d' ' -f2 | tr -cd '0-9.')"
  version_ok "$S_FROM" || S_FROM=""
  # installed from a release (fetch_release.sh's RELEASE file) — else built
  # here (code of your own: SELF_HOSTING "Changing the code itself"), or from
  # before updates: deploy.sh, as before
  local released
  released="$(admin_read 32 "$APP/current/RELEASE" | tr -cd '0-9.')"
  if [ -z "$S_FROM" ] || [ "$released" != "$S_FROM" ]; then
    echo "update: the running version wasn't installed from a release (built on this server, or installed before updates) — update it as you installed it: deploy/deploy.sh (SELF_HOSTING.md)"
    finish built_here
    exit 1
  fi
  # (round P15) the version running at the start, in the update's log: a run
  # cut off part way, and its re-run's status, still leave it named — the
  # folder to go back to (SELF_HOSTING)
  echo "update: running $S_FROM"

  # the newest released version (GitHub's newest release: never a draft or
  # a pre-release)
  local answer
  # (round P1) a renamed project's address redirected, as GitHub says to
  # follow (-L, HTTPS only); its answer at most 1 MB (curl --max-filesize)
  # (round P2) curl's own words apart from the answer — a refused answer
  # is never written to the log
  local said_err
  if ! answer="$(curl -fsSL --proto "$PROTO" --proto-redir "$PROTO" --max-redirs 5 --connect-timeout 30 --max-time 60 --max-filesize 1M -H 'Accept: application/vnd.github+json' "$LATEST" 2>"$STATE/.curl-err")"; then
    said_err="$(head -c 300 "$STATE/.curl-err" 2>/dev/null || true)"
    rm -f "$STATE/.curl-err"
    echo "update: couldn't ask GitHub for the newest version: $said_err"
    finish failed
    exit 1
  fi
  rm -f "$STATE/.curl-err"
  S_TO="$(grep -m1 -oE '"tag_name": *"v[^"]*"' <<<"$answer" | sed -E 's/.*"v([^"]*)"$/\1/' || true)"
  if ! version_ok "$S_TO"; then
    echo "update: GitHub's answer named no version"
    S_TO=""
    finish failed
    exit 1
  fi
  if ! newer "$S_TO" "$S_FROM"; then
    echo "update: $S_FROM is the newest version"
    finish newest
    exit 0
  fi

  # downloaded and checked as root, into root's own folder (fetch_release.sh:
  # the key root installed; the signature names version, file and commit)
  step download
  install -d -m 0755 "$WORK"
  local said
  set +e
  said="$(HOODRIDE_STEPS=1 "$FETCH" "$S_TO" "$WORK/release" signed 2>&1)"
  local fetched=$?
  set -e
  if grep -qx '::step verify' <<<"$said"; then S_STEP=verify; put; echo "update: $(label verify)"; fi
  grep -v '^::' <<<"$said" || true
  [ "$fetched" = 0 ] || { finish failed; exit 1; }

  # the system settings, as the new version has them: its own setup.sh, as
  # root, from root's copy (Debian: a package's own scripts) — it stops on
  # a release key nobody announced (release_key.sh --check)
  step settings
  # (round P3) the release's own setup.sh is in root's copy, gone when this
  # ends: a settings step that fails is finished from the git copy
  # (round P4) a release signed with a key the project announced is
  # refused at the signature, before here — SELF_HOSTING says what to do
  local by_hand="to finish by hand: cd ~/hoodride && git fetch --tags && git checkout v$S_TO && sudo bash deploy/setup.sh, then sudo hoodride-update (a command named above is in the update's own copy, removed when it ends: run it from ~/hoodride)"
  # (round P1 — flock(1) -n) a deploy by hand running: not now — the new
  # settings never put in place under it (deploy.sh, for its part, refuses
  # while an update runs)
  # (round P2) given up after 5 s, as every read of the admin's folder: a
  # FIFO in the lock file's place blocks its open, -n or not
  if ! as_admin timeout 5 flock -n "$APP/.deploy.lock" true 2>/dev/null; then
    echo "update: a deploy is running (deploy/deploy.sh) — nothing changed; update again once it's done"
    finish failed
    exit 1
  fi
  if ! SUDO_USER="$ADMIN" bash "$WORK/release/deploy/setup.sh" 8<&-; then
    echo "update: the system settings step failed (above) — $by_hand"
    finish failed
    exit 1
  fi

  # (the 80-item check, A28 — reproduced: an app that answered only after
  # the start's asks gave up kept the earlier copy carried into this switch;
  # one that then ended "down" named that EARLIER copy to put back, losing
  # what was written on top of it) asked once more, right before the switch
  if [ -n "$S_ORIG" ] && app_answers 1; then
    settle_orig; S_ORIG=""; S_CUT=""; put
    echo "update: the app answers — nothing from an earlier update to put back"
  fi
  # the switch, AS THE ADMIN — deploy.sh from the same checked copy (it can
  # read it, not change it): the database copy, its changes, the start, the
  # check; switched back once if it fails. Its steps come back as
  # "::step NAME" / "::result WORD" lines — only those words are taken
  step install
  local line result=""
  set +e
  while IFS= read -r line; do
    case "$line" in
      "::step changes")
        [ -n "$S_ORIG" ] || [ -z "$S_COPY" ] || S_ORIG="$S_COPY $S_FROM"
        step changes
        ;;
      # (its copy's name, before it's made: switch.sh)
      "::copying "*)
        if [[ "${line#::copying }" =~ ^[0-9]{8}-[0-9]{6}$ ]]; then S_COPY="${line#::copying }"; put; fi
        ;;
      "::step copy" | "::step start" | "::step health")
        step "${line#::step }"
        ;;
      "::result live" | "::result switched_back" | "::result down" | "::result not_stopped" | "::result left_stopped" | "::result unchanged" | "::result changes_running" | "::result changed_meanwhile")
        result="${line#::result }"
        ;;
      ::*) ;;
      "database copied: "*)
        local c="${line#database copied: }"
        c="${c%% (*}"; c="${c##*/}"
        if [[ "$c" =~ ^[0-9]{8}-[0-9]{6}$ ]]; then S_COPY="$c"; put; fi
        echo "$line"
        ;;
      *) echo "$line" ;;
    esac
  done < <(as_admin env HOODRIDE_STEPS=1 bash "$WORK/release/deploy/deploy.sh" --from "$S_TO" "$WORK/release" 2>&1)
  set -e
  case "$result" in
    live) settle_orig; S_ORIG=""; finish done; echo "update: $S_TO is live" ;;
    switched_back | down | not_stopped | left_stopped)
      # (round P17) put back as before: nothing left to put back — unless
      # what this run put back was itself already changed by an earlier one
      case "$result" in switched_back | down) [ "$S_ORIG" != "$S_COPY $S_FROM" ] || S_ORIG="" ;; esac
      # (the 80-item check, A14 — reproduced: switched back, the version
      # before answering, an earlier copy carried in stayed named) the app
      # answered after it: settled, as at a run's start (round P18)
      if [ "$result" = switched_back ]; then settle_orig; S_ORIG=""; S_CUT=""; fi
      finish "$result"
      echo "update: $(ending "$result")"
      exit 1 ;;
    # (round P8 — facts: changes left running by a run cut off; the app
    # perhaps stopped by it — what's known, and where to look)
    # (the 80-item check, A27) "current" pointed elsewhere by hand while
    # the new version started: not live — said so, its copy kept carried
    # (review of 2026.12.6 — facts: the version answering may be S_TO, so
    # never "isn't live", nor the panel's "Not updated": cut off part way)
    changed_meanwhile)
      finish interrupted
      echo "update: the release in place was changed meanwhile (above) — nothing switched back. Which one the app's next start runs: readlink -f /opt/hoodride/current"
      exit 1 ;;
    changes_running)
      finish failed
      echo "update: nothing switched — database changes left running from an earlier update couldn't be stopped: journalctl -u hoodride-migrate"
      exit 1 ;;
    *)
      # (the copy never made: its name, written before it, taken back)
      [ -n "$S_COPY" ] && [ -z "$(copy_made "copy=$S_COPY")" ] && S_COPY=""
      # (review of 2026.12.6 — reproduced: "still runs" said of an app that
      # was down) asked, then said
      local runs="the app answers"
      app_answers || runs="the app doesn't answer (SELF_HOSTING.md: If an update was stopped part way)"
      # (the switch killed, no result said: from its start on, the new
      # version may be the one in place — cut off part way, the panel's
      # word too, never "Not updated")
      case "$S_STEP" in start | health) finish interrupted ;; *) finish failed ;; esac
      case "$S_STEP" in
        start | health) echo "update: the switch to $S_TO was cut off — $runs. Which version is in place: readlink -f /opt/hoodride/current" ;;
        *) echo "update: nothing switched, $S_FROM still in place — $runs" ;;
      esac
      # (round P4) stopped by one of deploy.sh's own checks (above): the
      # same next step as a settings step that failed
      [ "$S_STEP" != install ] || echo "update: $by_hand"
      exit 1 ;;
  esac
}

# sudo hoodride-update: the service started (the one way it runs — never
# twice at once), then its steps printed as the status file changes
follow() {
  local before now last="" state first
  # (round P12 — as each look below: the file read ONCE, id, state and boot
  # all from that one read)
  first="$(cat -- "$STATUS" 2>/dev/null || true)"
  before="$(sed -n 's/^id=//p' <<<"$first")"
  # (round P1) one already running — from the panel, say — is followed:
  # starting a running unit starts nothing new
  if [ "$(sed -n 's/^state=//p' <<<"$first")" = running ] &&
    [ "$(sed -n 's/^boot=//p' <<<"$first")" = "$(head -c 64 "$BOOT_ID_FILE" 2>/dev/null | tr -cd '0-9a-f-' || true)" ]; then
    echo "update: one is already running — following it"
    now="$before"
  else
    # (round P17) on screen too: where an update that never ended got to
    said_stopped "$first"
    "$SYSTEMCTL" start --no-block hoodride-update.service
    for _ in $(seq 1 "$WAIT"); do
      now="$(sed -n 's/^id=//p' "$STATUS" 2>/dev/null || true)"
      [ -n "$now" ] && [ "$now" != "$before" ] && break
      sleep 1
    done
    if [ -z "$now" ] || [ "$now" = "$before" ]; then
      echo "update: it didn't start — see: systemctl status hoodride-update"
      said_orig "$(orig_of "$first")"
      exit 1
    fi
  fi
  local snap
  while :; do
    # (round P11) the file read ONCE per look, every field from that one
    # read — another run's status renamed in between reads was taken for
    # this one's
    snap="$(cat -- "$STATUS" 2>/dev/null || true)"
    # (round P10) the run followed, and no other: another begun meanwhile
    # (a request made during this one) — this one's end isn't known from
    # the file now: said so, never the other run's word taken for it
    if [ "$(sed -n 's/^id=//p' <<<"$snap")" != "$now" ]; then
      echo "update: the update followed ended and another began — see: journalctl -u hoodride-update"
      said_orig "$(orig_of "$snap")"
      exit 1
    fi
    state="$(sed -n 's/^state=//p' <<<"$snap")"
    S_STEP="$(sed -n 's/^step=//p' <<<"$snap")"
    S_TO="$(sed -n 's/^to=//p' <<<"$snap")"
    S_FROM="$(sed -n 's/^from=//p' <<<"$snap")"
    # every step it went through since the last look, in order — a quick
    # one between two looks is still printed (one we never saw end isn't
    # skipped)
    if [ "$S_STEP" != "$last" ]; then
      local s seen="" found="" from="$last"
      # (C11) asking the app ("answers") is no step of the list: said alone,
      # as it is (below); once past it, the list from its start
      [ "$from" != answers ] || from=""
      [ "$S_STEP" != answers ] || found=0
      [ -n "$found" ] || for s in $STEPS; do
        [ "$s" = "$from" ] && { seen=1; continue; }
        if [ -z "$from" ] || [ -n "$seen" ]; then echo "  $(label "$s")"; fi
        [ "$s" = "$S_STEP" ] && { found=1; break; }
      done
      [ "$found" != 0 ] || found=""
      # (a step not in the list: said as it is)
      [ -n "$found" ] || echo "  $(label "$S_STEP")"
      last="$S_STEP"
    fi
    local code=1
    case "$state" in
      running) sleep 1; continue ;;
      done) echo "updated: $S_TO is live"; exit 0 ;;
      newest) echo "$S_FROM is the newest version"; code=0 ;;
      switched_back | down | not_stopped | left_stopped) echo "$(ending "$state") (journalctl -u hoodride-update)" ;;
      built_here) echo "not updated: the running version wasn't installed from a release — use deploy/deploy.sh" ;;
      interrupted) echo "the update was stopped part way — see: journalctl -u hoodride-update and journalctl -u hoodride" ;;
      *) echo "not updated (journalctl -u hoodride-update)" ;;
    esac
    # (round P17) …and what to put back if nothing answers, kept from an
    # update that changed the database and never put it back
    said_orig "$(orig_of "$snap")"
    exit "$code"
  done
}

# hoodride-update --stopped (ExecStopPost — after the run, however it
# ended): a status still "running" was cut off (killed, or a stop that
# timed out) — marked "interrupted", the rest as it was. Nothing else read
# (round P20 — the A/B update standard: Android's update_verifier runs as
# the system comes up and marks it good; systemd's boot assessment checks a
# boot once it has started) after EACH start of the app — a reboot, a
# deploy, the admin starting it, an update's own switch: hoodride-verify.
# service, pulled in by hoodride.service — once it answers, a copy kept from
# a stopped update is settled (as db_copy.sh settle: its mark removed) and
# never named to put back again: a copy from before is no way back once the
# app takes writes (Octopus Deploy: restoring it then loses them). Asked
# while it's up; down, not answering: kept. An update running: waited for,
# then judged.
# (round P21 — CWE-367: the lock never held across a slow wait; the state
# checked again under it right before it's changed) the lock taken only to
# read, then — after asking the app, unlocked — again to check that nothing
# changed and write: an update asked meanwhile never waits out the asking, a
# killed one's --stopped never kept out. (Round P21 — retry on conflict, as
# Kubernetes' RetryOnConflict; judged from the state, never the event that
# started it, as a Kubernetes controller: a start of the app while this runs
# starts no second one — systemd folds it in, measured) the status changed
# meanwhile (an update ran, or a copy was put back or settled by hand): waited
# for, read again, judged again from the
# top, until what it judged is what it writes
started() {
  [ -s "$STATUS" ] || return 0
  ( umask 077; : >> "$STATE/.run.lock" )
  chmod 0600 "$STATE/.run.lock"
  exec 8<"$STATE/.run.lock"
  local snap id o tmp cut
  # (round P25 — PartOf=hoodride.service: systemd stops this check with the
  # app, a restart's start a fresh one) stopped while asking: kept, said
  ASKING=""
  trap 'if [ -n "$ASKING" ]; then echo "update: stopped before copy ${ASKING%% *} was settled — kept (SELF_HOSTING.md: If an update was stopped part way)"; fi; exit 0' TERM
  while :; do
    flock 8
    # (held: no run is going — one still saying "running" was cut off, as
    # --stopped marks it)
    mark_interrupted
    snap="$(cat -- "$STATUS" 2>/dev/null || true)"
    flock -u 8
    o="$(carried "$snap")"
    [ -n "$o" ] || return 0
    id="$(sed -n 's/^id=//p' <<<"$snap" | head -1)"
    # (round P23 — as a Kubernetes readiness probe: asked for as long as the
    # app runs, never given up on a timer — its start can take any time, its
    # database changes run in it)
    # (the 80-item check, A12 — reproduced: one 200 settled only the first
    # of two copies the status carried, the second left to a second ask)
    # the cut run's own copy too, as the status held it when asked
    cut="$(cut_copy "$snap" "$o")"
    ASKING="$o"
    asks_until_answers
    # (the 80-item check, A25 — reproduced: a deploy by hand running, its new
    # version answered once and the copy was settled before the deploy's own
    # check — the new version then died, the deploy switched back, the way
    # back gone) the 200 of a version still being checked is no answer yet: a
    # deploy running is waited for, then the app asked again
    if deploy_running; then
      while deploy_running; do sleep 1; done
      continue
    fi
    # (an update running now: waited for)
    # (the 80-item check, A21 — reproduced: stopped while waiting here, after
    # the 200, it said nothing and the copy stayed kept) still "kept" until
    # judged below — cleared only once it is settled, or no longer this one's
    flock 8
    snap="$(cat -- "$STATUS" 2>/dev/null || true)"
    # (the 80-item check, A5 — reproduced: an update that took the lock
    # between the 200 and this look, still carrying the copy, left it named
    # — "judged again" while the app had stopped answering) a 200 that came
    # after the copy was made settles it, whichever run's status carries it
    if [ "$(carried "$snap")" = "$o" ]; then
      rm -f -- "$COPIES/${o%% *}/unsettled"
      [ -z "$cut" ] || rm -f -- "$COPIES/$cut/unsettled"
      tmp="$(mktemp "$STATE/.status.XXXXXX")"
      sed 's/^orig=.*$/orig=/' "$STATUS" > "$tmp"
      chmod 0644 "$tmp"
      mv -f "$tmp" "$STATUS"
      ASKING=""
      flock -u 8
      if [ -n "$cut" ]; then echo "update: the app answers — copies ${o%% *} and $cut settled"
      else echo "update: the app answers — copy ${o%% *} settled"; fi
    elif [ "$(sed -n 's/^id=//p' <<<"$snap" | head -1)" = "$id" ]; then
      # (the same run's status: only the copy's mark went — put back or
      # settled by hand)
      ASKING=""
      flock -u 8
      echo "update: copy ${o%% *} was put back or settled meanwhile — judged again"
    else
      ASKING=""
      flock -u 8
      echo "update: the status changed meanwhile — judged again"
    fi
    # (round P22 — level-triggered: judged until nothing is left — a run
    # cut off after its own copy, carrying an earlier one, names both)
  done
}

# the app asked until it answers 200: every second for 5 minutes, then every
# 10 seconds (a readiness probe's default period) — for as long as this check
# runs: never giving up, never reading the app's state (round P25: read while
# systemd changes it — a restart's stop, then start — it misled; systemd
# itself stops the check with the app, PartOf=)
asks_until_answers() {
  local n=0
  until [ "$("${HEALTH[@]}" 8<&- 2>/dev/null || true)" = 200 ]; do
    n=$((n + 1))
    if [ "$n" -lt 300 ]; then sleep 1; else sleep 10; fi
  done
}

# (A25) a deploy running: its lock held (deploy.sh's flock on
# /opt/hoodride/.deploy.lock) — tried as the admin, as run() does, given up
# after 5 s (a FIFO there blocks its open); "held" only flock's own answer —
# its exit code for a lock held set apart (-E 75: flock(1)'s 1 is also
# runuser's and the open's failure, read as held it waited for good, tests
# reproduced) — anything else (no admin, not openable) no deploy known to run
deploy_running() {
  ADMIN="$(admin)" || return 1
  local rc=0
  as_admin timeout 5 flock -n -E 75 "$APP/.deploy.lock" true 2>/dev/null || rc=$?
  [ "$rc" = 75 ]
}

# a status still saying "running" marked "interrupted" (the lock held: no run
# is going) — a killed run's copy of the release removed too (round P6: its
# own cleanup never ran — a KILL can't be caught)
mark_interrupted() {
  [ "$(sed -n 's/^state=//p' "$STATUS" 2>/dev/null || true)" = running ] || return 0
  rm -rf -- "$STATE/work"
  local tmp
  tmp="$(mktemp "$STATE/.status.XXXXXX")"
  sed 's/^state=running$/state=interrupted/' "$STATUS" > "$tmp"
  chmod 0644 "$tmp"
  mv -f "$tmp" "$STATUS"
}

stopped() {
  [ "$(sed -n 's/^state=//p' "$STATUS" 2>/dev/null || true)" = running ] || return 0
  # (round P4) a run that still holds the lock is still going — a refused
  # second start's cleanup never calls it interrupted (round P21: held a
  # moment by --started's read or write — waited for, 5 s at most)
  if [ -e "$STATE/.run.lock" ]; then
    exec 8<"$STATE/.run.lock"
    flock -w 5 8 || return 0
  fi
  mark_interrupted
}

# (bash reads a script as it runs it: this file may be replaced while it
# runs — the new release's setup.sh installs its own — so all of it is
# read first, and nothing after this line is ever read)
main "$@"; exit
