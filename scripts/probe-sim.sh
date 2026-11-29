#!/bin/bash
# probe-sim.sh — local iOS simulator helpers for the mobile probe
# (Probes/MobileProbe). Simulators run on the host, headless; the Mac
# app's tests stay in the Tart VM. Only the dedicated "PhotoXProbe …"
# simulators are ever booted, installed onto, rotated or folded, so
# simulators used by other projects on the same machine are untouched.
#
#   probe-sim.sh create     create any missing PhotoXProbe simulators
#   probe-sim.sh list       name → UDID → state
#   probe-sim.sh unit       unit tests (native parser + benchmark runner
#                           vs sample/) on the iPhone 17 Pro Max sim;
#                           log in build/probe/unit-test.log
#   probe-sim.sh test       XCUITest LayoutSmokeTests on the non-Duo sims
#                           (portrait + landscape); result bundle in
#                           build/probe/ui.xcresult, screenshots exported
#                           to build/probe/ui-attachments/
#   probe-sim.sh duo        iPhone Duo unfolded + folded via `axe hinge`;
#                           screenshots + UI trees in build/probe/duo/
set -euo pipefail
cd "$(dirname "$0")/.."

PROJECT=Probes/MobileProbe/PhotoXProbe.xcodeproj
SCHEME=PhotoXProbe
BUNDLE_ID=dev.frostman.PhotoXProbe
DERIVED=build/probe/DerivedData
APP="${DERIVED}/Build/Products/Debug-iphonesimulator/PhotoXProbe.app"
RUNTIME=com.apple.CoreSimulator.SimRuntime.iOS-27-2

# name|device type|runtime override (the Duo ships its own runtime)
SIMS=(
  "iPhone Duo|com.apple.CoreSimulator.SimDeviceType.iPhone-Duo|com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4"
  "iPhone 17 Pro Max|com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max|"
  "iPad mini (A20 Pro)|com.apple.CoreSimulator.SimDeviceType.iPad-mini-A20-Pro|"
  "iPad Pro 11-inch (M5)|com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-M5-12GB|"
  "iPad (A16)|com.apple.CoreSimulator.SimDeviceType.iPad-A16|"
)

log() { echo "[probe-sim] $*"; }
die() { echo "[probe-sim] $*" >&2; exit 1; }

udid_for() { # exact simulator name → UDID (empty if missing)
  xcrun simctl list devices -j | python3 -I -c '
import json, sys
want = sys.argv[1]
for devs in json.load(sys.stdin)["devices"].values():
    for d in devs:
        if d["name"] == want and d.get("isAvailable", True):
            print(d["udid"]); sys.exit(0)
' "PhotoXProbe $1"
}

cmd_create() {
  for row in "${SIMS[@]}"; do
    IFS='|' read -r name type runtime <<<"${row}"
    if [[ -n "$(udid_for "${name}")" ]]; then log "exists: PhotoXProbe ${name}"; continue; fi
    log "creating PhotoXProbe ${name}"
    xcrun simctl create "PhotoXProbe ${name}" "${type}" "${runtime:-${RUNTIME}}" >/dev/null
  done
}

cmd_list() {
  for row in "${SIMS[@]}"; do
    IFS='|' read -r name _ _ <<<"${row}"
    printf '%-24s %s\n' "${name}" "$(udid_for "${name}")"
  done
}

need_udid() { local u; u=$(udid_for "$1"); [[ -n "${u}" ]] || die "missing simulator 'PhotoXProbe $1' — run: just probe-sims"; echo "${u}"; }

cmd_test() {
  local dests=()
  for name in "iPhone 17 Pro Max" "iPad mini (A20 Pro)" "iPad Pro 11-inch (M5)" "iPad (A16)"; do
    dests+=(-destination "platform=iOS Simulator,id=$(need_udid "${name}")")
  done
  rm -rf build/probe/ui.xcresult build/probe/ui-attachments
  mkdir -p build/probe/ui-attachments
  log "XCUITest LayoutSmokeTests on $(( ${#dests[@]} / 2 )) simulators → build/probe/ui-test.log"
  local rc=0
  xcodebuild test -project "${PROJECT}" -scheme "${SCHEME}" -derivedDataPath "${DERIVED}" \
    -only-testing:PhotoXProbeUITests \
    -resultBundlePath build/probe/ui.xcresult "${dests[@]}" > build/probe/ui-test.log 2>&1 || rc=$?
  grep -E "Test case .*(passed|failed)" build/probe/ui-test.log || true
  xcrun xcresulttool export attachments --path build/probe/ui.xcresult \
    --output-path build/probe/ui-attachments >/dev/null 2>&1 || true
  # xcodebuild leaves its destinations booted; shut down only ours.
  local i
  for ((i = 1; i < ${#dests[@]}; i += 2)); do
    xcrun simctl shutdown "${dests[i]##*id=}" 2>/dev/null || true
  done
  return "${rc}"
}

cmd_unit() {
  local u rc=0
  u=$(need_udid "iPhone 17 Pro Max")
  mkdir -p build/probe
  [[ -f build/probe/golden/golden.json ]] || log "no golden.json: parity tests will skip (run: just probe-golden)"
  log "unit tests on PhotoXProbe iPhone 17 Pro Max → build/probe/unit-test.log"
  xcodebuild test -project "${PROJECT}" -scheme "${SCHEME}" -derivedDataPath "${DERIVED}" \
    -only-testing:PhotoXProbeTests -destination "platform=iOS Simulator,id=${u}" \
    > build/probe/unit-test.log 2>&1 || rc=$?
  grep -E "Test Case .*(passed|failed|skipped)|PROBE-PARITY" build/probe/unit-test.log || true
  xcrun simctl shutdown "${u}" 2>/dev/null || true
  return "${rc}"
}

cmd_duo() {
  command -v axe >/dev/null || die "axe missing (brew install cameroncooke/axe/axe)"
  local u out=build/probe/duo
  u=$(need_udid "iPhone Duo")
  [[ -d "${APP}" ]] || die "no simulator build at ${APP} — run: just probe-build"
  mkdir -p "${out}"
  xcrun simctl boot "${u}" 2>/dev/null || true
  xcrun simctl bootstatus "${u}" -b >/dev/null
  xcrun simctl install "${u}" "${APP}"
  xcrun simctl launch "${u}" "${BUNDLE_ID}" >/dev/null
  local state rc=0
  for state in open closed; do
    axe hinge set "${state}" --udid "${u}" >/dev/null
    sleep 3
    axe describe-ui --udid "${u}" > "${out}/${state}.ui.json"
    axe screenshot --udid "${u}" --output "${out}/${state}.png" >/dev/null 2>&1 \
      || die "axe screenshot failed (${state})"
    if grep -qE '(compact|regular) × (compact|regular)' "${out}/${state}.ui.json"; then
      log "duo ${state}: $(grep -oE '(compact|regular) × (compact|regular)' "${out}/${state}.ui.json" | head -1)"
    else
      log "duo ${state}: size-class row not found (see ${out}/${state}.ui.json)"; rc=1
    fi
  done
  xcrun simctl terminate "${u}" "${BUNDLE_ID}" 2>/dev/null || true
  xcrun simctl shutdown "${u}"
  return "${rc}"
}

case "${1:-}" in
  create) cmd_create ;;
  list)   cmd_list ;;
  unit)   cmd_unit ;;
  test)   cmd_test ;;
  duo)    cmd_duo ;;
  *) die "usage: $0 create|list|unit|test|duo" ;;
esac
