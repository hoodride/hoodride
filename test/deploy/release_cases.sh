#!/bin/bash
# deploy/fetch_release.sh RUN on Linux, every way a download can be wrong:
# a throwaway key pair (never the project's), releases served from a folder
# (file:// — curl reads them as it reads GitHub's), real minisign. Each case
# prints "case NAME: exit N | unpacked=yes|no folder=yes|no | what it said".
# Run in test mode (HOODRIDE_TEST: the key and the source may be set) —
# but one case without it: then nothing set changes what's trusted.
# Usage: release_cases.sh PROJECT
set -u
PROJ="$1"
R="$(mktemp -d)"
# (its releases hold owner-only folders: made writable before removing)
trap 'chmod -R u+rwX "$R" 2>/dev/null; rm -rf "$R"' EXIT

# minisign: the system's (GitHub: apt), else Ubuntu's package unpacked in
# the home folder (a PC's WSL without sudo: apt-get download + dpkg -x)
M="$(command -v minisign || echo "$HOME/.local/minisign/usr/bin/minisign")"
[ -x "$M" ] || { echo "case setup: no minisign — sudo apt install minisign"; exit 0; }
mkdir -p "$R/bin" && ln -s "$M" "$R/bin/minisign"
export PATH="$R/bin:$PATH"

mkdir -p "$R/tmp"
# the commit a release is built from, and another (fetch_release.sh is told
# the one the project here is at)
C=1111111111111111111111111111111111111111
OTHER=2222222222222222222222222222222222222222
minisign -G -W -p "$R/key.pub" -s "$R/key.key" >/dev/null
minisign -G -W -p "$R/other.pub" -s "$R/other.key" >/dev/null

# a release's file: bin/hoodride and lib/hoodride-VERSION, as mix release
# makes them — one file and folder only their owner may read (a build
# machine's umask 077), and one file and folder anyone may write (umask
# 000). release VERSION [KEY] [INSIDE] [COMMENT]
release() {
  local v="$1" key="${2:-$R/key.key}" inside="${3:-$1}"
  local app="$R/app-$v" dir="$R/served/v$v" f="hoodride-$v.tar.gz"
  local comment="${4:-hoodride $v $f $C}"
  chmod -R u+rwX "$app" "$dir" 2>/dev/null; rm -rf "$app" "$dir"; mkdir -p "$app/bin" "$app/lib/hoodride-$inside/priv" "$dir"
  printf '#!/bin/sh\necho hoodride\n' > "$app/bin/hoodride"; chmod 0700 "$app/bin/hoodride"
  echo private > "$app/lib/hoodride-$inside/priv/file"
  chmod 0600 "$app/lib/hoodride-$inside/priv/file"; chmod 0700 "$app/lib/hoodride-$inside/priv"
  mkdir -p "$app/lib/hoodride-$inside/open"; echo open > "$app/lib/hoodride-$inside/open/file"
  chmod 0666 "$app/lib/hoodride-$inside/open/file"; chmod 0777 "$app/lib/hoodride-$inside/open"
  # (round E8) read-only even for its owner: the deploy user must still be
  # able to remove an old release later
  mkdir -p "$app/lib/hoodride-$inside/ro"; echo ro > "$app/lib/hoodride-$inside/ro/file"
  chmod 0400 "$app/lib/hoodride-$inside/ro/file"; chmod 0500 "$app/lib/hoodride-$inside/ro"
  tar czf "$dir/$f" -C "$app" .
  minisign -S -s "$key" -m "$dir/$f" -x "$dir/$f.minisig" -t "$comment" >/dev/null
}

run() {
  local name="$1" out code dest="$R/dest-$1"; shift
  out="$(HOODRIDE_TEST="${TESTMODE-1}" HOODRIDE_RELEASE_KEY="${KEY:-$R/key.pub}" \
    HOODRIDE_RELEASES="${SOURCE:-file://$R/served}" TMPDIR="$R/tmp" PATH="${RUNPATH:-$PATH}" \
    bash -c "umask ${UMASK:-022}; exec bash \"\$@\"" _ "$PROJ/deploy/fetch_release.sh" \
    "$@" "${DEST:-$dest}" "${COMMIT-$C}" 2>&1)"
  code=$?
  # unpacked: the release's program there; folder: anything left there or
  # beside it (FOLDER.part)
  local unpacked=no folder=no
  [ -x "${DEST:-$dest}/bin/hoodride" ] && unpacked=yes
  [ -e "${DEST:-$dest}" ] || [ -e "${DEST:-$dest}.part" ] && folder=yes
  echo "case $name: exit $code | unpacked=$unpacked folder=$folder | $(printf '%s' "$out" | tr '\n' '|')"
}

