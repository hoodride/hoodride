#!/bin/bash
# Ask the app something on its Unix socket the way the tunnel does — as the
# cloudflared user, the only one the socket lets in. Installed root-owned as
# /usr/local/sbin/hoodride-socket-get (deploy/sudo_rules.sh); your account
# may run it as cloudflared, and only it: the old rule let it run curl as
# cloudflared with ANY options — reading the tunnel's key, writing its files
# (sudo review, 2026-11-13). This asks one fixed kind of question:
#
#   hoodride-socket-get PATH [HOST]           the page's body
#   hoodride-socket-get --status PATH [HOST]  only its HTTP status code
#
# PATH: /letters, digits, / _ . - only. HOST: the site's name (default
# localhost).
set -euo pipefail
# (test stand-ins: HOODRIDE_SOCK, HOODRIDE_TCP — sudo's env_reset never
# lets them through to the cloudflared user)
SOCK="${HOODRIDE_SOCK:-/run/hoodride/app.sock}"
# (the 80-item check, A38 — reproduced: with the app on TCP, SELF_HOSTING
# step 8's "If the socket link misbehaves", every health check asked the
# missing socket and got 000 — each update and deploy switched back from a
# healthy app. A health check reaches the app the way its traffic does —
# Google Cloud / Oracle load balancer health checks: the backend's own
# protocol and port) no socket there: the tunnel's TCP address, step 8's
TCP="${HOODRIDE_TCP:-127.0.0.1:4000}"
if [ -S "$SOCK" ]; then via=(--unix-socket "$SOCK"); else via=(--connect-to "::$TCP"); fi

status=0
if [ "${1:-}" = --status ]; then
  status=1
  shift
fi
path="${1:-}"
host="${2:-localhost}"
[[ "$path" =~ ^/[A-Za-z0-9/_.-]*$ ]] || { echo "socket-get: not a path: '$path'" >&2; exit 2; }
[[ "$host" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "socket-get: not a host: '$host'" >&2; exit 2; }

if [ "$status" = 1 ]; then
  exec /usr/bin/curl -s -o /dev/null -w '%{http_code}' --max-time 2 \
    "${via[@]}" -H 'x-forwarded-proto: https' "http://$host$path"
else
  exec /usr/bin/curl -s --max-time 10 \
    "${via[@]}" -H 'x-forwarded-proto: https' "http://$host$path"
fi
