#!/bin/bash
# (round D1) run with sh (dash: no BASH_SOURCE) — handed to bash first
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# Is the project here newer than the running release, by commit? (round E4,
# as GitLab's deploys check: git merge-base --is-ancestor — 0 yes, 1 no).
# Run before a released version is installed (version_check.sh) AND before
# one is built here (deploy.sh, round E5): a release built here from a
# later commit carries the same version number, and only its commit tells
# it's newer. Never older unless asked (--downgrade): an older version may
# not read a database a newer one changed.
#
#   deploy/commit_check.sh RUNNING_COMMIT [--downgrade] [VERSION] [RUNNING_VERSION]
#
# RUNNING_COMMIT: the running release's COMMIT file ("" for one from before
# round E4). VERSION: what is being installed ("" when built here).
# Nothing the commits can tell — no running commit, no git copy of THIS
# folder (a copy inside some other git copy — a home folder kept in git —
# is that copy's history, not this one's: round E6), a SHALLOW one (its
# history cut short, git answers "not an ancestor" past the cut: tested,
# git 2.43), or a commit this copy doesn't know — the version numbers
# decide: version_check.sh for a released version; here for a build, this
# copy's mix.exs against RUNNING_VERSION (round E6: a build had no
# backstop). Said in one line when the commits couldn't tell (and there was
# a running commit), and when the versions can't be compared (round E7).
set -euo pipefail
RUNNING_COMMIT="${1:-}"; DOWNGRADE="${2:-}"; V="${3:-}"; RUNNING_VERSION="${4:-}"
HERE="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null && pwd)"
cd "$HERE/.."

[ "$DOWNGRADE" != "--downgrade" ] || exit 0
refuse() {
  echo "deploy: the running release ($1) is newer than ${V:-the project here}, or from another line — an older version may not read a database a newer one changed."
  echo "  To go back anyway (a database copy is made first): deploy/deploy.sh ${V:+$V }--downgrade"
  exit 1
}

# (round E7) a commit is 40 hex characters, nothing else (a word, an
# option) — and only 0 or 1 from git are answers (its docs: any other
# non-zero is an error): anything else, the commits can't tell
ancestor=128
top="$(git rev-parse --show-toplevel 2>/dev/null || true)"
if [[ "$RUNNING_COMMIT" =~ ^[0-9a-f]{40}$ ]] && [ -n "$top" ] && [ "$(cd "$top" && pwd -P)" = "$(pwd -P)" ] &&
   [ "$(git rev-parse --is-shallow-repository 2>/dev/null)" = false ]; then
  ancestor=0
  git merge-base --is-ancestor "$RUNNING_COMMIT" HEAD 2>/dev/null || ancestor=$?
  [ "$ancestor" = 0 ] || [ "$ancestor" = 1 ] || ancestor=128
fi
[ "$ancestor" != 1 ] || refuse "commit ${RUNNING_COMMIT:0:12}"
[ "$ancestor" = 128 ] || exit 0

# the commits couldn't tell
[ -z "$RUNNING_COMMIT" ] || echo "deploy: not checked against the running release's commit (${RUNNING_COMMIT:0:12}) — no full git copy of this folder, or a commit it doesn't have"
# a build here: this copy's version against the running one (sort -V, as
# version_check.sh does for a released version)
# — plain numbers only (sort -V orders words by Debian's rules; a version
# like "2026.12.0-rc1" is said, not guessed). mix.exs read whatever its
# line ends (round E7 — BashFAQ 052: a copy made on Windows has CRLF)
if [ -z "$V" ] && [ -n "$RUNNING_VERSION" ]; then
  here="$(tr -d '\r' < mix.exs 2>/dev/null | sed -n 's/^      version: "\(.*\)",$/\1/p' || true)"
  plain='^[0-9]+(\.[0-9]+)*$'
  if [[ ! "$here" =~ $plain ]] || [[ ! "$RUNNING_VERSION" =~ $plain ]]; then
    echo "deploy: not checked against the running version ($RUNNING_VERSION) — this copy's (${here:-unreadable in mix.exs}) can't be compared"
  elif [ "$here" != "$RUNNING_VERSION" ] &&
       [ "$(printf '%s\n%s\n' "$here" "$RUNNING_VERSION" | sort -V | head -n1)" = "$here" ]; then
    refuse "version $RUNNING_VERSION, this copy $here"
  fi
fi