release 2026.12.0
run good 2026.12.0
# (round E4) the commit it was built from, kept with it
echo "case commit_file: $(cat "$R/dest-good/COMMIT" 2>/dev/null) $(stat -c %a "$R/dest-good/COMMIT" 2>/dev/null)"

# the file changed after it was signed
release 2026.12.1
echo extra >> "$R/served/v2026.12.1/hoodride-2026.12.1.tar.gz"
run tampered 2026.12.1

# cut off part-way (a dropped connection)
release 2026.12.2
f="$R/served/v2026.12.2/hoodride-2026.12.2.tar.gz"
head -c "$(( $(stat -c %s "$f") / 2 ))" "$f" > "$f.half" && mv "$f.half" "$f"
run cut_off 2026.12.2

# signed, but with another key
release 2026.12.3 "$R/other.key"
run other_key 2026.12.3

# an older version's file, renamed (its signature names 2026.12.0)
release 2026.12.0
mkdir -p "$R/served/v2026.12.4"
cp "$R/served/v2026.12.0/hoodride-2026.12.0.tar.gz" "$R/served/v2026.12.4/hoodride-2026.12.4.tar.gz"
cp "$R/served/v2026.12.0/hoodride-2026.12.0.tar.gz.minisig" "$R/served/v2026.12.4/hoodride-2026.12.4.tar.gz.minisig"
run renamed 2026.12.4

# signed for this version, but not Hood Ride (no bin/hoodride)
release 2026.12.5
app="$R/odd"; mkdir -p "$app/lib/hoodride-2026.12.5"; echo x > "$app/readme"
f="$R/served/v2026.12.5/hoodride-2026.12.5.tar.gz"
tar czf "$f" -C "$app" . && minisign -S -s "$R/key.key" -m "$f" -x "$f.minisig" -t "hoodride 2026.12.5 hoodride-2026.12.5.tar.gz $C" >/dev/null
run not_hoodride 2026.12.5

# signed for this version, but another version inside
release 2026.12.6 "$R/key.key" 2026.11.0
run other_inside 2026.12.6

# not released (nothing to download)
run missing 2026.12.9

# no signature file beside it
release 2026.12.7
rm "$R/served/v2026.12.7/hoodride-2026.12.7.tar.gz.minisig"
run no_signature 2026.12.7

# (round P13) a legacy (not prehashed) signature, even by the project's key:
# refused — minisign -H (ours are prehashed: minisign 0.11's default)
release 2026.12.11
minisign -S -l -s "$R/key.key" -m "$R/served/v2026.12.11/hoodride-2026.12.11.tar.gz" -x "$R/served/v2026.12.11/hoodride-2026.12.11.tar.gz.minisig" -t "hoodride 2026.12.11 hoodride-2026.12.11.tar.gz $C" >/dev/null
run legacy 2026.12.11

# (round P12) a signature file far bigger than one ever is: never downloaded
# past the limit (the release's own limit, 512 MB, works the same)
release 2026.12.6
head -c 70000 /dev/zero >> "$R/served/v2026.12.6/hoodride-2026.12.6.tar.gz.minisig"
run too_big 2026.12.6

# not versions
run not_a_version latest
run month_13 2026.13.0
run leading_zero 2026.12.01
run a_path ../2026.12.0

# the folder already there
mkdir -p "$R/taken"
DEST="$R/taken" run dest_exists 2026.12.0

# the project's key not installed
KEY="$R/nowhere.pub" run no_key 2026.12.0

# its own temporary folder or a FOLDER.part there already: not taken over
mkdir -p "$R/dest-part_exists.part"
run part_exists 2026.12.0
rm -rf "$R/dest-part_exists.part"

# signed, but not a gzip file at all
mkdir -p "$R/served/v2026.12.8"
f="$R/served/v2026.12.8/hoodride-2026.12.8.tar.gz"
echo "not an archive" > "$f"
minisign -S -s "$R/key.key" -m "$f" -x "$f.minisig" -t "hoodride 2026.12.8 hoodride-2026.12.8.tar.gz $C" >/dev/null
run not_gzip 2026.12.8

# a comment with more after the right one: refused (the whole line must be it)
release 2026.12.10 "$R/key.key" 2026.12.10 "hoodride 2026.12.10 hoodride-2026.12.10.tar.gz $C extra"
run comment_extra 2026.12.10

# no minisign on the PATH (the tools it needs, without it)
mkdir -p "$R/nomini"
for t in bash curl tar gzip grep mkdir mktemp rm chmod mv cat sed uname; do
  ln -s "$(command -v "$t")" "$R/nomini/$t"
