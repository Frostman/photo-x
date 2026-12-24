#!/bin/bash
# Idempotent: materialises ThirdParty/libraw/ + Resources/exiftool/, then
# regenerates the Xcode project. (libsmb2, for the mobile app, is committed in
# Packages/PhotoXSMB/Sources/CSMB2/libsmb2; see scripts/fetch-libsmb2.sh.)
# Hermetic to this repo — never writes outside $(git rev-parse --show-toplevel), never runs sudo.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

LIBRAW_VERSION="0.22.1"
# Pull the macOS deployment floor from project.yml so the .a is
# built against the same SDK the app links against. Without this,
# clang defaults to the current SDK's max (macOS 26 today) and ld
# emits "object file was built for newer macOS version" warnings
# on every link.
MACOS_MIN=$(awk -F'"' '/MACOSX_DEPLOYMENT_TARGET:/ {print $2; exit}' project.yml)
if [[ -z "$MACOS_MIN" ]]; then
  echo "[bootstrap] could not parse MACOSX_DEPLOYMENT_TARGET from project.yml" >&2
  exit 1
fi
# exiftool.org only keeps the latest production release at a known URL;
# discover it from the homepage instead of pinning a version that 404s later.

FORCE=0
VERIFY=0
for a in "$@"; do
  case "$a" in
    --force)  FORCE=1 ;;
    --verify) VERIFY=1 ;;
    *) echo "usage: $0 [--force] [--verify]" >&2; exit 2 ;;
  esac
done

command -v xcodegen >/dev/null || { echo "[bootstrap] xcodegen missing (brew install xcodegen)" >&2; exit 1; }
command -v curl     >/dev/null || { echo "[bootstrap] curl missing" >&2; exit 1; }
command -v tar      >/dev/null || { echo "[bootstrap] tar missing" >&2; exit 1; }
# LibRaw's ./configure aborts without pkg-config even with every optional dep disabled.
command -v pkg-config >/dev/null || { echo "[bootstrap] pkg-config missing (brew install pkgconf)" >&2; exit 1; }

# ── LibRaw ──────────────────────────────────────────────────────────────────
if [[ $FORCE -eq 1 || ! -f ThirdParty/libraw/lib/libraw_r.a ]]; then
  echo "[bootstrap] building LibRaw $LIBRAW_VERSION (static, deps-disabled)"
  WORK=$(mktemp -d)
  trap 'rm -rf "$WORK"' EXIT
  (
    cd "$WORK"
    curl -fsSL "https://www.libraw.org/data/LibRaw-${LIBRAW_VERSION}.tar.gz" | tar xz
    cd "LibRaw-${LIBRAW_VERSION}"
    ./configure \
      --enable-static --disable-shared \
      --disable-examples \
      --disable-jpeg --disable-jasper --disable-lcms \
      --disable-openmp \
      CFLAGS="-arch arm64 -O3 -mmacosx-version-min=${MACOS_MIN}" \
      CXXFLAGS="-arch arm64 -O3 -mmacosx-version-min=${MACOS_MIN}" >/dev/null
    make -j"$(sysctl -n hw.ncpu)" >/dev/null
  )
  rm -rf ThirdParty/libraw
  mkdir -p ThirdParty/libraw/lib ThirdParty/libraw/include/libraw
  cp "$WORK/LibRaw-${LIBRAW_VERSION}/lib/.libs/libraw_r.a" ThirdParty/libraw/lib/
  cp "$WORK/LibRaw-${LIBRAW_VERSION}/libraw/"*.h           ThirdParty/libraw/include/libraw/
  rm -rf "$WORK"
  trap - EXIT
  echo "[bootstrap]   → ThirdParty/libraw/lib/libraw_r.a ($(stat -f%z ThirdParty/libraw/lib/libraw_r.a) bytes)"
else
  echo "[bootstrap] LibRaw cached (use --force to rebuild)"
fi

