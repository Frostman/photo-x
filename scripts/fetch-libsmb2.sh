#!/bin/bash
# Idempotent: puts libsmb2 (the SMB client library behind direct SMB in the
# mobile app) into Packages/PhotoXSMB/Sources/CSMB2 at a pinned commit.
# Only the client library is copied (lib/ and its headers; LGPL-2.1-or-later,
# see THIRD_PARTY_LICENSES/libsmb2-LGPL-2.1.txt), never DCE/RPC, examples or
# tests. The copied files are gitignored: this script is how a clone gets them
# (run by scripts/bootstrap.sh and before every mobile build). PhotoX's own
# patches to the library (Packages/PhotoXSMB/patches/*.patch, LGPL like the
# library; each changed file says so at its top) are applied on top, in name
# order; a changed patch fetches again.
# Hermetic to this repo: writes only inside Packages/PhotoXSMB and a temp
# folder under build/ that it removes; never runs sudo.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

# libsmb2 master, reviewed for the direct SMB prototype. Fetched by full
# commit hash and checked after checkout, so the bytes are exactly that
# commit's (git verifies every object against it).
LIBSMB2_COMMIT="e6b47fe4bea553aa4297810f67989d9158555b88"
LIBSMB2_REPO="https://github.com/sahlberg/libsmb2.git"

DEST=Packages/PhotoXSMB/Sources/CSMB2
STAMP="$DEST/vendor/.commit"
PATCHES=(Packages/PhotoXSMB/patches/*.patch)
[[ -e "${PATCHES[0]}" ]] || PATCHES=()
# What's built: the commit, and a digest of the patches applied to it.
if [[ ${#PATCHES[@]} -gt 0 ]]; then
  BUILT="$LIBSMB2_COMMIT+$(cat "${PATCHES[@]}" | shasum -a 256 | cut -c1-16)"
else
  BUILT="$LIBSMB2_COMMIT"
fi

FORCE=0
for a in "$@"; do
  case "$a" in
    --force) FORCE=1 ;;
    *) echo "usage: $0 [--force]" >&2; exit 2 ;;
  esac
done

if [[ $FORCE -eq 0 && -f "$STAMP" && "$(cat "$STAMP")" == "$BUILT" \
      && -f "$DEST/include/smb2/libsmb2.h" ]]; then
  exit 0
fi

[[ -d "$DEST" ]] || { echo "[libsmb2] $DEST missing (wrong checkout?)" >&2; exit 1; }

echo "[libsmb2] fetching ${LIBSMB2_COMMIT:0:9}"
mkdir -p build
WORK=$(mktemp -d build/libsmb2.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
git -C "$WORK" init -q src
git -C "$WORK/src" fetch -q --depth 1 "$LIBSMB2_REPO" "$LIBSMB2_COMMIT"
git -C "$WORK/src" -c advice.detachedHead=false checkout -q FETCH_HEAD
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

# Staged next to the source first, then moved in: a failed copy never
# leaves a half-filled folder behind a valid stamp.
STAGE="$WORK/stage"
mkdir -p "$STAGE/vendor/lib" "$STAGE/vendor/internal" "$STAGE/smb2"
# The library's sources (not the other platforms' folders or build files).
cp "$SRC"/lib/*.c "$SRC"/lib/*.h "$STAGE/vendor/lib/"
# Its private headers, and Apple's config.h as the config.h it includes.
cp "$SRC"/include/*.h "$STAGE/vendor/internal/"
cp "$SRC/include/apple/config.h" "$STAGE/vendor/internal/config.h"
# The public headers, under include/ so Swift sees them as <smb2/…>.
cp "$SRC"/include/smb2/*.h "$STAGE/smb2/"
cp "$SRC/COPYING" "$SRC/LICENCE-LGPL-2.1.txt" "$STAGE/vendor/"
echo "$BUILT" > "$STAGE/vendor/.commit"
# Fresh copy: nothing left from an older pin.
rm -rf "$DEST/vendor" "$DEST/include/smb2"
mv "$STAGE/vendor" "$DEST/vendor"
mv "$STAGE/smb2" "$DEST/include/smb2"
rm -rf "$WORK"
trap - EXIT
echo "[libsmb2]   → $DEST ($(find "$DEST/vendor/lib" -name '*.c' | wc -l | tr -d ' ') sources)"