done
RUNPATH="$R/nomini" run no_minisign 2026.12.0

# not in test mode: the key and the source set are ignored — root's key,
# not installed here, is the one asked for (and nothing is downloaded)
TESTMODE= run set_but_ignored 2026.12.0

# files only their owner could read, and files anyone could write, in the
# release — unpacked by a user whose umask keeps every mode (000): readable
# by all once installed, written by no one else
release 2026.12.11
UMASK=000 run modes 2026.12.11
# (round E9) COMMIT readable by all whatever the umask: a strict one (077)
UMASK=077 run modes_strict 2026.12.11
echo "case commit_strict: $(stat -c %a "$R/dest-modes_strict/COMMIT")"
L="$R/dest-modes/lib/hoodride-2026.12.11"
echo "case modes_after: $(stat -c '%a' "$R/dest-modes/bin/hoodride" "$L/priv" "$L/priv/file" "$L/open" "$L/open/file" "$L/ro" "$L/ro/file" | tr '\n' ' ')"
rm -rf "$R/dest-modes" 2>/dev/null
echo "case removable: $([ -e "$R/dest-modes" ] && echo no || echo yes)"


# built from another commit than the one whose scripts install it (round E2)
release 2026.12.12
COMMIT=$OTHER run other_commit 2026.12.12
# no commit given, or not a commit
COMMIT= run no_commit 2026.12.12
COMMIT=HEAD run not_a_commit 2026.12.12
COMMIT=abc123 run short_commit 2026.12.12

# a comment that matches only as a pattern ("." anything): refused
release 2026.12.13 "$R/key.key" 2026.12.13 "hoodride 2026x12x13 hoodride-2026x12x13xtarxgz $C"
run comment_pattern 2026.12.13

# not this form of version
run tiny_year 1.2.3
run month_0 2026.0.0
run old_semver 0.1.0

# a plain-http source, even in test mode: never fetched (HTTPS, or a test's
# file://, only)
SOURCE=http://127.0.0.1:9 run plain_http 2026.12.0

# (round E9) another processor than x86-64: refused before anything is downloaded
mkdir -p "$R/arm"; printf '#!/bin/sh\necho aarch64\n' > "$R/arm/uname"; chmod +x "$R/arm/uname"
RUNPATH="$R/arm:$PATH" run arm_server 2026.12.0
# (round E11) not only aarch64: any processor but x86-64 — and x86-64 itself let through
mkdir -p "$R/riscv" "$R/x86"
printf '#!/bin/sh\necho riscv64\n' > "$R/riscv/uname"; printf '#!/bin/sh\necho x86_64\n' > "$R/x86/uname"
chmod +x "$R/riscv/uname" "$R/x86/uname"
RUNPATH="$R/riscv:$PATH" run riscv_server 2026.12.0
release 2026.12.16
RUNPATH="$R/x86:$PATH" run x86_server 2026.12.16

# (round E10) refused BEFORE anything is downloaded: a stand-in curl, first
# on the PATH, notes every call (no processor, key or minisign check may
# move below the download)
mkdir -p "$R/curllog"
printf '#!/bin/sh
echo "$*" >> "%s/curl.log"
exec "%s" "$@"
' "$R" "$(command -v curl)" > "$R/curllog/curl"
chmod +x "$R/curllog/curl"
rm -f "$R/curl.log"
RUNPATH="$R/curllog:$R/arm:$PATH" run arm_logged 2026.12.0
KEY="$R/nowhere.pub" RUNPATH="$R/curllog:$PATH" run no_key_logged 2026.12.0
rm "$R/nomini/curl"; cp "$R/curllog/curl" "$R/nomini/curl"
RUNPATH="$R/nomini" run no_minisign_logged 2026.12.0
echo "case curl_before_refusals: $(cat "$R/curl.log" 2>/dev/null | wc -l)"
# the logger itself works: a good release downloads through it
release 2026.12.14
RUNPATH="$R/curllog:$PATH" run good_logged 2026.12.14
echo "case curl_good: $(wc -l < "$R/curl.log")"
# (round E10 — rename(2) replaces an EMPTY folder) the folder appearing
# while it downloads: not replaced
mkdir -p "$R/slow"
printf '#!/bin/sh
mkdir -p "%s/dest-appeared"
exec "%s" "$@"
' "$R" "$(command -v curl)" > "$R/slow/curl"
chmod +x "$R/slow/curl"
release 2026.12.15
RUNPATH="$R/slow:$PATH" run appeared 2026.12.15
echo "case appeared_after: $(ls -A "$R/dest-appeared" | wc -l)"