# ── ExifTool ────────────────────────────────────────────────────────────────
if [[ $FORCE -eq 1 || ! -x Resources/exiftool/exiftool ]]; then
  # exiftool.org no longer serves the tarball itself — the homepage links to
  # the download host (SourceForge as of 13.64). Use the homepage's href
  # rather than building a URL, then verify against exiftool.org's own
  # published SHA-256 so the mirror is never trusted blindly.
  EXIFTOOL_URL=$(curl -fsSL https://exiftool.org/ \
    | grep -oE 'href="[^"]*Image-ExifTool-[0-9.]+\.tar\.gz[^"]*"' \
    | sed -n '1s/^href="\(.*\)"$/\1/p')
  case "$EXIFTOOL_URL" in
    "")      ;;
    http*)   ;;
    *)       EXIFTOOL_URL="https://exiftool.org/${EXIFTOOL_URL#/}" ;;
  esac
  EXIFTOOL_VERSION=$(printf '%s\n' "$EXIFTOOL_URL" \
    | sed -nE 's/.*Image-ExifTool-([0-9.]+)\.tar\.gz.*/\1/p')
  if [[ -z "$EXIFTOOL_VERSION" ]]; then
    echo "[bootstrap] could not discover ExifTool download link from exiftool.org" >&2
    exit 1
  fi
  EXIFTOOL_SHA256=$(curl -fsSL https://exiftool.org/checksums.txt \
    | awk -v k="SHA2-256(Image-ExifTool-${EXIFTOOL_VERSION}.tar.gz)=" '$1 == k { print $2 }' \
    | sed -n 1p)
  if [[ -z "$EXIFTOOL_SHA256" ]]; then
    echo "[bootstrap] no SHA-256 for ExifTool $EXIFTOOL_VERSION in exiftool.org/checksums.txt" >&2
    exit 1
  fi
  echo "[bootstrap] fetching ExifTool $EXIFTOOL_VERSION ($EXIFTOOL_URL)"
  WORK=$(mktemp -d)
  trap 'rm -rf "$WORK"' EXIT
  curl -fsSL -o "$WORK/exiftool.tar.gz" "$EXIFTOOL_URL"
  ACTUAL_SHA256=$(shasum -a 256 "$WORK/exiftool.tar.gz" | awk '{ print $1 }')
  if [[ "$ACTUAL_SHA256" != "$EXIFTOOL_SHA256" ]]; then
    echo "[bootstrap] ExifTool checksum mismatch: got $ACTUAL_SHA256, expected $EXIFTOOL_SHA256" >&2
    exit 1
  fi
  tar xzf "$WORK/exiftool.tar.gz" -C "$WORK"
  rm -rf Resources/exiftool
  mkdir -p Resources/exiftool
  cp    "$WORK/Image-ExifTool-${EXIFTOOL_VERSION}/exiftool" Resources/exiftool/
  cp -R "$WORK/Image-ExifTool-${EXIFTOOL_VERSION}/lib"      Resources/exiftool/
  chmod +x Resources/exiftool/exiftool
  rm -rf "$WORK"
  trap - EXIT
  VER_OUT=$(/usr/bin/perl Resources/exiftool/exiftool -ver 2>/dev/null || echo "?")
  echo "[bootstrap]   → Resources/exiftool/exiftool (Image::ExifTool $VER_OUT)"
else
  echo "[bootstrap] ExifTool cached (use --force to refetch)"
fi

# ── Test SMB server (impacket, for the direct-SMB tests) ────────────────────
echo "[bootstrap] test SMB server venv"
./scripts/smb-test-server.sh setup

# ── Project regen ───────────────────────────────────────────────────────────
echo "[bootstrap] xcodegen"
xcodegen >/dev/null

# ── Optional verification ───────────────────────────────────────────────────
if [[ $VERIFY -eq 1 ]]; then
  echo "[bootstrap] running release.sh --verify-only"
  bash scripts/release.sh --verify-only
fi

echo "[bootstrap] OK"
