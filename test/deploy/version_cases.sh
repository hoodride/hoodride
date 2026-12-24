#!/bin/bash
# deploy/version_check.sh and deploy/release_key.sh RUN on Linux (round E1):
# a throwaway git copy holding the two scripts, tagged like the project's
# releases, and a throwaway place for the key. Each case prints
# "case NAME: exit N | what it said".
# Usage: version_cases.sh PROJECT
set -u
PROJ="$1"
R="$(mktemp -d)"
trap 'rm -rf "$R"' EXIT
g() { git -C "$R/repo" -c user.name=t -c user.email=t@t -c commit.gpgsign=false -c tag.gpgsign=false "$@" >/dev/null 2>&1; }

mkdir -p "$R/repo/deploy" "$R/vtmp"
cp "$PROJ/deploy/version_check.sh" "$PROJ/deploy/commit_check.sh" "$PROJ/deploy/release_key.sh" "$R/repo/deploy/"
echo "one" > "$R/repo/file"
git init -q "$R/repo"
g add -A; g commit -m one; g tag v2026.12.0

check() {
  local name="$1" out code; shift
  out="$(TMPDIR="$R/vtmp" bash "$R/repo/deploy/version_check.sh" "$@" 2>&1)"; code=$?
  echo "case $name: exit $code | $(printf '%s' "$out" | tr '\n' '|')"
}

# the copy at exactly the version's tag
check at_tag 2026.12.0 ""
check other_version 2026.12.1 ""
# a file of the version changed here
echo "two" > "$R/repo/file"
check changed 2026.12.0 ""
# (round E12) the same change staged (git add): still a change of the version
g add file
check staged 2026.12.0 ""
g reset -q -- file
g checkout -- file
# a file that isn't the project's (a note, a log): not a change of it
echo note > "$R/repo/notes.txt"
check untracked_file 2026.12.0 ""
rm "$R/repo/notes.txt"
# a later commit, untagged
echo "three" > "$R/repo/file"; g commit -am three
check untagged 2026.12.0 ""
# that commit tagged as the next version
g tag v2026.12.1
check tagged_next 2026.12.0 ""
g checkout -q v2026.12.0
# (round E14) at an EARLIER tag than asked (a later tag "contains" it):
# not that version's scripts
check earlier_scripts 2026.12.1 ""

# against the running version
check newer_than_running 2026.12.0 2026.11.5
check same_as_running 2026.12.0 2026.12.0
check built_here_before 2026.12.0 0.1.0
check nothing_running 2026.12.0 ""
check older_than_running 2026.12.0 2026.12.1
check older_downgrade 2026.12.0 2026.12.1 "" --downgrade
check older_other_word 2026.12.0 2026.12.1 "" --force
# by number, not by text: 2026.12.10 is newer than 2026.12.9
g checkout -q -b ten; g tag v2026.12.10
check ten_after_nine 2026.12.10 2026.12.9
g tag v2026.12.9
check nine_after_ten 2026.12.9 2026.12.10

# (round E4) a tag that only STARTS like the version's: not it
echo "four" > "$R/repo/file"; g commit -am four; g tag v2026.12.11
check prefix_tag 2026.12.1 ""

# (round E4 — git merge-base --is-ancestor) the running release's commit
# must be in this version's history: commits one (v2026.12.0) — three
# (v2026.12.1, on main) and one — four (v2026.12.11, on branch "ten")
C1="$(git -C "$R/repo" rev-parse v2026.12.0^{commit})"
C3="$(git -C "$R/repo" rev-parse v2026.12.1^{commit})"
C4="$(git -C "$R/repo" rev-parse HEAD)"
check commit_older 2026.12.11 2026.12.0 "$C1"
check commit_same 2026.12.11 2026.12.11 "$C4"
check commit_other_line 2026.12.11 2026.12.1 "$C3"
check commit_other_line_told 2026.12.11 2026.12.1 "$C3" --downgrade
# a commit this copy doesn't know: the version numbers decide
check commit_unknown 2026.12.11 2026.12.0 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
# built here from a LATER commit, carrying the same version number: older
g checkout -q v2026.12.0
check built_here_later 2026.12.0 2026.12.0 "$C4"

