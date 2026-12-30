#!/bin/bash
# (round D1) run with sh (dash: no BASH_SOURCE) — handed to bash first
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# Switch to a new release (run from the project, as your own user):
#
#   deploy/deploy.sh 2026.12.0   a released version, the project here checked
#                                out at its tag (git checkout v2026.12.0):
#                                downloaded from GitHub, checked it's signed
#                                with the project's key (fetch_release.sh)
#   deploy/deploy.sh 2026.11.0 --downgrade
#                                an older version than the running one
#   deploy/deploy.sh             built here instead (deploy/build_release.sh;
#                                needs Erlang + Elixir: install_beam.sh —
#                                said, before anything is built, if missing)
#   deploy/deploy.sh --downgrade built here, from older code than the running
#                                one
#   deploy/deploy.sh --from VERSION FOLDER
#                                the updater's (update.sh, wizard part 2):
#                                a release it downloaded and checked, run
#                                from that release's own copy of this file
#
# Puts it next to the running one, switches /opt/hoodride/current, restarts,
# and checks the app answers on its socket the way cloudflared reaches it —
# if not, puts the database back as it was (its copy, made just before)
# and switches back to the previous one. Keeps the newest 3 database copies
# and the newest 3 of its own release folders (YYYYMMDD-HHMMSS): any other
# folder there is left alone, and a FOLDER.part is only reported.
set -euo pipefail
APP=/opt/hoodride
# (cleanup batch — BashFAQ/028) its own folder, made absolute BEFORE any
# cd: run as ./deploy.sh from inside deploy/, a relative folder name
# read after the cd missed its helpers
# (round C1 — bug-bash: with CDPATH set, cd prints the folder it found,
# captured here as a second line: cleared, and cd's own output dropped)
HERE="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null && pwd)"
cd "$HERE/.."
# (round E3) the folder as a command can take it (a space in it: quoted),
# for the commands said below
HERE_Q="$(printf '%q' "$HERE")"
VERSION="${1:-}"; DOWNGRADE="${2:-}"; FROM=""
# (round E5) built here from older code than the running release: asked for
if [ "$#" = 1 ] && [ "$VERSION" = --downgrade ]; then VERSION=""; DOWNGRADE=--downgrade; fi
# (wizard part 2) the updater's: a version and the folder it checked
if [ "$#" = 3 ] && [ "$1" = --from ] && [ -n "$2" ] && [ -d "$3" ]; then
  VERSION="$2"; DOWNGRADE=""; FROM="$3"
  set -- "$VERSION"
fi
# (round E3) an empty version ("$V" unset) is a mistake, never "build here"
case "$#:${1:+x}:${2:-}" in
  0:: | 1:x: | 2:x:--downgrade) ;;
  *) echo "usage: deploy/deploy.sh [VERSION] [--downgrade]"; exit 2 ;;
esac

# (the deploy lock) one deploy at a time (next batch — flock(1)'s own
# pattern: a second one started meanwhile, from another window, stops here
# instead of building and switching under the first). Let go when this
# script ends, however it ends — the lock is the open file, not the file
exec 9>"$APP/.deploy.lock"
# (round P5) the lock held by the updater's own switch: said as the update
# it is (its unit not inactive/failed), with where to watch it
if ! flock -n 9; then
  # (round P6) the updater's own switch (--from) finding a deploy by hand
  # there: that one named — never "an update", itself
  if [ -n "$FROM" ]; then echo "deploy: a deploy by hand is running — nothing switched; update again once it's done"; exit 1; fi
  case "$(systemctl show -p ActiveState --value hoodride-update.service 2>/dev/null || true)" in
    inactive | failed | "") echo "deploy: another deploy is running — wait for it to finish" ;;
    *) echo "deploy: an update is running (the admin panel's Update, or sudo hoodride-update) — run this again once it's done: journalctl -fu hoodride-update" ;;
  esac
  exit 1
