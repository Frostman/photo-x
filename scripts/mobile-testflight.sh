#!/bin/bash
# mobile-testflight.sh — archive the PhotoX mobile app (Apps/PhotoXMobile,
# dev.frostman.PhotoX) and upload it to TestFlight.
#
# Uploads aren't marked internal-only, so a build can also be attached to
# an App Store release draft. The script itself only ever delivers to the
# internal Dev group (testflight-group refuses external groups); external
# testing and App Store submission stay manual.
#
# Signing: the App Store Connect API key from ~/.asc/config with
# -allowProvisioningUpdates; no Apple ID in Xcode; cloud-managed
# distribution certificate. Side effects outside the repo, inherent to
# Xcode's automatic signing: an API-created development certificate in the
# login keychain and provisioning profiles cached under
# ~/Library/Developer/Xcode/UserData/. Build products stay in
# build/mobile/testflight/ (own -derivedDataPath).
#
# Team ID: read from the gitignored scripts/release.local.env
# (DEVELOPER_ID_APPLICATION="… (TEAMID)") or MOBILE_TEAM_ID, so it never
# lands in the public repo. Logs and ExportOptions.plist under build/
# contain account identifiers; don't paste them anywhere public.
#
# Versions: MARKETING_VERSION 0.<commit-count>.0, GitDescribe
# v0.<commit-count>.0-<sha9>, CFBundleVersion a UTC timestamp
# (YYYYMMDDHHMM) so every upload is unique; Xcode doesn't renumber it.
#
# Only a clean, committed tree is uploaded, and only a Release build: the
# script refuses an archive that still contains the Debug-only test hooks.
# Needs the App Store Connect app record for dev.frostman.PhotoX.
#
# After the upload it waits for processing and adds the build to the
# internal "Dev" group (scripts/testflight-group.sh).
set -euo pipefail
cd "$(dirname "$0")/.."

log() { echo "[mobile-testflight] $*"; }
die() { echo "[mobile-testflight] $*" >&2; exit 1; }

BUNDLE_ID=dev.frostman.PhotoX
DEV_GROUP=Dev   # internal TestFlight group that gets every upload
PROJECT_DIR=Apps/PhotoXMobile
PROJECT="${PROJECT_DIR}/PhotoXMobile.xcodeproj"
SCHEME=PhotoXMobile

command -v xcodegen >/dev/null || die "xcodegen missing (brew install xcodegen)"
[[ -z "$(git status --porcelain)" ]] || die "working tree not clean; commit first"
HEAD_SHA=$(git rev-parse HEAD)
BRANCH=$(git rev-parse --abbrev-ref HEAD)
[[ "${BRANCH}" == master ]] || log "note: uploading from branch ${BRANCH}, not master"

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

TEAM="${MOBILE_TEAM_ID:-}"
if [[ -z "${TEAM}" && -f scripts/release.local.env ]]; then
  # shellcheck disable=SC1091
  TEAM=$(source scripts/release.local.env; sed -nE 's/.*\(([A-Z0-9]{10})\)$/\1/p' <<<"${DEVELOPER_ID_APPLICATION:-}")
fi
[[ "${TEAM}" =~ ^[A-Z0-9]{10}$ ]] || die "team ID not found or malformed (scripts/release.local.env or MOBILE_TEAM_ID)"

COMMITS=$(git rev-list --count HEAD)
SHA9=$(git rev-parse --short=9 HEAD)
MARKETING="0.${COMMITS}.0"
BUILD=$(date -u +%Y%m%d%H%M)
DESCRIBE="v${MARKETING}-${SHA9}"

OUT=build/mobile/testflight
ARCHIVE="${OUT}/PhotoXMobile.xcarchive"
rm -rf "${OUT}"; mkdir -p "${OUT}"
# The committed libsmb2 must be exactly the pinned upstream commit plus
# PhotoX's patches (it's what the repo offers as the library's source). The
# clean-tree checks then make the archive match the commit it names.
./scripts/fetch-libsmb2.sh --check || die "libsmb2 check failed (see above); nothing uploaded"
(cd "${PROJECT_DIR}" && xcodegen generate --quiet)