# (round E5) a build here asks the same of commit_check.sh alone: never from
# older code than the running release, unless asked
cc() { local name="$1" out code; shift; out="$(bash "$R/repo/deploy/commit_check.sh" "$@" 2>&1)"; code=$?; echo "case $name: exit $code | $(printf '%s' "$out" | tr '\n' '|')"; }
cc build_older_code "$C4"
cc build_older_code_told "$C4" --downgrade
cc build_newer_code "$C1"
cc build_none_running ""

# a SHALLOW copy (history cut short: git says "not an ancestor" beyond the
# cut): the commit check steps aside, the version numbers decide
git clone -q --depth 1 --branch v2026.12.11 "file://$R/repo" "$R/shallow" 2>/dev/null
out="$(bash "$R/shallow/deploy/commit_check.sh" "$C1" "" 2026.12.11 2>&1)"
echo "case shallow_skips: exit $? | $(printf '%s' "$out" | tr '\n' '|') | shallow=$(git -C "$R/shallow" rev-parse --is-shallow-repository)"
# (round E13) the shallow copy HOLDING the running commit, cut off from it
# (an older tag fetched shallow): git answers "not an ancestor" — wrongly
git -C "$R/shallow" fetch -q --depth 1 origin tag v2026.12.0 2>/dev/null
out="$(bash "$R/shallow/deploy/commit_check.sh" "$C1" "" 2026.12.11 2>&1)"
echo "case shallow_has_running: exit $? | $(printf '%s' "$out" | tr '\n' '|') | has=$(git -C "$R/shallow" cat-file -t "$C1" 2>/dev/null)"

# not a version's form: said before anything else (round E2)
check typed_v v2026.12.0 ""
check a_flag --downgrade ""
check a_word latest ""
check month_0 2026.0.0 ""

# not a git copy at all (a copy unpacked from an archive) — in a folder
# whose name has a space: the command said takes it whole (round E3)
mkdir -p "$R/my copy/deploy"; cp "$PROJ/deploy/version_check.sh" "$PROJ/deploy/commit_check.sh" "$R/my copy/deploy/"
out="$(bash "$R/my copy/deploy/version_check.sh" 2026.12.0 "" 2>&1)"
echo "case not_git: exit $? | $(printf '%s' "$out" | tr '\n' '|')"

# a git worktree of the project (its .git is a file, not a folder): a git copy
g worktree add -q "$R/wt" v2026.12.0
check_wt() { local out code; out="$(bash "$R/wt/deploy/version_check.sh" "$@" 2>&1)"; code=$?; echo "case worktree: exit $code | $(printf '%s' "$out" | tr '\n' '|')"; }
check_wt 2026.12.0 ""

# a .git pointing nowhere: git says "not a git repository" — how to make one
mkdir -p "$R/broken/deploy"; cp "$PROJ/deploy/version_check.sh" "$PROJ/deploy/commit_check.sh" "$R/broken/deploy/"
echo "gitdir: $R/nowhere" > "$R/broken/.git"
out="$(bash "$R/broken/deploy/version_check.sh" 2026.12.0 "" 2>&1)"
echo "case broken_git: exit $? | $(printf '%s' "$out" | tr '\n' '|')"

# a plain copy inside ANOTHER git copy (a home folder kept in git): not this
# folder's own — refused, never read as the project (round E3, git's way)
mkdir -p "$R/home/hoodride/deploy"; cp "$PROJ/deploy/version_check.sh" "$PROJ/deploy/commit_check.sh" "$R/home/hoodride/deploy/"
git init -q "$R/home"
out="$(bash "$R/home/hoodride/deploy/version_check.sh" 2026.12.0 "" 2>&1)"
echo "case inside_other_repo: exit $? | $(printf '%s' "$out" | tr '\n' '|')"