fi
# (round P1) …nor while an update runs (the admin panel's, or sudo
# hoodride-update): it puts its own version's system settings in place
# first — never this deploy's checks passed under them. The updater's own
# deploy (--from) is that update
# (round P2 — systemd.service: a oneshot unit is "activating" while it runs,
# never "active" — is-active said no all along) its ActiveState read, the
# form for scripts; fail-safe, as migrate.sh: only "inactive" or "failed"
# counts as not running (a server without the unit: "inactive" — systemd
# answers so for any unit). (Round P3) No answer at all — systemctl itself
# failed: not known, so not now
if [ -z "$FROM" ]; then
  case "$(systemctl show -p ActiveState --value hoodride-update.service 2>/dev/null || true)" in
    inactive | failed) ;;
    "")
      echo "deploy: couldn't tell whether an update is running (systemctl didn't answer) — try again in a moment"
      exit 1
      ;;
    *)
      echo "deploy: an update is running (the admin panel's Update, or sudo hoodride-update) — run this again once it's done: journalctl -fu hoodride-update"
      exit 1
      ;;
  esac
fi

# (round E1) a released version is installed by its own scripts — the
# project here at exactly its tag, unchanged — and is never older than the
# running one unless asked (deploy/version_check.sh). FIRST: every check
# after this one is this version's
running_commit="$(cat "$APP/current/COMMIT" 2>/dev/null || true)"
running="$(cut -d' ' -f2 "$APP/current/releases/start_erl.data" 2>/dev/null || true)"
if [ -n "$FROM" ]; then
  # (the updater checked it's newer, and installs it from the release
  # itself: no git copy here to check against)
  :
elif [ -n "$VERSION" ]; then
  "$HERE/version_check.sh" "$VERSION" "$running" "$running_commit" "$DOWNGRADE"
else
  # (round E5) built here: never from older code than the running release
  # unless asked — the same commit check, and (round E6) when the commits
  # can't tell, this copy's version against the running one
  "$HERE/commit_check.sh" "$running_commit" "$DOWNGRADE" "" "$running"
fi

# the daily removal of old database copies must be on (the privacy page:
# copies kept up to 14 days) — a server set up before it existed hasn't got
# it: setup.sh installs it, and the helpers below too — so this is asked
# FIRST: one setup.sh run, not two stops (round 12). Before anything is built
if ! systemctl is-enabled --quiet hoodride-copies-prune.timer 2>/dev/null; then
  echo "deploy: the daily removal of old database copies isn't on — run first:"
  echo "  sudo bash $HERE_Q/setup.sh"
  exit 1
fi

# the journal's keep time (the privacy page: logs 14 days) must be THIS
# version's — only setup.sh puts it in place; it changed in round 21 (13
# days: a daily file's oldest line is then 14 at most)
if ! cmp -s deploy/journald-hoodride.conf /etc/systemd/journald.conf.d/hoodride.conf; then
  echo "deploy: the journal's settings aren't this version's — run first:"
  echo "  sudo bash $HERE_Q/setup.sh"
  exit 1
fi

# the updater's units must be THIS version's, the panel's button heard
# (wizard part 2 — only setup.sh installs them)
for u in hoodride-update.service hoodride-update.path hoodride-verify.service; do
  if ! cmp -s "deploy/$u" "/etc/systemd/system/$u"; then
    echo "deploy: the updater's settings ($u) aren't this version's — run first:"
    echo "  sudo bash $HERE_Q/setup.sh"
    exit 1
  fi
done
# (round P6 — systemd.path: a path unit that hit its trigger limit stops
# watching until started again, still "enabled") enabled AND watching
if ! systemctl is-enabled --quiet hoodride-update.path 2>/dev/null ||
  [ "$(systemctl show -p ActiveState --value hoodride-update.path 2>/dev/null || true)" != active ]; then
  echo "deploy: the admin panel's Update button isn't heard (hoodride-update.path) — run first:"
  echo "  sudo bash $HERE_Q/setup.sh"
  exit 1
fi

# the tunnel's unit must be THIS version's — round B9: it never sees other
# users' processes (a second layer; the cookie opens nothing since round
# B10). Only setup.sh puts it in place, and restarts a running tunnel to
# apply it
if ! cmp -s deploy/cloudflared.service /etc/systemd/system/cloudflared.service; then
  echo "deploy: the tunnel's settings aren't this version's — run first:"
  echo "  sudo bash $HERE_Q/setup.sh"
  exit 1
fi

# the services' settings systemd RUNS must be this version's — the app's
# unit installed, both units read by systemd, the running tunnel started
# after its settings changed (next batch: units_check.sh)
"$HERE/units_check.sh"

