#!/bin/bash
# probe-testflight.sh — archive the mobile probe and upload it to
# TestFlight (internal testing only).
#
# Signing uses the App Store Connect API key from ~/.asc/config with
# `-allowProvisioningUpdates`; no Apple ID is signed in to Xcode. The
# distribution certificate is cloud-managed. Side effects outside the
# repo, inherent to Xcode's automatic signing: Xcode keeps an
# API-created development certificate in the login keychain and caches
# provisioning profiles under ~/Library/Developer/Xcode/UserData/.
# Build products stay in build/probe/ (own -derivedDataPath).
#
# Team ID: read from the gitignored scripts/release.local.env
# (DEVELOPER_ID_APPLICATION="… (TEAMID)") or PROBE_TEAM_ID, so it never
# lands in the public repo. Logs and ExportOptions.plist under build/
# contain account identifiers; don't paste them anywhere public.
#
# Versions follow the repo scheme: MARKETING_VERSION 0.<commit-count>.0,
# GitDescribe v0.<commit-count>.0-<sha9>. CFBundleVersion is a UTC
# timestamp (YYYYMMDDHHMM) so every upload is unique even from the same
# commit; Xcode is told not to renumber it.
#
# Only a clean, committed tree is uploaded. Needs the App Store Connect
# app record for dev.frostman.PhotoXProbe (created once by the owner).
set -euo pipefail
cd "$(dirname "$0")/.."

log() { echo "[probe-testflight] $*"; }
die() { echo "[probe-testflight] $*" >&2; exit 1; }

command -v xcodegen >/dev/null || die "xcodegen missing (brew install xcodegen)"
# The probe checks its parsers against this on device; a build without it
# can't run tests 5–6 (it's gitignored, so it isn't part of the clean tree).
[[ -f build/probe/golden/golden.json ]] || die "build/probe/golden/golden.json missing — run: just probe-golden"
grep -q '"exiftool":"none"' build/probe/golden/golden.json \
  && die "build/probe/golden/golden.json is the build stub — run: just probe-golden"
[[ -z "$(git status --porcelain)" ]] || die "working tree not clean; commit first"
HEAD_SHA=$(git rev-parse HEAD)

ASC_CONFIG="${HOME}/.asc/config"
[[ -f "${ASC_CONFIG}" ]] || die "${ASC_CONFIG} missing (App Store Connect API key config)"
# shellcheck disable=SC1090
source "${ASC_CONFIG}"
: "${ASC_KEY_ID:?ASC_KEY_ID missing in ~/.asc/config}"
: "${ASC_ISSUER_ID:?ASC_ISSUER_ID missing in ~/.asc/config}"
: "${ASC_KEY_PATH:?ASC_KEY_PATH missing in ~/.asc/config}"
[[ -r "${ASC_KEY_PATH}" ]] || die "API key file not readable: ${ASC_KEY_PATH}"
AUTH=(-allowProvisioningUpdates -authenticationKeyPath "${ASC_KEY_PATH}"
      -authenticationKeyID "${ASC_KEY_ID}" -authenticationKeyIssuerID "${ASC_ISSUER_ID}")

TEAM="${PROBE_TEAM_ID:-}"
if [[ -z "${TEAM}" && -f scripts/release.local.env ]]; then
  # shellcheck disable=SC1091
  TEAM=$(source scripts/release.local.env; sed -nE 's/.*\(([A-Z0-9]{10})\)$/\1/p' <<<"${DEVELOPER_ID_APPLICATION:-}")
fi
[[ "${TEAM}" =~ ^[A-Z0-9]{10}$ ]] || die "team ID not found or malformed (scripts/release.local.env or PROBE_TEAM_ID)"

COMMITS=$(git rev-list --count HEAD)
SHA9=$(git rev-parse --short=9 HEAD)
MARKETING="0.${COMMITS}.0"
BUILD=$(date -u +%Y%m%d%H%M)
DESCRIBE="v${MARKETING}-${SHA9}"

OUT=build/probe/testflight
rm -rf "${OUT}"; mkdir -p "${OUT}"
(cd Probes/MobileProbe && xcodegen generate --quiet)

log "archive ${DESCRIBE} (build ${BUILD}) → ${OUT}/archive.log"
if ! xcodebuild archive -project Probes/MobileProbe/PhotoXProbe.xcodeproj -scheme PhotoXProbe \
    -configuration Release -destination 'generic/platform=iOS' \
    -derivedDataPath "${OUT}/DerivedData" \
    -archivePath "${OUT}/PhotoXProbe.xcarchive" \
    DEVELOPMENT_TEAM="${TEAM}" MARKETING_VERSION="${MARKETING}" \
    CURRENT_PROJECT_VERSION="${BUILD}" GIT_DESCRIBE="${DESCRIBE}" \
    "${AUTH[@]}" > "${OUT}/archive.log" 2>&1; then
  grep -E 'error:' "${OUT}/archive.log" | sort -u | head -20 || true
  die "archive failed; nothing uploaded (see ${OUT}/archive.log)"
fi

# The tree must still be exactly what was checked at the start.
[[ -z "$(git status --porcelain)" && "$(git rev-parse HEAD)" == "${HEAD_SHA}" ]] \
  || die "tree changed during the archive; nothing uploaded"

cat > "${OUT}/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>${TEAM}</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>testFlightInternalTestingOnly</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST

log "upload → ${OUT}/upload.log"
if ! xcodebuild -exportArchive -archivePath "${OUT}/PhotoXProbe.xcarchive" \
    -exportPath "${OUT}/export" -exportOptionsPlist "${OUT}/ExportOptions.plist" \
    "${AUTH[@]}" > "${OUT}/upload.log" 2>&1; then
  grep -E 'error:|Error' "${OUT}/upload.log" | sort -u | head -20 || true
  die "upload failed (see ${OUT}/upload.log)"
fi
grep -qE 'EXPORT SUCCEEDED|Upload succeeded' "${OUT}/upload.log" \
  || die "xcodebuild exited 0 but the log shows no successful upload (see ${OUT}/upload.log)"

log "uploaded PhotoX Probe ${MARKETING} (${BUILD}) · ${DESCRIBE}"
log "App Store Connect processes it in ~5–20 min; then it appears in TestFlight."
