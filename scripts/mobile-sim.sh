#!/bin/bash
# mobile-sim.sh — local iOS simulator helpers for the PhotoX mobile app
# (Apps/PhotoXMobile) and the PhotoXKit package (Packages/PhotoXKit).
# Simulators run on the host, headless; the Mac app's tests stay in the
# Tart VM. Only the dedicated "PhotoX …" simulators are ever booted,
# installed onto or folded, so simulators used by other projects on the
# same machine (including the probe's "PhotoXProbe …") are untouched.
#
#   mobile-sim.sh create          create any missing PhotoX simulators
#   mobile-sim.sh list            name → UDID
#   mobile-sim.sh kit             PhotoXKit unit tests on the iPhone 17 Pro
#                                 Max sim; log build/mobile/kit-test.log
#   mobile-sim.sh unit [filter]   app unit tests on the iPhone 17 Pro Max
#                                 sim; log build/mobile/unit-test.log
#   mobile-sim.sh ui [filter]     app UI tests on all four sims; result
#                                 bundle build/mobile/ui.xcresult,
#                                 screenshots in build/mobile/ui-attachments/
#
# [filter] is an xcodebuild -only-testing suffix inside the test target,
# e.g. `StartScreenTests` or `StartScreenTests/testNoFixtureShowsEmptyStart`
# (Swift Testing tests take their parentheses: `AppModelTests/reportsAMissingFolder()`).
# A run that executes no test at all fails, so a mistyped filter can't pass.
set -euo pipefail
cd "$(dirname "$0")/.."

PROJECT=Apps/PhotoXMobile/PhotoXMobile.xcodeproj
SCHEME=PhotoXMobile
DERIVED=build/mobile/DerivedData
KIT_DIR=Packages/PhotoXKit
KIT_DERIVED=build/mobile/KitDerivedData
RUNTIME=com.apple.CoreSimulator.SimRuntime.iOS-27-2
PREFIX="PhotoX"

# name|device type|runtime override (the Duo ships its own runtime)
SIMS=(
  "iPad Pro 11-inch (M5)|com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-M5-12GB|"
  "iPad mini (A20 Pro)|com.apple.CoreSimulator.SimDeviceType.iPad-mini-A20-Pro|"
  "iPhone Duo|com.apple.CoreSimulator.SimDeviceType.iPhone-Duo|com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4"
  "iPhone 17 Pro Max|com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max|"
)
UNIT_SIM="iPhone 17 Pro Max"

log() { echo "[mobile-sim] $*"; }
die() { echo "[mobile-sim] $*" >&2; exit 1; }

udid_for() { # exact simulator name → UDID (empty if missing)
  xcrun simctl list devices -j | python3 -I -c '
import json, sys
want = sys.argv[1]
for devs in json.load(sys.stdin)["devices"].values():
    for d in devs:
        if d["name"] == want and d.get("isAvailable", True):
            print(d["udid"]); sys.exit(0)
' "${PREFIX} $1"
}

need_udid() {
  local u
  u=$(udid_for "$1")
  [[ -n "${u}" ]] || die "missing simulator '${PREFIX} $1' — run: just mobile-sims"
  echo "${u}"
}

# Filters are test names only: letters, digits, _, one optional / and a
# trailing () for Swift Testing.
check_filter() {
  [[ -z "${1:-}" || "$1" =~ ^[A-Za-z0-9_]+(/[A-Za-z0-9_]+(\(\))?)?$ ]] || die "bad filter '$1' (Class, Class/testMethod or Class/swiftTestingTest())"
}

# xcodebuild leaves its destinations booted; shut down only ours, also on
# failure or Ctrl-C.
BOOTED=()
shutdown_ours() {
  local u
  for u in "${BOOTED[@]+"${BOOTED[@]}"}"; do xcrun simctl shutdown "${u}" 2>/dev/null || true; done
  BOOTED=()
}
trap shutdown_ours EXIT
trap 'shutdown_ours; exit 130' INT
trap 'shutdown_ours; exit 143' TERM

# Fails unless the log shows at least one executed test.
require_tests_ran() { # log, pattern
  grep -qE "$2" "$1" || die "no test ran (filter matched nothing?) — see $1"
}

