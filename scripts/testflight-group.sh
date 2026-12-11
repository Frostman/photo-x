#!/bin/bash
# testflight-group.sh — add an uploaded TestFlight build to a beta group
# (App Store Connect API, key from ~/.asc/config).
#
#   testflight-group.sh <bundle-id> <build-number> <group-name> [wait-minutes]
#
# Warns when the group has no testers. Waits for App Store Connect to
# finish processing the build (default up to 30 min), then adds it to the
# group (up to 20 min more while App Store Connect doesn't know the new
# build yet); testers in the group get it in the TestFlight app. The tool itself
# is scripts/testflight-group.swift, compiled into build/tools/ (module
# cache in build/ too) when the source changes.
# Exit 3: the build itself was rejected or has expired (needs a new upload);
# exit 1: anything else.
set -euo pipefail
cd "$(dirname "$0")/.."

die() { echo "[testflight-group] $*" >&2; exit 1; }

[[ $# -eq 3 || $# -eq 4 ]] || die "usage: $0 <bundle-id> <build-number> <group-name> [wait-minutes]"
BUNDLE_ID=$1 BUILD=$2 GROUP=$3 WAIT=${4:-30}
[[ "${BUNDLE_ID}" =~ ^[A-Za-z0-9.-]+$ ]] || die "bad bundle ID '${BUNDLE_ID}'"
[[ "${BUILD}" =~ ^[0-9]{1,20}$ ]] || die "bad build number '${BUILD}' (the CFBundleVersion, e.g. 202612070556)"
[[ -n "${GROUP}" ]] || die "empty group name"
[[ "${WAIT}" =~ ^[0-9]{1,3}$ ]] || die "bad wait '${WAIT}' (minutes)"

ASC_CONFIG="${HOME}/.asc/config"
[[ -f "${ASC_CONFIG}" ]] || die "${ASC_CONFIG} missing (App Store Connect API key config)"
# shellcheck disable=SC1090
source "${ASC_CONFIG}"
: "${ASC_KEY_ID:?ASC_KEY_ID missing in ~/.asc/config}"
: "${ASC_ISSUER_ID:?ASC_ISSUER_ID missing in ~/.asc/config}"
: "${ASC_KEY_PATH:?ASC_KEY_PATH missing in ~/.asc/config}"
[[ -r "${ASC_KEY_PATH}" ]] || die "API key file not readable: ${ASC_KEY_PATH}"

SRC=scripts/testflight-group.swift
TOOL=build/tools/testflight-group
if [[ ! -x "${TOOL}" || "${SRC}" -nt "${TOOL}" ]]; then
  mkdir -p build/tools build/tools/ModuleCache
  xcrun swiftc -O -module-cache-path build/tools/ModuleCache "${SRC}" -o "${TOOL}" \
    > build/tools/testflight-group-build.log 2>&1 \
    || { cat build/tools/testflight-group-build.log >&2; die "could not compile ${SRC}"; }
fi

ASC_KEY_ID="${ASC_KEY_ID}" ASC_ISSUER_ID="${ASC_ISSUER_ID}" ASC_KEY_PATH="${ASC_KEY_PATH}" \
  "${TOOL}" "${BUNDLE_ID}" "${BUILD}" "${GROUP}" "${WAIT}"