log "archive ${DESCRIBE} (build ${BUILD}) → ${OUT}/archive.log"
if ! xcodebuild archive -project "${PROJECT}" -scheme "${SCHEME}" \
    -configuration Release -destination 'generic/platform=iOS' \
    -derivedDataPath "${OUT}/DerivedData" -archivePath "${ARCHIVE}" \
    DEVELOPMENT_TEAM="${TEAM}" MARKETING_VERSION="${MARKETING}" \
    CURRENT_PROJECT_VERSION="${BUILD}" GIT_DESCRIBE="${DESCRIBE}" \
    "${AUTH[@]}" > "${OUT}/archive.log" 2>&1; then
  grep -E 'error:' "${OUT}/archive.log" | sort -u | head -20 || true
  die "archive failed; nothing uploaded (see ${OUT}/archive.log)"
fi

# The tree must still be exactly what was checked at the start.
[[ -z "$(git status --porcelain)" && "$(git rev-parse HEAD)" == "${HEAD_SHA}" ]] \
  || die "tree changed during the archive; nothing uploaded"

# What was archived is the real app, as a Release build.
APP="${ARCHIVE}/Products/Applications/PhotoXMobile.app"
[[ -d "${APP}" ]] || die "no PhotoXMobile.app in the archive; nothing uploaded"
GOT_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${APP}/Info.plist")
[[ "${GOT_ID}" == "${BUNDLE_ID}" ]] || die "archive bundle ID is ${GOT_ID}, expected ${BUNDLE_ID}; nothing uploaded"
# Whole bundle: Debug builds keep the code in PhotoXMobile.debug.dylib.
# Fails closed: a grep error (exit 2) stops the upload too. Short literals
# could be folded into code by the optimiser, so long literals and type
# names (kept in Swift's metadata) are checked too.
for marker in -PhotoXFixture PhotoXFixture-synthetic -PhotoXUITest test.snapshot \
    PhotoXUITest-photos-exports.log PhotoXUITest-pending-scores.log TestSnapshotView FakePhotos; do
  rc=0
  grep -rqaF -- "${marker}" "${APP}" || rc=$?
  case "${rc}" in
    0) die "archive contains the Debug-only test hooks (${marker}); nothing uploaded" ;;
    1) ;;
    *) die "could not scan the archive for test hooks (grep exit ${rc}); nothing uploaded" ;;
  esac
done

cat > "${OUT}/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>${TEAM}</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>testFlightInternalTestingOnly</key><false/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST

log "upload → ${OUT}/upload.log"
if ! xcodebuild -exportArchive -archivePath "${ARCHIVE}" \
    -exportPath "${OUT}/export" -exportOptionsPlist "${OUT}/ExportOptions.plist" \
    "${AUTH[@]}" > "${OUT}/upload.log" 2>&1; then
  grep -E 'error:|Error' "${OUT}/upload.log" | sort -u | head -20 || true
  die "upload failed (see ${OUT}/upload.log)"
fi
grep -qE 'EXPORT SUCCEEDED|Upload succeeded' "${OUT}/upload.log" \
  || die "xcodebuild exited 0 but the log shows no successful upload (see ${OUT}/upload.log)"

log "uploaded PhotoX ${MARKETING} (${BUILD}) · ${DESCRIBE} from ${BRANCH}"

# Every build goes to the Dev group; other groups ("Friends & Family") only
# on the owner's say-so, through `just mobile-testflight-group`.
log "waiting for processing (~5–20 min), then delivering to TestFlight group ${DEV_GROUP}"
rc=0
scripts/testflight-group.sh "${BUNDLE_ID}" "${BUILD}" "${DEV_GROUP}" 40 || rc=$?
case "${rc}" in
  0) ;;
  3) die "uploaded ${BUILD}, but App Store Connect can't use it (see above); fix that and upload again" ;;
  *) die "uploaded ${BUILD}, but delivery to ${DEV_GROUP} is unconfirmed. Don't upload again; check TestFlight, or run: just mobile-testflight-group ${BUILD} \"${DEV_GROUP}\"" ;;
esac
