#!/bin/bash
# Remove an admin, from the server (admin batch 2 — owner, 2026-12-11;
# Hoodride.Release.admin_remove). The emergency way: an admin's Google
# account hacked, or you locked out of the panel. In the panel, an admin
# can remove another (Admins page; never the last one); here any admin can
# go, the last one too — then make a new one with hoodride-admin-link.
#
# Installed root-owned as /usr/local/sbin/hoodride-admin-remove
# (deploy/sudo_rules.sh) — NOT among the password-free rules: it changes
# who runs the site, so it asks for your account's password:
#
#   sudo /usr/local/sbin/hoodride-admin-remove            # the admins, with codes
#   sudo /usr/local/sbin/hoodride-admin-remove 1a2b3c4d   # remove that admin
#
# Each admin by a code made from who they are, never a place in the list:
# the list can change between reading it and removing (review round 1).
#
# How: as hoodride-admin-link — `bin/hoodride eval`, a VM of its own as the
# app's user, never `rpc` (that hands the app's real cookie to a command
# line); the eval's own cookie random and thrown away. The code reaches
# Elixir through the environment (HOODRIDE_ADMIN_CODE), never inside the
# Elixir it runs, and is checked there too (8 hex characters).
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo: sudo $0 [code]"; exit 1; }

admin="${1:-}"
if [ -n "$admin" ] && ! [[ "$admin" =~ ^[0-9a-f]{8}$ ]]; then
  echo "usage: sudo $0 [code]   (run without a code to see the admins and their codes)"
  exit 1
fi

# the app's settings, as hoodride-admin-link reads them: plain KEY=value
# lines, never run as shell
while IFS= read -r line || [ -n "$line" ]; do
  if [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
    key="${BASH_REMATCH[1]}"
    value="${BASH_REMATCH[2]}"
    if [[ "$value" =~ ^\"(.*)\"$ || "$value" =~ ^\'(.*)\'$ ]]; then value="${BASH_REMATCH[1]}"; fi
    export "$key=$value"
  fi
done < /etc/hoodride/env
export DATABASE_PATH=/var/lib/hoodride/hoodride.db
RELEASE_TMP="$(mktemp -d)"
chown hoodride "$RELEASE_TMP"
trap 'rm -rf "$RELEASE_TMP"' EXIT
export RELEASE_TMP
export RELEASE_COOKIE="$(openssl rand -hex 32)"
export HOODRIDE_ADMIN_CODE="$admin"
unset PHX_SERVER

cd /var/lib/hoodride
if [ -z "$admin" ]; then
  run='IO.puts(Hoodride.Release.admin_list())'
else
  run='IO.puts(Hoodride.Release.admin_remove(System.get_env("HOODRIDE_ADMIN_CODE", "")))'
fi
if ! sudo --preserve-env -u hoodride /opt/hoodride/current/bin/hoodride eval "$run"; then
  echo "admin remove: couldn't reach the database — is the app installed? (systemctl status hoodride)"
  exit 1
fi
