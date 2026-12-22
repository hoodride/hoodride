#!/bin/bash
# (round D1) run with sh (dash: no BASH_SOURCE) — handed to bash first
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# Build and switch to a new release (run from the project, as your own user,
# after `git pull`):
#
#   deploy/deploy.sh
#
# Builds next to the running one, switches /opt/hoodride/current, restarts,
# and checks the app answers on its socket the way cloudflared reaches it —
# if not, puts the database back as it was (its copy, made just before)
# and switches back to the previous one. Keeps the last 3 of each.
set -euo pipefail
APP=/opt/hoodride
# (cleanup batch — BashFAQ/028) its own folder, made absolute BEFORE any
# cd: run as ./deploy.sh from inside deploy/, a relative folder name
# read after the cd missed its helpers
# (round C1 — bug-bash: with CDPATH set, cd prints the folder it found,
# captured here as a second line: cleared, and cd's own output dropped)
HERE="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null && pwd)"
. "$HOME/beam/env.sh"   # Erlang + Elixir (deploy/install_beam.sh)
cd "$HERE/.."

# (the deploy lock) one deploy at a time (next batch — flock(1)'s own
# pattern: a second one started meanwhile, from another window, stops here
# instead of building and switching under the first). Let go when this
# script ends, however it ends — the lock is the open file, not the file
exec 9>"$APP/.deploy.lock"
flock -n 9 || { echo "deploy: another deploy is running — wait for it to finish"; exit 1; }

# the daily removal of old database copies must be on (the privacy page:
# copies kept up to 14 days) — a server set up before it existed hasn't got
# it: setup.sh installs it, and the helpers below too — so this is asked
# FIRST: one setup.sh run, not two stops (round 12). Before anything is built
if ! systemctl is-enabled --quiet hoodride-copies-prune.timer 2>/dev/null; then
  echo "deploy: the daily removal of old database copies isn't on — run first:"
  echo "  sudo bash $PWD/deploy/setup.sh"
  exit 1
fi

# the journal's keep time (the privacy page: logs 14 days) must be THIS
# version's — only setup.sh puts it in place; it changed in round 21 (13
# days: a daily file's oldest line is then 14 at most)
if ! cmp -s deploy/journald-hoodride.conf /etc/systemd/journald.conf.d/hoodride.conf; then
  echo "deploy: the journal's settings aren't this version's — run first:"
  echo "  sudo bash $PWD/deploy/setup.sh"
  exit 1
fi

# the tunnel's unit must be THIS version's — round B9: it never sees other
# users' processes (a second layer; the cookie opens nothing since round
# B10). Only setup.sh puts it in place, and restarts a running tunnel to
# apply it
if ! cmp -s deploy/cloudflared.service /etc/systemd/system/cloudflared.service; then
  echo "deploy: the tunnel's settings aren't this version's — run first:"
  echo "  sudo bash $PWD/deploy/setup.sh"
  exit 1
fi

# the services' settings systemd RUNS must be this version's — the app's
# unit installed, both units read by systemd, the running tunnel started
# after its settings changed (next batch: units_check.sh)
"$HERE/units_check.sh"

# the root-owned helpers (sudo_rules.sh) must be THIS version's — an old
# database copy step with a new deploy could copy the wrong files. Stopped
# before anything is built: reinstalling them asks for your password.
for pair in db_copy.sh:hoodride-db-copy host.sh:hoodride-host socket_get.sh:hoodride-socket-get admin_link.sh:hoodride-admin-link admin_remove.sh:hoodride-admin-remove migrate.sh:hoodride-migrate; do
  if ! cmp -s "deploy/${pair%%:*}" "/usr/local/sbin/${pair#*:}"; then
    echo "deploy: /usr/local/sbin/${pair#*:} isn't this version's deploy/${pair%%:*} — run first:"
    echo "  sudo bash $PWD/deploy/sudo_rules.sh"
    exit 1
  fi
done

NEW="$APP/releases/$(date -u +%Y%m%d-%H%M%S)"
export MIX_ENV=prod
mix deps.get --only prod
mix release --overwrite --path "$NEW"
# the cookie is RELEASE_COOKIE in /etc/hoodride/env; this copy anyone could read
rm -f "$NEW/releases/COOKIE"
# our own JS minified in the RELEASE only (the source here stays readable):
# esbuild, settings in config :esbuild — Mix.Tasks.Hoodride.Minify. Before
# the switch: a failure stops here, the running release untouched. The
# esbuild program is kept in ~/.cache/hoodride between deploys (this folder
# may be a fresh copy): no download unless the configured version changed
STATIC="$(ls -d "$NEW"/lib/hoodride-*/priv/static)"
mix hoodride.minify --in-place "$STATIC" --keep "$HOME/.cache/hoodride"

# (round B10) the older database copies pruned to the newest 2 FIRST: this
# deploy's own copy makes 3 — and a retry after one that failed (short of
# disk, say) never piles one more on
sudo /usr/local/sbin/hoodride-db-copy prune 2

# stop, copy the database, its database changes (the release phase), switch,
# start, check — or put the database AND
# the code back as they were (switch.sh). Not live: stop here.
"$HERE/switch.sh" "$NEW"
# anything Cloudflare adds to the pages that the CSP doesn't know (warns only)
"$HERE/cloudflare_check.sh"
# the automatic 10:00 UTC restart (apt-auto-reboot.conf), visible here
echo "server: up since $(uptime -s)$([ -f /var/run/reboot-required ] && echo ' · a security fix needs a restart: at 10:00 UTC')"

# the newest 3 database copies kept — one per release kept below, while
# under 13 days old — and none older than 13 days (none past 14: the privacy page; also daily by a
# timer — hoodride-copies-prune.service)
sudo /usr/local/sbin/hoodride-db-copy prune 3
sudo /usr/local/sbin/hoodride-db-copy prune-old 13

# keep the newest 3 (never the live one)
live="$(readlink -f "$APP/current")"
ls -1d "$APP"/releases/*/ 2>/dev/null | sed 's:/$::' | sort | head -n -3 | while read -r old; do
  [ "$old" = "$live" ] || rm -rf "$old"
done
