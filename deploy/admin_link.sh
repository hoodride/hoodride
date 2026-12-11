#!/bin/bash
# A one-time admin link (owner, 2026-12-10 — Hoodride.Admin): open it, sign
# in with Google, and that Google account becomes an admin of this site.
# It works once, for 15 minutes (Hoodride.Limits admin_link_ms); running
# this again makes a new one and the older stops working. Only the server's
# owner can run it — that's what makes it safe (never "the first visitor
# becomes admin").
#
# Installed root-owned as /usr/local/sbin/hoodride-admin-link
# (deploy/sudo_rules.sh) — NOT among the password-free rules: making an
# admin asks for your account's password. From your own account on the
# server:
#
#   sudo /usr/local/sbin/hoodride-admin-link
#
# How: `bin/hoodride eval` — a VM of its own, as the app's user, that opens
# the database itself (Hoodride.Release.admin_link, like migrate) and joins
# nothing: never `rpc`, which hands the app's real release cookie to a
# command line other users could read (review round 1, 2026-12-10). The
# eval VM still gets a cookie on its command line (Elixir's release script
# always passes one): a random one, thrown away — it opens nothing. The
# app's settings go in the environment, never on a command line. Only the
# code's hash is stored.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo: sudo $0"; exit 1; }

# the app's settings (the site's address, the database) — as systemd gives
# them to the app (hoodride.service: EnvironmentFile + its Environment=):
# read as plain KEY=value lines, never run as shell — a `$(…)` or a quote
# in a value stays text (review round 2). A simpler reading than systemd's
# (one pair of surrounding quotes taken off; no escapes, no indented
# lines): what setup.sh writes
while IFS= read -r line || [ -n "$line" ]; do
  if [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
    key="${BASH_REMATCH[1]}"
    value="${BASH_REMATCH[2]}"
    if [[ "$value" =~ ^\"(.*)\"$ || "$value" =~ ^\'(.*)\'$ ]]; then value="${BASH_REMATCH[1]}"; fi
    export "$key=$value"
  fi
done < /etc/hoodride/env
export DATABASE_PATH=/var/lib/hoodride/hoodride.db
# (a scratch folder of its own, removed after: the app's /run/hoodride/tmp
# exists only while the app runs, and the eval's files were left in it —
# review round 5)
RELEASE_TMP="$(mktemp -d)"
chown hoodride "$RELEASE_TMP"
trap 'rm -rf "$RELEASE_TMP"' EXIT
export RELEASE_TMP
export RELEASE_COOKIE="$(openssl rand -hex 32)"
unset PHX_SERVER

cd /var/lib/hoodride
if ! link="$(sudo --preserve-env -u hoodride \
  /opt/hoodride/current/bin/hoodride eval 'IO.puts(Hoodride.Release.admin_link())')"; then
  echo "admin link: couldn't make one — is the app installed? (systemctl status hoodride)"
  exit 1
fi

# (of what the eval printed, only a checked link reaches your terminal —
# review round 2; its error output, if it fails, still shows as it is, to
# tell you why — review round 8)
link="$(printf '%s' "$link" | tail -n 1)"
if ! [[ "$link" =~ ^https?://[A-Za-z0-9.:-]+/admin/claim\?code=[A-Za-z0-9_-]+$ ]]; then
  echo "admin link: the answer wasn't a link — nothing printed"
  exit 1
fi
echo "One-time admin link (works once, for 15 minutes):"
echo "$link"