# (round E14) FOLDER.part made by someone else while it downloads: never
# taken over, never removed
mkdir -p "$R/partmaker"
printf '#!/bin/sh\nmkdir -p "%s/dest-part_appeared.part"; echo theirs > "%s/dest-part_appeared.part/marker"\nexec "%s" "$@"\n' "$R" "$R" "$(command -v curl)" > "$R/partmaker/curl"
chmod +x "$R/partmaker/curl"
release 2026.12.17
RUNPATH="$R/partmaker:$PATH" run part_appeared 2026.12.17
echo "case part_appeared_after: $(cat "$R/dest-part_appeared.part/marker" 2>/dev/null || echo GONE) $(ls "$R/dest-part_appeared.part" 2>/dev/null | tr '\n' ' ')"

# (round E15 — facts, not reasons) FOLDER.part that can't be made (its
# folder not writable): mkdir's own reason, never "appeared meanwhile"
mkdir -p "$R/locked"; chmod 0555 "$R/locked"
release 2026.12.18
DEST="$R/locked/rel" run part_unmakeable 2026.12.18
chmod 0755 "$R/locked"

# (round E16) another run's FOLDER.part made right after this run's rename
# (a stand-in mv that renames, then makes it): left alone at exit
mkdir -p "$R/mvafter"
printf '#!/bin/sh\n"%s" "$@" || exit $?\nmkdir -p "%s/dest-after_rename.part"; echo theirs > "%s/dest-after_rename.part/marker"\n' "$(command -v mv)" "$R" "$R" > "$R/mvafter/mv"
chmod +x "$R/mvafter/mv"
release 2026.12.19
RUNPATH="$R/mvafter:$PATH" run after_rename 2026.12.19
echo "case after_rename_part: $(cat "$R/dest-after_rename.part/marker" 2>/dev/null || echo GONE)"

# (wizard part 2) "signed" (the updater: its scripts come IN the release):
# the commit the signature names is taken — kept with it, as the RELEASE
# file names the version; and the step it's at said when asked
release 2026.12.20
COMMIT=signed HOODRIDE_STEPS=1 run signed_good 2026.12.20
echo "case signed_files: $(cat "$R/dest-signed_good/COMMIT" 2>/dev/null) $(cat "$R/dest-signed_good/RELEASE" 2>/dev/null) $(stat -c %a "$R/dest-signed_good/RELEASE" 2>/dev/null)"
# a release installed by deploy.sh VERSION is marked too
echo "case release_file: $(cat "$R/dest-good/RELEASE" 2>/dev/null)"
# "signed" still holds it to this version and this file, and a whole commit
release 2026.12.21 "$R/key.key" 2026.12.21 "hoodride 2026.12.22 hoodride-2026.12.21.tar.gz $C"
COMMIT=signed run signed_other_version 2026.12.21
release 2026.12.23 "$R/key.key" 2026.12.23 "hoodride 2026.12.23 hoodride-2026.12.2.tar.gz $C"
COMMIT=signed run signed_other_file 2026.12.23
release 2026.12.24 "$R/key.key" 2026.12.24 "hoodride 2026.12.24 hoodride-2026.12.24.tar.gz abc123"
COMMIT=signed run signed_short_commit 2026.12.24
release 2026.12.25 "$R/key.key" 2026.12.25 "hoodride 2026x12x25 hoodride-2026x12x25xtarxgz $C"
COMMIT=signed run signed_pattern 2026.12.25
release 2026.12.26 "$R/key.key" 2026.12.26 "hoodride 2026.12.26 hoodride-2026.12.26.tar.gz $C extra"
COMMIT=signed run signed_extra 2026.12.26
# signed with another key: refused as ever
release 2026.12.27 "$R/other.key"
COMMIT=signed run signed_other_key 2026.12.27
# a RELEASE file that came in the download is replaced, never written through
release 2026.12.28
mkdir -p "$R/app-2026.12.28"; ln -sf /etc/passwd "$R/app-2026.12.28/RELEASE"
f="$R/served/v2026.12.28/hoodride-2026.12.28.tar.gz"
tar czf "$f" -C "$R/app-2026.12.28" . && minisign -S -s "$R/key.key" -m "$f" -x "$f.minisig" -t "hoodride 2026.12.28 hoodride-2026.12.28.tar.gz $C" >/dev/null
run release_link 2026.12.28
echo "case release_link_file: $([ -L "$R/dest-release_link/RELEASE" ] && echo LINK || cat "$R/dest-release_link/RELEASE")"

# every run's temporary folder removed, whatever happened
echo "case temp_left: $(find "$R/tmp" -mindepth 1 | wc -l)"