# a released version: the project's key (setup.sh installs it) must be
# THIS version's — checked before anything is downloaded. A different key
# installed is said loudly (round E1): it changes only when the project
# announces it, and setup.sh replaces it only when told to
# (round E11 — minisign's format) a key's id is IN the key: bytes 2-9 of
# its second line, stored lowest first; the first line is free text.
# (Round E12) A file it can't be read from: "unreadable"
key_id() { local id; id="$(sed -n 2p "$1" 2>/dev/null | base64 -d 2>/dev/null | od -An -tx1 -j2 -N8 2>/dev/null | tr -d ' \n' | fold -w2 | tac | tr -d '\n' | tr a-f A-F)" || true; [ "${#id}" = 16 ] || id=unreadable; echo "$id"; }
if [ -n "$VERSION" ] && ! cmp -s deploy/release.pub /usr/local/share/hoodride/release.pub; then
  if [ -e /usr/local/share/hoodride/release.pub ]; then
    echo "deploy: this version is signed with ANOTHER key than the one installed ($(key_id /usr/local/share/hoodride/release.pub) → $(key_id deploy/release.pub))."
    echo "  Only if the project announced a new key: sudo bash $HERE_Q/setup.sh --new-release-key"
    # (round E16 — TUF: a key change nobody announced is never trusted)
    echo "  Otherwise — no new key announced on the releases page: don't install it, report it (SECURITY.md)."
  else
    echo "deploy: the project's release key isn't installed — run first:"
    echo "  sudo bash $HERE_Q/setup.sh"
  fi
  exit 1
fi

# the root-owned helpers (sudo_rules.sh) must be THIS version's — an old
# database copy step with a new deploy could copy the wrong files. Stopped
# before anything is built: reinstalling them asks for your password.
for pair in db_copy.sh:hoodride-db-copy host.sh:hoodride-host socket_get.sh:hoodride-socket-get admin_link.sh:hoodride-admin-link admin_remove.sh:hoodride-admin-remove migrate.sh:hoodride-migrate update.sh:hoodride-update fetch_release.sh:hoodride-fetch; do
  if ! cmp -s "deploy/${pair%%:*}" "/usr/local/sbin/${pair#*:}"; then
    echo "deploy: /usr/local/sbin/${pair#*:} isn't this version's deploy/${pair%%:*} — run first:"
    echo "  sudo bash $HERE_Q/sudo_rules.sh"
    exit 1
  fi
done

NEW="$APP/releases/$(date -u +%Y%m%d-%H%M%S)"
# before the switch: a failure stops here, the running release untouched
if [ -n "$FROM" ]; then
  # (the updater's) copied from root's checked copy — readable to this
  # account, never writable by it — beside the folder, renamed once whole
  cp -R -- "$FROM" "$NEW.part"
  chmod -R u+rwX,go+rX,go-w "$NEW.part"
  mv -T "$NEW.part" "$NEW"
elif [ -n "$VERSION" ]; then
  "$HERE/fetch_release.sh" "$VERSION" "$NEW" "$(git rev-parse HEAD)"
else
  # (round E12) built here: Erlang + Elixir needed (SELF_HOSTING.md step 3)
  [ -r "$HOME/beam/env.sh" ] ||
    { echo "deploy: building here needs Erlang and Elixir — run first: $HERE_Q/install_beam.sh (SELF_HOSTING.md, step 3)"; exit 1; }
  . "$HOME/beam/env.sh"   # Erlang + Elixir (deploy/install_beam.sh)
  # (round E13) built beside the folder (FOLDER.part, as a download is) and
  # renamed once whole: a build that stops half way is never counted as a
  # release when the newest 3 are kept
  "$HERE/build_release.sh" "$NEW.part"
  mv -T "$NEW.part" "$NEW"
fi

# (round B10) the older database copies pruned to the newest 2 FIRST: this
# deploy's own copy makes 3 — and a retry after one that failed (short of
# disk, say) never piles one more on
sudo /usr/local/sbin/hoodride-db-copy prune 2