cmd_create() {
  local row name type runtime
  local existing
  for row in "${SIMS[@]}"; do
    IFS='|' read -r name type runtime <<<"${row}"
    existing=$(udid_for "${name}")   # a failed lookup stops here (set -e), never creates a duplicate
    if [[ -n "${existing}" ]]; then log "exists: ${PREFIX} ${name}"; continue; fi
    log "creating ${PREFIX} ${name}"
    xcrun simctl create "${PREFIX} ${name}" "${type}" "${runtime:-${RUNTIME}}" >/dev/null
  done
}

cmd_list() {
  local row name
  for row in "${SIMS[@]}"; do
    IFS='|' read -r name _ _ <<<"${row}"
    printf '%-24s %s\n' "${name}" "$(udid_for "${name}")"
  done
}

cmd_kit() {
  local u rc=0
  u=$(need_udid "${UNIT_SIM}")
  BOOTED=("${u}")
  mkdir -p build/mobile
  log "PhotoXKit tests on ${PREFIX} ${UNIT_SIM} → build/mobile/kit-test.log"
  (cd "${KIT_DIR}" && xcodebuild test -scheme PhotoXKit-Package \
      -derivedDataPath "../../${KIT_DERIVED}" \
      -destination "platform=iOS Simulator,id=${u}") > build/mobile/kit-test.log 2>&1 || rc=$?
  grep -E "Test run with|✘|error:" build/mobile/kit-test.log || true
  shutdown_ours
  [[ "${rc}" -eq 0 ]] || return "${rc}"
  require_tests_ran build/mobile/kit-test.log "Test run with [1-9][0-9]* tests? .*passed"
}

cmd_unit() {
  local u rc=0 only="PhotoXMobileTests"
  check_filter "${1:-}"
  [[ -n "${1:-}" ]] && only="PhotoXMobileTests/$1"
  u=$(need_udid "${UNIT_SIM}")
  BOOTED=("${u}")
  mkdir -p build/mobile
  log "app unit tests (${only}) on ${PREFIX} ${UNIT_SIM} → build/mobile/unit-test.log"
  xcodebuild test -project "${PROJECT}" -scheme "${SCHEME}" -derivedDataPath "${DERIVED}" \
    -only-testing:"${only}" -destination "platform=iOS Simulator,id=${u}" \
    > build/mobile/unit-test.log 2>&1 || rc=$?
  grep -E "Test run with|✘|Test Case .*(passed|failed|skipped)|error:" build/mobile/unit-test.log || true
  shutdown_ours
  [[ "${rc}" -eq 0 ]] || return "${rc}"
  require_tests_ran build/mobile/unit-test.log "Test run with [1-9][0-9]* tests? .*passed|Test Case .* passed"
}

cmd_ui() {
  local row name u rc=0 only="PhotoXMobileUITests" dests=() udids=()
  check_filter "${1:-}"
  [[ -n "${1:-}" ]] && only="PhotoXMobileUITests/$1"
  for row in "${SIMS[@]}"; do
    IFS='|' read -r name _ _ <<<"${row}"
    u=$(need_udid "${name}")
    udids+=("${u}")
    BOOTED+=("${u}")
    dests+=(-destination "platform=iOS Simulator,id=${u}")
  done
  rm -rf build/mobile/ui.xcresult build/mobile/ui-attachments
  mkdir -p build/mobile/ui-attachments
  log "UI tests (${only}) on ${#udids[@]} simulators → build/mobile/ui-test.log"
  xcodebuild test -project "${PROJECT}" -scheme "${SCHEME}" -derivedDataPath "${DERIVED}" \
    -only-testing:"${only}" -resultBundlePath build/mobile/ui.xcresult "${dests[@]}" \
    > build/mobile/ui-test.log 2>&1 || rc=$?
  grep -E "Test case .*(passed|failed)|error:" build/mobile/ui-test.log || true
  xcrun xcresulttool export attachments --path build/mobile/ui.xcresult \
    --output-path build/mobile/ui-attachments >/dev/null 2>&1 || true
  shutdown_ours
  [[ "${rc}" -eq 0 ]] || return "${rc}"
  require_tests_ran build/mobile/ui-test.log "Test case .* passed"
}

case "${1:-}" in
  create) cmd_create ;;
  list)   cmd_list ;;
  kit)    cmd_kit ;;
  unit)   cmd_unit "${2:-}" ;;
  ui)     cmd_ui "${2:-}" ;;
  *) die "usage: $0 create|list|kit|unit [filter]|ui [filter]" ;;
esac
