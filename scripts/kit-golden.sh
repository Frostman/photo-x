#!/bin/bash
# kit-golden.sh — expected metadata for the PhotoXKit reader's golden tests.
#
# Runs the bundled exiftool READ-ONLY (-j -G1 -n, no write options) over the
# local sample/ shoot and writes build/kit/golden/metadata.json, keyed by
# file name. PhotoXMetadataTests compare the native reader against it (raw
# numbers, not display strings) and skip with a message when it's absent.
# exiftool stays a separate program used only here, as the oracle.
#
# Never point this at /Volumes: working cards are untouchable.
set -euo pipefail
cd "$(dirname "$0")/.."

die() { echo "[kit-golden] $*" >&2; exit 1; }

EXIFTOOL=Resources/exiftool/exiftool
SAMPLE=sample
OUT=build/kit/golden
[[ -x "${EXIFTOOL}" ]] || die "${EXIFTOOL} missing — run: just bootstrap"
[[ -d "${SAMPLE}" ]] || die "${SAMPLE}/ missing (local sample shoot)"

TAGS=(
  # Standard EXIF.
  -IFD0:Make -IFD0:Model -IFD0:Orientation -ExifIFD:LensModel
  -ExifIFD:DateTimeOriginal -ExifIFD:SubSecTimeOriginal -ExifIFD:OffsetTimeOriginal
  -ExifIFD:ExposureTime -ExifIFD:FNumber -ExifIFD:ISO -ExifIFD:FocalLength
  -ExifIFD:FocalLengthIn35mmFormat -ExifIFD:ExifImageWidth -ExifIFD:ExifImageHeight
  # HEIF container rotation (irot).
  -QuickTime:Rotation
  # Sony maker note.
  -Sony:SequenceNumber -Sony:ReleaseMode
  -Sony:FocusLocation -Sony:FocusFrameSize
  -Sony:FocusMode -Sony:AFAreaModeSetting -Sony:AFTracking -Sony:AFAreaMode
  -Sony:FocusPosition2 -Sony:CameraOrientation
  -Sony:SequenceImageNumber -Sony:SequenceLength -Sony:SequenceFileNumber
  -Sony:FocalPlaneAFPointsUsed -Sony:FocalPlaneAFPointArea
)
for i in $(seq 1 15); do TAGS+=("-Sony:FocalPlaneAFPointLocation${i}"); done

shopt -s nullglob nocaseglob
IMAGES=()
for f in "${SAMPLE}"/*.{arw,hif,heif,heic,jpg,jpeg}; do [[ -f "${f}" ]] && IMAGES+=("${f}"); done
shopt -u nocaseglob
(( ${#IMAGES[@]} )) || die "no HIF/JPG/ARW files in ${SAMPLE}/"

mkdir -p "${OUT}"
# A failed run must not leave the previous golden file for the tests.
rm -f "${OUT}/metadata.json"
# -config "": ignore any personal ~/.ExifTool_config, so the oracle is the stock one.
# Any unreadable file fails the whole run: the oracle must cover every photo.
"${EXIFTOOL}" -config "" -j -G1 -n "${TAGS[@]}" "${IMAGES[@]}" > "${OUT}/metadata.raw.json" 2> "${OUT}/exiftool.err" \
  || die "exiftool failed on at least one file (see ${OUT}/exiftool.err)"
VERSION=$("${EXIFTOOL}" -config "" -ver) || die "exiftool -ver failed"

python3 -I - "${OUT}" "${VERSION}" <<'PY'
import json, os, sys
out, ver = sys.argv[1], sys.argv[2]
with open(f"{out}/metadata.raw.json", encoding="utf-8") as f:
    files = {os.path.basename(e.pop("SourceFile")): e for e in json.load(f)}
tmp = f"{out}/metadata.json.tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump({"exiftool": ver, "files": files}, f, separators=(",", ":"), sort_keys=True)
os.replace(tmp, f"{out}/metadata.json")
print(f"[kit-golden] wrote {out}/metadata.json: {len(files)} images (exiftool {ver})")
PY
