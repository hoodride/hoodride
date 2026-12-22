#!/usr/bin/env bash
# (round D1) run with sh (dash: no BASH_SOURCE) — handed to bash first
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# After every deploy (owner, 2026-11-10): is the live site well?
#   - the home page answers, and names the build it is
#   - the app's own files are served (app.js, errors.js)
#   - sign-in answers (/api/me: 200 signed in, 401 not — never a 5xx)
#   - the database can be WRITTEN (/api/health: 200; a read-only or locked one 503)
#   - the session cookie arrives as built: named __Host-hoodride, Secure,
#     Path=/, no Domain (else browsers drop it, and everyone looks signed
#     out) — checked when a plain visitor's request writes it (Turnstile
#     off); with Turnstile on none does: said so, check once in a browser
#   - nothing went wrong in the last few minutes (deploy/errors.sh) — and
#     the daily removal of old database copies is on, its last run fine
# Prints each check; exits non-zero if one fails.
set -uo pipefail
# (cleanup batch — BashFAQ/028, bug-bash: absolute, CDPATH cleared)
HERE="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null && pwd)"

SITE="${HOODRIDE_SITE:-https://hoodride.app}"
SINCE="${1:-10 minutes ago}"
fail=0

ok() { echo "  ok   $1"; }
bad() {
  echo "  FAIL $1"
  fail=1
}

echo "checking $SITE"

page=$(mktemp)
home=$(curl -s -o "$page" -w '%{http_code}' "$SITE/")
if [ "$home" = "200" ]; then ok "home page: 200"; else bad "home page: $home"; fi

build=$(grep -oE 'name="hoodride-build" content="[0-9a-f]+"' "$page" | grep -oE '[0-9a-f]{8,}' || true)
if [ -n "$build" ]; then ok "build: $build"; else bad "no build stamped on the page"; fi
rm -f "$page"

for f in app.js errors.js; do
  code=$(curl -s -o /dev/null -w '%{http_code}' "$SITE/$f")
  if [ "$code" = "200" ]; then ok "$f: 200"; else bad "$f: $code"; fi
done

me=$(curl -s -o /dev/null -w '%{http_code}' "$SITE/api/me")
case "$me" in
  200 | 401) ok "sign-in answers: $me" ;;
  *) bad "sign-in: $me" ;;
esac

health=$(curl -s -o /dev/null -w '%{http_code}' "$SITE/api/health")
if [ "$health" = "200" ]; then ok "database writable: 200"; else bad "database: $health (/api/health)"; fi

# the session cookie, as the browser will get it (sign-in review round 5,
# 2026-12-06: renamed __Host-hoodride against cookie tossing; a cookie that
# breaks the prefix's rules is silently dropped). Starting a Google sign-in
# writes it — unless Turnstile is on: then a plain visitor is sent back to
# "/" first and nothing is written. ONE request; deploy/cookie_check.sh
# judges its headers (DeployCookieCheckTest)
hdr=$(mktemp)
curl -s -o /dev/null -D "$hdr" "$SITE/auth/google"
bash "$HERE/cookie_check.sh" "$hdr" || fail=1
rm -f "$hdr"

echo "what went wrong since $SINCE:"
report=$("$HERE/errors.sh" "$SINCE")
status=$?
printf '%s\n' "$report" | sed 's/^/  /'
case $status in
  0) ok "nothing went wrong" ;;
  1) bad "something went wrong (above)" ;;
  *) bad "couldn't read the server's log" ;;
esac

exit $fail