# git refusing the folder (another user's: "dubious ownership" — a stand-in
# git says so, as git 2.35.2+ does): git's own words passed on
mkdir -p "$R/fakegit"
printf '#!/bin/sh\necho "fatal: detected dubious ownership in repository at '"'"'$PWD'"'"'" >&2\nexit 128\n' > "$R/fakegit/git"
chmod +x "$R/fakegit/git"
out="$(PATH="$R/fakegit:$PATH" bash "$R/repo/deploy/version_check.sh" 2026.12.0 "" 2>&1)"
echo "case dubious: exit $? | $(printf '%s' "$out" | tr '\n' '|')"

# a .git pointing nowhere, as newer git says it (2026: "gitfile does not
# point to a valid repository" — GitHub's runner, git 2.56): still how to
# make one, not git's raw words (a stand-in git: this machine's is older)
mkdir -p "$R/newgit"
printf '#!/bin/sh\necho "fatal: gitfile does not point to a valid repository: $PWD/.git" >&2\nexit 128\n' > "$R/newgit/git"
chmod +x "$R/newgit/git"
out="$(PATH="$R/newgit:$PATH" bash "$R/repo/deploy/version_check.sh" 2026.12.0 "" 2>&1)"
echo "case broken_git_new: exit $? | $(printf '%s' "$out" | tr '\n' '|')"

# --- release_key.sh: root's copy of the project's key
mkdir -p "$R/k/deploy"; cp "$PROJ/deploy/release_key.sh" "$R/k/deploy/"
M="$(command -v minisign || echo "$HOME/.local/minisign/usr/bin/minisign")"
"$M" -G -W -p "$R/k/a.pub" -s "$R/k/a.key" >/dev/null
"$M" -G -W -p "$R/k/b.pub" -s "$R/k/b.key" >/dev/null
TO="$R/installed/release.pub"
key() {
  local name="$1" out code; shift
  out="$(HOODRIDE_TEST=1 HOODRIDE_KEY_TO="$TO" bash "$R/k/deploy/release_key.sh" "$@" 2>&1)"; code=$?
  local now=none
  [ -e "$TO" ] && { cmp -s "$TO" "$R/k/a.pub" && now=a; cmp -s "$TO" "$R/k/b.pub" && now=b; }
  echo "case $name: exit $code | installed=$now | $(printf '%s' "$out" | tr '\n' '|')"
  # (round E4) root's copy readable by all, written by its owner only
  [ -e "$TO" ] && echo "case ${name}_modes: $(stat -c %a "$TO" "$(dirname "$TO")" | tr '\n' ' ')"
}
# (round E14) minisign's comment drops leading zeros: padded to 16, as the
# id read from the key is
idof() { local x; x="0000000000000000$(sed -n 's/^untrusted comment: minisign public key //p' "$1")"; echo "${x: -16}"; }
echo "case key_ids: a=$(idof "$R/k/a.pub") b=$(idof "$R/k/b.pub")"
cp "$R/k/a.pub" "$R/k/deploy/release.pub"
# (setup.sh's first question) nothing installed yet: nothing to stop for,
# and nothing installed by asking
key check_none --check
key key_first
key key_same
key check_same --check
cp "$R/k/b.pub" "$R/k/deploy/release.pub"
# asking before setup changes anything: stops for a different key, unless
# told — and never installs it
key check_other --check
key check_other_flag --check --new-release-key
key key_other
key key_other_flag --new-release-key
key a_typo --new-key

# the project key file missing from this copy: said, nothing installed
rm "$R/k/deploy/release.pub"
key no_project_key