# stop, copy the database, its database changes (the release phase), switch,
# start, check — or put the database AND
# the code back as they were (switch.sh). Not live: stop here.
switched=0
# (Capistrano #1922 — never the release in use: test-gap review,
# 2026-12-29) does the running app come from FOLDER? Its command line says
# (Elixir's release scripts start the VM with -root FOLDER, resolved — any
# account may read it in /proc). None running: no. Unreadable, or systemctl
# not answering: yes — a folder kept costs space, one removed under the app
# breaks it. Nor while database changes run, or can't be told stopped: they
# run from it too (review of 2026.12.6 — reproduced: "couldn't stop the
# database changes", then their folder removed); stopped only as migrate.sh
# --stop judges it: "inactive" or "failed"
in_use() {
  local pid args u
  for u in hoodride-migrate hoodride-migrate-check; do
    case "$(systemctl show -p ActiveState --value "$u" 2>/dev/null || true)" in
      inactive | failed) ;;
      *) return 0 ;;
    esac
  done
  pid="$(systemctl show -p MainPID --value hoodride 2>/dev/null || true)"
  [ -n "$pid" ] || return 0
  [ "$pid" != 0 ] || return 1
  args="$(tr '\0' '\n' < "/proc/$pid/cmdline" 2>/dev/null)" || return 0
  # (a here-string, no pipe: under pipefail, grep -q leaving early fails
  # the writer — "not in use" on a match)
  grep -qxF -- "$(readlink -f -- "$1")" <<< "$args"
}
"$HERE/switch.sh" "$NEW" || switched=$?
if [ "$switched" != 0 ]; then
  # (the 80-item check, A1 — reproduced: each failed update left its
  # folder, and the next one that went live kept the newest 3 by name — the
  # failed ones — removing the last good release) never live: removed, as
  # Capistrano's rollback deletes the failed release. Never the one in
  # place (switch.sh couldn't stop the app: the new release still runs),
  # nor one the app runs from (exit 4 — "changed meanwhile": started and
  # answering, another release linked by hand — or any way: in_use)
  [ "$switched" = 4 ] || [ "$(readlink -f -- "$NEW")" = "$(readlink -f "$APP/current")" ] || in_use "$NEW" || rm -rf -- "$NEW" ||
    echo "deploy: couldn't remove the release that didn't go live, $NEW. To remove it: chmod -R u+rwX $(printf '%q' "$NEW") && rm -rf $(printf '%q' "$NEW")"
  exit 1
fi
# anything Cloudflare adds to the pages that the CSP doesn't know (warns only)
"$HERE/cloudflare_check.sh"
# the automatic 10:00 UTC restart (apt-auto-reboot.conf), visible here
echo "server: up since $(uptime -s)$([ -f /var/run/reboot-required ] && echo ' · a security fix needs a restart: at 10:00 UTC')"

# the newest 3 database copies kept — one per release kept below, while
# under 13 days old — and none older than 13 days (none past 14: the privacy page; also daily by a
# timer — hoodride-copies-prune.service)
sudo /usr/local/sbin/hoodride-db-copy prune 3
sudo /usr/local/sbin/hoodride-db-copy prune-old 13

# keep the newest 3 (never the live one) — (round E11) a FOLDER.part a
# killed download left isn't one of them. (Round E13) The folders from a
# glob, never ls's lines (a name with a line break in it named another
# folder), in order; each compared fully resolved, as the live one is
# (the app folder may be reached through a link)
live="$(readlink -f "$APP/current")"
# (round E14) Only a deploy's own folders (its name: YYYYMMDD-HHMMSS) —
# one parked here by hand is never counted, never removed. One that can't
# be removed is said: the new release is live all the same
releases=()
for d in "$APP"/releases/*/; do
  [ -d "$d" ] || continue
  d="${d%/}"
  [[ "${d##*/}" =~ ^[0-9]{8}-[0-9]{6}$ ]] && releases+=("$d")
done
for ((i = 0; i < ${#releases[@]} - 3; i++)); do
  old="${releases[$i]}"
  # (round E15) rm's own reason shown above, and the command to finish it
  [ "$(readlink -f -- "$old")" = "$live" ] || rm -rf -- "$old" ||
    echo "deploy: couldn't remove the old release $old — the new release is live. To remove it: chmod -R u+rwX $(printf '%q' "$old") && rm -rf $(printf '%q' "$old")"
done
# (round E12, owner: a deploy never removes it itself) a FOLDER.part a
# killed download or a stopped build left: only told about
for part in "$APP"/releases/*.part; do
  [ -d "$part" ] || continue
  echo "deploy: a stopped download or build left $part — it isn't used. To free its space: chmod -R u+rwX $(printf '%q' "$part") && rm -rf $(printf '%q' "$part")"
done
