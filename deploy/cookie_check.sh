#!/usr/bin/env bash
# The session cookie, as the browser gets it (deploy/check.sh runs this on
# the headers of ONE GET /auth/google — the file named by $1):
#   - named __Host-hoodride, Secure, Path=/, no Domain → ok (a cookie that
#     breaks the __Host- rules is dropped by browsers: everyone signed out)
#   - the old name _hoodride_key → FAIL (a build without MIX_ENV=prod)
#   - no session cookie, and the reply is the Turnstile answer (a redirect
#     to "/" before anything is written — AuthController.request) → skip,
#     saying so: check it once in a browser after signing in
#   - no session cookie and any other reply (503 sign-in not configured or
#     busy, 429, 500, a challenge page…) → FAIL, with the status: never
#     blamed on Turnstile (round 7 review, 2026-12-06)
# Prints one line; exits 1 on FAIL, else 0.
set -uo pipefail

headers=$(tr -d '\r' <"$1")
status=$(printf '%s\n' "$headers" | head -n 1 | awk '{print $2}')
location=$(printf '%s\n' "$headers" | grep -i '^location:' | head -n 1 | sed 's/^[Ll][Oo][Cc][Aa][Tt][Ii][Oo][Nn]: *//')
cookie=$(printf '%s\n' "$headers" | grep -i '^set-cookie: __Host-hoodride=' | head -n 1)

# the cookie's attributes, lowercased, one per line — each matched whole,
# so nothing inside the cookie's value can pass for one
attrs=$(printf '%s' "$cookie" | tr ';' '\n' | sed 's/^ *//; s/ *$//' | tr 'A-Z' 'a-z')

if [ -n "$cookie" ]; then
  if printf '%s\n' "$attrs" | grep -qx 'secure' &&
    printf '%s\n' "$attrs" | grep -qx 'path=/' &&
    ! printf '%s\n' "$attrs" | grep -q '^domain='; then
    echo "  ok   session cookie: __Host-hoodride, Secure, Path=/, no Domain"
    exit 0
  fi
  echo "  FAIL session cookie breaks the __Host- rules (browsers drop it): $cookie"
  exit 1
fi

if printf '%s\n' "$headers" | grep -qi '^set-cookie: _hoodride_key='; then
  echo "  FAIL session cookie: still the old name _hoodride_key (built without MIX_ENV=prod?)"
  exit 1
fi

case "$status" in
  301 | 302 | 303 | 307 | 308)
    if [ "$location" = "/" ]; then
      echo "  skip session cookie: /auth/google sent a plain visitor back to / (Turnstile on) — sign in once and check it in the browser (__Host-hoodride; Secure; Path=/; no Domain)"
      exit 0
    fi
    ;;
esac

echo "  FAIL session cookie: none written (/auth/google: ${status:-no answer}${location:+ → $location})"
exit 1
