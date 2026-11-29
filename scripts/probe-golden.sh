#!/bin/bash
# probe-golden.sh — expected metadata + XMP values for the mobile probe.
#
# Runs the bundled exiftool READ-ONLY (-j -G1 -n, no write options) over
# the local sample/ shoot and writes build/probe/golden/golden.json, which
# the probe app bundles to check its native Sony maker-note parser (test 5)
# and its XMP reads (test 6) on device. Matching is by file name, so the
# card/SSD under test must hold a copy of the same sample/.
#
# Never point this at /Volumes: working cards are untouchable.
set -euo pipefail
cd "$(dirname "$0")/.."

log() { echo "[probe-golden] $*"; }
die() { echo "[probe-golden] $*" >&2; exit 1; }

EXIFTOOL=Resources/exiftool/exiftool
SAMPLE=sample
OUT=build/probe/golden
[[ -x "${EXIFTOOL}" ]] || die "${EXIFTOOL} missing — run: just bootstrap"
[[ -d "${SAMPLE}" ]] || die "${SAMPLE}/ missing (local sample shoot)"

# The tags the native parser produces; values are raw numbers (-n).
TAGS=(
  -Sony:SequenceNumber -Sony:ReleaseMode
  -Sony:FocusLocation -Sony:FocusFrameSize
  -Sony:FocusMode -Sony:AFAreaModeSetting -Sony:AFTracking -Sony:AFAreaMode
  -Sony:FocalPlaneAFPointsUsed -Sony:FocalPlaneAFPointArea
)
for i in $(seq 1 15); do TAGS+=("-Sony:FocalPlaneAFPointLocation${i}"); done
TAGS+=(
  -Sony:CameraOrientation -Sony:SequenceImageNumber -Sony:SequenceLength
  -Sony:SequenceFileNumber -Sony:FocusPosition2 -Composite:FocusDistance2
  -IFD0:Orientation -QuickTime:Rotation -ExifIFD:FocalLengthIn35mmFormat
)

shopt -s nullglob nocaseglob
IMAGES=("${SAMPLE}"/*.hif "${SAMPLE}"/*.jpg "${SAMPLE}"/*.arw)
XMPS=("${SAMPLE}"/*.xmp)
shopt -u nocaseglob
(( ${#IMAGES[@]} )) || die "no HIF/JPG/ARW files in ${SAMPLE}/"

mkdir -p "${OUT}"
log "exiftool (read-only) on ${#IMAGES[@]} images, ${#XMPS[@]} sidecars"
"${EXIFTOOL}" -j -G1 -n "${TAGS[@]}" "${IMAGES[@]}" > "${OUT}/metadata.raw.json" 2> "${OUT}/exiftool.err" \
  || die "exiftool failed on images (see ${OUT}/exiftool.err)"
if (( ${#XMPS[@]} )); then
  "${EXIFTOOL}" -j -G1 -n -XMP-xmp:Rating -XMP-xmp:Label "${XMPS[@]}" > "${OUT}/xmp.raw.json" 2>> "${OUT}/exiftool.err" \
    || die "exiftool failed on sidecars (see ${OUT}/exiftool.err)"
else
  echo '[]' > "${OUT}/xmp.raw.json"
fi

python3 -I - "${OUT}" "$("${EXIFTOOL}" -ver)" <<'PY'
import json, os, sys
out, ver = sys.argv[1], sys.argv[2]
meta = {os.path.basename(e.pop("SourceFile")): e for e in json.load(open(f"{out}/metadata.raw.json"))}
xmp = {}
for e in json.load(open(f"{out}/xmp.raw.json")):
    stem = os.path.splitext(os.path.basename(e.pop("SourceFile")))[0]
    xmp[stem] = {"rating": e.get("XMP-xmp:Rating"), "label": e.get("XMP-xmp:Label")}
json.dump({"exiftool": ver, "metadata": meta, "xmp": xmp},
          open(f"{out}/golden.json", "w"), separators=(",", ":"), sort_keys=True)
print(f"[probe-golden] wrote {out}/golden.json: {len(meta)} images, {len(xmp)} sidecars (exiftool {ver})")
PY
