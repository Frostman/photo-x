#!/bin/bash
# libsmb2 (the SMB client library behind direct SMB in the mobile app) lives
# in the repo, in its own folder: Packages/PhotoXSMB/Sources/CSMB2/libsmb2
# (LGPL-2.1-or-later, its COPYING and licence text beside it). It's the
# pinned upstream commit's client library (lib/ and its headers, in
# upstream's layout; never DCE/RPC, examples or tests) with PhotoX's patches
# (Packages/PhotoXSMB/patches/*.patch, LGPL like the library; each changed
# file says so at its top) applied in name order. Nobody edits that folder
# by hand: change the pin or a patch, run this script, review the diff and
# commit it.
#
#   fetch-libsmb2.sh           rebuilds the folder from upstream + patches
#   fetch-libsmb2.sh --check   rebuilds it under build/ and compares it with
#                              the folder byte for byte; writes nothing in
#                              the repo
#
# Hermetic to this repo: writes only inside that folder and a temp folder
# under build/ that it removes; never runs sudo.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

# libsmb2 master, reviewed for the direct SMB prototype. Fetched by full
# commit hash and checked after checkout, so the bytes are exactly that
# commit's (git verifies every object against it).
LIBSMB2_COMMIT="e6b47fe4bea553aa4297810f67989d9158555b88"
LIBSMB2_REPO="https://github.com/sahlberg/libsmb2.git"

DEST=Packages/PhotoXSMB/Sources/CSMB2/libsmb2
PATCHES=(Packages/PhotoXSMB/patches/*.patch)
[[ -e "${PATCHES[0]}" ]] || PATCHES=()
# What's built: the commit, and a digest of the patches applied to it.
if [[ ${#PATCHES[@]} -gt 0 ]]; then
  BUILT="$LIBSMB2_COMMIT+$(cat "${PATCHES[@]}" | shasum -a 256 | cut -c1-16)"
else
  BUILT="$LIBSMB2_COMMIT"
fi

CHECK=0
for a in "$@"; do
  case "$a" in
    --check) CHECK=1 ;;
    *) echo "usage: $0 [--check]" >&2; exit 2 ;;
  esac
done

[[ -d Packages/PhotoXSMB/Sources/CSMB2 ]] \
  || { echo "[libsmb2] Packages/PhotoXSMB/Sources/CSMB2 missing (wrong checkout?)" >&2; exit 1; }

echo "[libsmb2] fetching ${LIBSMB2_COMMIT:0:9}"
mkdir -p build
WORK=$(mktemp -d build/libsmb2.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
git -C "$WORK" init -q src
git -C "$WORK/src" fetch -q --depth 1 "$LIBSMB2_REPO" "$LIBSMB2_COMMIT"
# (autocrlf off: upstream's bytes as they are, whatever the user's config.)
git -C "$WORK/src" -c advice.detachedHead=false -c core.autocrlf=false checkout -q FETCH_HEAD
ACTUAL=$(git -C "$WORK/src" rev-parse HEAD)
if [[ "$ACTUAL" != "$LIBSMB2_COMMIT" ]]; then
  echo "[libsmb2] got $ACTUAL, expected $LIBSMB2_COMMIT" >&2
  exit 1
fi
SRC="$WORK/src"
# (Bash 3.2 with set -u: an empty array can't be expanded plainly.)
for patch in ${PATCHES[@]+"${PATCHES[@]}"}; do
  echo "[libsmb2]   applying $(basename "$patch")"
  git -C "$SRC" apply --whitespace=nowarn "$PWD/$patch"
done

# The folder as it should be, staged first: a failed copy never leaves a
# half-filled folder behind.
STAGE="$WORK/libsmb2"
mkdir -p "$STAGE/lib" "$STAGE/include/smb2" "$STAGE/include/apple"
# The library's sources (not the other platforms' folders or build files).
cp "$SRC"/lib/*.c "$SRC"/lib/*.h "$STAGE/lib/"
# Its private headers, its public ones (<smb2/…>) and Apple's config.h.
cp "$SRC"/include/*.h "$STAGE/include/"
cp "$SRC"/include/smb2/*.h "$STAGE/include/smb2/"
cp "$SRC/include/apple/config.h" "$STAGE/include/apple/"
cp "$SRC/COPYING" "$SRC/LICENCE-LGPL-2.1.txt" "$STAGE/"
PATCH_LIST=""
for patch in ${PATCHES[@]+"${PATCHES[@]}"}; do
  PATCH_LIST+="- $(basename "$patch")"$'\n'
done
cat > "$STAGE/README.PhotoX.md" <<EOF
# libsmb2, as built into PhotoX

This folder is libsmb2 (https://github.com/sahlberg/libsmb2), the SMB client
library inside the PhotoX mobile app. It's licensed under the GNU Lesser
General Public License 2.1 or later (COPYING, LICENCE-LGPL-2.1.txt), not
under PhotoX's Apache-2.0 licence.

It holds upstream commit $LIBSMB2_COMMIT's
client library (lib/ and the headers it needs, in upstream's layout) with
PhotoX's changes applied, from Packages/PhotoXSMB/patches:

${PATCH_LIST}
Each changed file says so at its top. The changes are under the same licence
as the library. Upstream's build files, other platforms' folders, examples,
utilities and tests aren't here; Packages/PhotoXSMB/Package.swift is how this
folder is built.

scripts/fetch-libsmb2.sh makes this folder: change a patch (or the pinned
commit), run the script and commit the result. \`scripts/fetch-libsmb2.sh
--check\` confirms the folder is exactly upstream plus the patches.

Build: $BUILT
EOF

# A file git would ignore never gets committed, so the repo wouldn't hold
# the whole library: refuse that.
ignored_in() {
  local ignored
  ignored=$(git ls-files --others --ignored --exclude-standard -- "$1")
  [[ -z "$ignored" ]] && return 1
  echo "$ignored" | head -10 >&2
  return 0
}

if [[ $CHECK -eq 1 ]]; then
  if ignored_in "$DEST"; then
    echo "[libsmb2] git ignores these files in $DEST, so they'd never be committed" >&2
    exit 1
  fi
  if [[ -d "$DEST" ]] && diff -r "$STAGE" "$DEST" > "$WORK/diff" 2>&1; then
    echo "[libsmb2]   $DEST is upstream ${LIBSMB2_COMMIT:0:9} with ${#PATCHES[@]} patches, byte for byte"
    exit 0
  fi
  head -40 "$WORK/diff" >&2 || true
  echo "[libsmb2] $DEST differs from upstream + patches (run scripts/fetch-libsmb2.sh and review the diff)" >&2
  exit 1
fi

# The old folder moves aside first (removed with the temp folder), so a
# failed move leaves it in place.
[[ -d "$DEST" ]] && mv "$DEST" "$WORK/old"
mv "$STAGE" "$DEST"
rm -rf "$WORK"
trap - EXIT
if ignored_in "$DEST"; then
  echo "[libsmb2] git ignores these files in $DEST: fix that before committing" >&2
  exit 1
fi
echo "[libsmb2]   → $DEST ($(find "$DEST/lib" -name '*.c' | wc -l | tr -d ' ') sources); review and commit the diff"
