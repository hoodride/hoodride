#!/bin/bash
# (round D1) run with sh (dash: no BASH_SOURCE) — handed to bash first
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# Before deploy.sh installs a released version (round E1): the scripts that
# install it must be that version's too — the project here checked out at
# exactly its tag, with nothing changed — never newer or older scripts with
# it (TUF's mix-and-match). And never an older version than the one running
# unless asked (--downgrade): a database a newer version changed may not be
# one an older version can read.
#
#   deploy/version_check.sh VERSION RUNNING RUNNING_COMMIT [--downgrade]
#
# RUNNING: the running release's version, from its start_erl.data ("" on
# a fresh server). RUNNING_COMMIT: the commit it was built from (its COMMIT
# file; "" for one from before round E4).
set -euo pipefail
V="${1:-}"; RUNNING="${2:-}"; RUNNING_COMMIT="${3:-}"; DOWNGRADE="${4:-}"
HERE="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null && pwd)"
cd "$HERE/.."

# (round E2) the version's form first: a typed "v", or a word, said as such
if [[ "$V" =~ ^v[0-9] ]]; then
  echo "deploy: the version without its \"v\": deploy/deploy.sh ${V#v}"; exit 2
fi
[[ "$V" =~ ^20[0-9]{2}\.(1[0-2]|[1-9])\.(0|[1-9][0-9]*)$ ]] ||
  { echo "deploy: \"$V\" isn't a version (like 2026.12.0)"; exit 2; }

# A git copy, asked of git itself — never by looking for .git on disk (a
# worktree's .git is a file; Ruby's configure, bug #12239: "use
# git-rev-parse … not just checking if the .git directory does exist").
# Its message read in English (LC_ALL=C: a translated one wouldn't match);
# "not a git repository" is said with how to make one, anything else
# (another user's folder: "dubious ownership") as git said it. And the copy
# must be THIS folder, not one around it (a home folder kept in git).
not_git() {
  q="$(printf '%q' "$PWD")"; old="$(printf '%q' "$PWD.old")"
  echo "deploy: $PWD isn't a git copy of the project — make one in its place:"
  echo "  cd && mv $q $old && git clone https://github.com/hoodride/hoodride.git $q && cd $q && git checkout v$V"
  echo "  then: sudo bash deploy/setup.sh && deploy/deploy.sh $V"
  exit 1
}
# (round E4 — BashFAQ 002) git's path and its messages kept apart: a
# warning never read as part of the path
errors="$(mktemp)"
trap 'rm -f "$errors"' EXIT
if ! top="$(LC_ALL=C git rev-parse --show-toplevel 2>"$errors")"; then
  said="$(cat "$errors")"
  # (a .git pointing nowhere: "not a git repository" until 2026, then
  # "gitfile does not point to a valid repository" — git's patch
  # read_gitfile_gently(): return non-repo path on error; GitHub's git 2.56)
  grep -qE "not a git repository|gitfile does not point to a valid repository" <<<"$said" && not_git
  echo "deploy: git can't read $PWD: $said"
  exit 1
fi
[ "$(cd "$top" && pwd -P)" = "$(pwd -P)" ] || not_git
# every tag on this commit (one commit can carry two: git describe names
# only one of them)
at="$(git tag --points-at HEAD)"
if ! grep -qxF "v$V" <<<"$at"; then
  now=""
  [ -n "$at" ] && now=" (it's $(tr '\n' ' ' <<<"$at" | sed 's/ $//'))"
  echo "deploy: the project here isn't version $V$now — check it out first:"
  echo "  git fetch --tags && git checkout v$V"
  # (round E7/E8) newer code than that version here — a branch of the
  # owner's own, or code not yet released: said, never steered to a build
  if git merge-base --is-ancestor "v$V" HEAD 2>/dev/null; then
    echo "  Newer code than $V is checked out here (yours, or not yet released). To build it here instead: deploy/deploy.sh (SELF_HOSTING.md, \"Changing the code itself\")"
  fi
  exit 1
fi
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  echo "deploy: files of version $V were changed here — put them back first:"
  # (round E14 — git-restore(1)) staged changes too: both the index and the files
  echo "  git status, then git restore --source=HEAD --staged --worktree . (your settings are in /etc/hoodride/env, not here)"
  echo "  To keep changes of your own: SELF_HOSTING.md, \"Changing the code itself\""
  exit 1
fi

# the running release's commit in this version's history (commit_check.sh)
"$HERE/commit_check.sh" "$RUNNING_COMMIT" "$DOWNGRADE" "$V"

# versions compared by number (sort -V): 2026.12.10 is newer than 2026.12.9
if [ -n "$RUNNING" ] && [ "$RUNNING" != "$V" ] &&
   [ "$(printf '%s\n%s\n' "$V" "$RUNNING" | sort -V | head -n1)" = "$V" ] &&
   [ "$DOWNGRADE" != "--downgrade" ]; then
  echo "deploy: $V is older than the running $RUNNING — an older version may not read a database a newer one changed."
  echo "  To go back anyway (a database copy is made first): deploy/deploy.sh $V --downgrade"
  exit 1
fi
