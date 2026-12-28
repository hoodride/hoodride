#!/bin/bash
# (round D1) run with sh (dash: no BASH_SOURCE) — handed to bash first
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# Build the app into a new folder — one way, wherever it's built: GitHub's
# release workflow (.github/workflows/release.yml) and deploy.sh's build
# on the server (no version given):
#
#   deploy/build_release.sh OUT [ESBUILD_CACHE]
#
# Erlang and Elixir must be on the PATH (deploy/install_beam.sh). The
# release carries its own Erlang: a server that runs it needs neither.
set -euo pipefail
OUT="${1:?usage: build_release.sh OUT [ESBUILD_CACHE]}"
CACHE="${2:-$HOME/.cache/hoodride}"
HERE="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null && pwd)"
cd "$HERE/.."

export MIX_ENV=prod
mix deps.get --only prod
mix release --overwrite --path "$OUT"
# the cookie is RELEASE_COOKIE in /etc/hoodride/env; this copy anyone could read
rm -f "$OUT/releases/COOKIE"
# (wizard part 2) the server scripts IN the release, signed with it: the
# updater (update.sh) installs a release with that release's own scripts,
# never with ones on the server that anyone there could have changed (as a
# Debian package carries its own install scripts)
rm -rf "$OUT/deploy"
cp -R deploy "$OUT/deploy"
# our own JS minified in the RELEASE only (the source stays readable):
# esbuild, settings in config :esbuild — Mix.Tasks.Hoodride.Minify. The
# esbuild program is kept in CACHE between builds: no download unless the
# configured version changed
STATIC="$(ls -d "$OUT"/lib/hoodride-*/priv/static)"
mix hoodride.minify --in-place "$STATIC" --keep "$CACHE"
# (round E4) the commit it was built from, when this folder is a git copy
# of its own (round E6: never the commit of some git copy around it — a home
# folder kept in git): the next deploy tells newer from older by it
# (commit_check.sh)
top="$(git rev-parse --show-toplevel 2>/dev/null || true)"
if [ -n "$top" ] && [ "$(cd "$top" && pwd -P)" = "$(pwd -P)" ] && commit="$(git rev-parse HEAD 2>/dev/null)"; then
  printf '%s\n' "$commit" > "$OUT/COMMIT"
fi