# the key's folder a link: never installed through it
cp "$R/k/a.pub" "$R/k/deploy/release.pub"
mkdir -p "$R/real"; rm -rf "$R/linked"; ln -s "$R/real" "$R/linked"
out="$(HOODRIDE_TEST=1 HOODRIDE_KEY_TO="$R/linked/release.pub" bash "$R/k/deploy/release_key.sh" 2>&1)"
echo "case linked_folder: exit $? | made=$([ -e "$R/real/release.pub" ] && echo yes || echo no) | $out"

# (round E6) a build here when the commits can't tell: this copy's mix.exs
# against the running version — a plain copy (no git), its version 2026.12.5
mkdir -p "$R/plainbuild/deploy"; cp "$PROJ/deploy/commit_check.sh" "$R/plainbuild/deploy/"
printf '  def project do\n    [\n      version: "2026.12.5",\n' > "$R/plainbuild/mix.exs"
pb() { local name="$1" out code; shift; out="$(bash "$R/plainbuild/deploy/commit_check.sh" "$@" 2>&1)"; code=$?; echo "case $name: exit $code | $(printf '%s' "$out" | tr '\n' '|')"; }
pb plain_build_older_running "" "" "" 2026.12.9
pb plain_build_older_running_told "" --downgrade "" 2026.12.9
pb plain_build_newer_running "" "" "" 2026.12.1
pb plain_build_same "" "" "" 2026.12.5
pb plain_build_before_releases "" "" "" 0.1.0
pb plain_build_commit_unknown "$C4" "" "" 2026.12.9
# a plain copy inside ANOTHER git copy: that copy's history is never read
mkdir -p "$R/outer/hoodride/deploy"; cp "$PROJ/deploy/commit_check.sh" "$R/outer/hoodride/deploy/"
cp "$R/plainbuild/mix.exs" "$R/outer/hoodride/"
git init -q "$R/outer"
git -C "$R/outer" -c user.name=t -c user.email=t@t commit -q --allow-empty -m outer
outer="$(git -C "$R/outer" rev-parse HEAD)"
out="$(bash "$R/outer/hoodride/deploy/commit_check.sh" "$outer" "" "" 2026.12.1 2>&1)"
echo "case nested_not_read: exit $? | $(printf '%s' "$out" | tr '\n' '|')"

# (round E7) by number: 2026.12.10 is newer than 2026.12.9 (plain `sort`
# would say otherwise)
printf '      version: "2026.12.10",\n' > "$R/plainbuild/mix.exs"
pb ten_built_nine_running "" "" "" 2026.12.9
printf '      version: "2026.12.9",\n' > "$R/plainbuild/mix.exs"
pb nine_built_ten_running "" "" "" 2026.12.10
# mix.exs with CRLF line ends (a copy made on Windows): still read
printf '      version: "2026.12.5",\r\n' > "$R/plainbuild/mix.exs"
pb crlf_mix_exs "" "" "" 2026.12.9
# a version line it can't read, or a version that isn't plain numbers: said
printf '    version: "2026.12.5",\n' > "$R/plainbuild/mix.exs"
pb unreadable_mix_exs "" "" "" 2026.12.9
printf '      version: "2026.12.5",\n' > "$R/plainbuild/mix.exs"
pb running_rc "" "" "" 2026.12.0-rc1
# junk for the running commit (an option, a word): never given to git as one
cc junk_commit_option --help
cc junk_commit_word HEAD~1

# the owner's own branch ("Changing the code itself"): a commit of theirs on
# top of a release — the running release's commit is in its history, and so
# after merging the next version; asked to install the release instead, the
# hint says to build theirs
g checkout -q -b mine v2026.12.1
echo "ours" > "$R/repo/ours.txt"; g add ours.txt; g commit -m ours
cc own_branch_on_release "$C3"
check own_branch_asked_release 2026.12.1 2026.12.1 "$C3"
# a SHORT commit id (a COMMIT file holds the full 40 characters): never compared
cc short_commit_id "${C4:0:12}"

# (round E9) version_check.sh leaves no temporary file behind
echo "case temp_left: $(find "$R/vtmp" -mindepth 1 | wc -l)"
