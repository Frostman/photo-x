#!/bin/bash
# mobile-sim.sh — local iOS simulator helpers for the PhotoX mobile app
# (Apps/PhotoXMobile) and the PhotoXKit package (Packages/PhotoXKit).
# Simulators run on the host, headless; the Mac app's tests stay in the
# Tart VM. Only the dedicated "PhotoX …" simulators are ever booted,
# installed onto, folded, turned or erased, so simulators used by other
# projects on the same machine are untouched.
#
#   mobile-sim.sh create          create any missing PhotoX simulators
#   mobile-sim.sh list            name → UDID
#   mobile-sim.sh kit             PhotoXKit unit tests on the iPhone 17 Pro
#                                 Max sim; log build/mobile/kit-test.log
#   mobile-sim.sh unit [filter]   app unit tests on the iPhone 17 Pro Max
#                                 sim; log build/mobile/unit-test.log
#   mobile-sim.sh ui [filter]     app UI tests on all four sims, the Duo
#                                 unfolded in landscape (needs `axe`);
#                                 result bundle build/mobile/ui.xcresult,
#                                 screenshots in build/mobile/ui-attachments/.
#                                 LayoutTests then run again on the Duo in
#                                 three more poses: open and turned to
#                                 portrait, half open (tabletop) and closed;
#                                 per pose: ui-duo-<pose>.xcresult,
#                                 ui-duo-<pose>-test.log, ui-attachments/duo-<pose>/
#
# Before a run boots a PhotoX simulator, it is erased if the simulator's own
# lock-screen and wallpaper store has grown past 4 GB (see trim_if_bloated).
#
# A whole run that outlives its deadline (kit and unit 30 min, UI 150 min,
# each Duo pose 30 min) is stopped and fails, so a stuck simulator can't
# hold a run for hours. XCTest also fails a single UI test that runs over
# 10 minutes, where its runner enforces it (see TEST_ALLOWANCE_S).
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

# Hang guards, so a stuck simulator fails the run instead of holding it for
# hours. The deadlines are the backstop: a whole xcodebuild run that
# outlives its deadline is stopped (see run_with_deadline), and the run
# fails. They count wall-clock time, so a Mac that sleeps mid-run can stop
# it on waking. TEST_ALLOWANCE_S is XCTest's own limit per test (it fails
# the test and the next one runs; the slowest UI test takes about 75 s,
# 400 s on a loaded machine). The test runner enforces it, so a runner or
# simulator that stops responding is caught only by the deadline; Swift
# Testing (the kit and unit runs) may not apply it at all.
TEST_ALLOWANCE_S=600
TEST_TIMEOUTS=(-test-timeouts-enabled YES
  -default-test-execution-time-allowance "${TEST_ALLOWANCE_S}"
  -maximum-test-execution-time-allowance "${TEST_ALLOWANCE_S}")
KIT_DEADLINE_MIN=30
UNIT_DEADLINE_MIN=30
UI_DEADLINE_MIN=150     # the whole UI suite on four simulators: about an hour
DUO_POSE_DEADLINE_MIN=30

# Runs a command (xcodebuild) in the background, from a folder, with its
# output in a log, and stops it if it's still running after the deadline:
# TERM, then KILL a minute later. Returns the command's exit status, or 124
# when it had to be stopped. Ctrl-C and TERM stop it too (stop_running).
RUNNING=""
run_with_deadline() { # minutes, folder, log, command...
  local minutes="$1" dir="$2" out="$3" start="${SECONDS}" stopped=0 rc=0
  shift 3
  [[ "${minutes}" =~ ^[1-9][0-9]*$ ]] || die "bad deadline '${minutes}'"
  (cd "${dir}" && exec "$@") > "${out}" 2>&1 &
  RUNNING=$!
  while kill -0 "${RUNNING}" 2>/dev/null; do
    if ((stopped == 0 && SECONDS - start >= minutes * 60)); then
      log "still running after ${minutes} min; stopping it (see ${out})"
      kill -TERM "${RUNNING}" 2>/dev/null || true
      stopped="${SECONDS}"
    elif ((stopped > 0 && SECONDS - stopped >= 60)); then
      kill -KILL "${RUNNING}" 2>/dev/null || true
    fi
    sleep 5
  done
  wait "${RUNNING}" || rc=$?
  RUNNING=""
  if ((stopped > 0)); then
    echo "[mobile-sim] stopped after ${minutes} min" >> "${out}"
    return 124
  fi
  return "${rc}"
}

# A run in the background doesn't get Ctrl-C (bash starts background jobs
# with SIGINT ignored), so the traps below stop it by its PID: TERM, then
# KILL if it's still there 30 s later, and wait for it, so nothing (the
# throwaway SMB server around this script included) goes away under it.
stop_running() {
  local pid="${RUNNING}" i
  [[ -n "${pid}" ]] || return 0
  RUNNING=""
  kill -TERM "${pid}" 2>/dev/null || true
  for ((i = 0; i < 30; i++)); do
    kill -0 "${pid}" 2>/dev/null || break
    sleep 1
  done
  if kill -0 "${pid}" 2>/dev/null; then kill -KILL "${pid}" 2>/dev/null || true; fi
  wait "${pid}" 2>/dev/null || true
}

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
trap 'stop_running; shutdown_ours; exit 130' INT
trap 'stop_running; shutdown_ours; exit 143' TERM

# The simulator's own lock-screen and wallpaper store (PosterBoard's
# PRBPosterExtensionDataStore) grows on every boot: tens of GB on a
# simulator the tests boot all day. PhotoX uses none of it. A PhotoX
# simulator whose store is over the limit is erased while it's shut down,
# through simctl as create and boot are; the run installs the app again.
POSTER_LIMIT_KB=$((4 * 1024 * 1024))
trim_if_bloated() { # udid of a PhotoX simulator
  local dir kb
  [[ "$1" =~ ^[0-9A-F-]{36}$ ]] || die "bad simulator UDID '$1'"
  dir="${HOME}/Library/Developer/CoreSimulator/Devices/$1/data/Library/Application Support/PRBPosterExtensionDataStore"
  [[ -d "${dir}" ]] || return 0
  # du exits non-zero on an unreadable entry but still prints a total.
  kb=$(du -sk "${dir}" 2>/dev/null | cut -f1) || true
  [[ "${kb:-0}" =~ ^[0-9]+$ && "${kb:-0}" -gt "${POSTER_LIMIT_KB}" ]] || return 0
  # Checked last, right before the erase: a dedicated PhotoX simulator, shut down.
  grep -qE "^ +${PREFIX} .*\($1\) \(Shutdown\)" <<<"$(xcrun simctl list devices)" || return 0
  log "erasing simulator $1: its wallpaper store is $((kb / 1024 / 1024)) GB"
  # Housekeeping only: a failed erase leaves the run to go ahead.
  xcrun simctl erase "$1" || log "couldn't erase simulator $1; continuing"
}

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
  trim_if_bloated "${u}"
  BOOTED=("${u}")
  mkdir -p build/mobile
  log "PhotoXKit tests on ${PREFIX} ${UNIT_SIM} → build/mobile/kit-test.log"
  run_with_deadline "${KIT_DEADLINE_MIN}" "${KIT_DIR}" build/mobile/kit-test.log \
    xcodebuild test -scheme PhotoXKit-Package "${TEST_TIMEOUTS[@]}" \
      -derivedDataPath "../../${KIT_DERIVED}" \
      -destination "platform=iOS Simulator,id=${u}" || rc=$?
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
  trim_if_bloated "${u}"
  BOOTED=("${u}")
  mkdir -p build/mobile
  log "app unit tests (${only}) on ${PREFIX} ${UNIT_SIM} → build/mobile/unit-test.log"
  run_with_deadline "${UNIT_DEADLINE_MIN}" . build/mobile/unit-test.log \
    xcodebuild test -project "${PROJECT}" -scheme "${SCHEME}" -derivedDataPath "${DERIVED}" \
      "${TEST_TIMEOUTS[@]}" -only-testing:"${only}" -destination "platform=iOS Simulator,id=${u}" \
    || rc=$?
  grep -E "Test run with|✘|Test Case .*(passed|failed|skipped)|error:" build/mobile/unit-test.log || true
  shutdown_ours
  [[ "${rc}" -eq 0 ]] || return "${rc}"
  require_tests_ran build/mobile/unit-test.log "Test run with [1-9][0-9]* tests? .*passed|Test Case .* passed"
}

DUO="iPhone Duo"

# The Duo boots folded (outer screen active) and forgets its hinge on every
# boot. PhotoX is mostly used unfolded, so UI tests run on the inner screen,
# in landscape: boot and unfold it before xcodebuild, which then reuses the
# booted simulator. Right after boot the display report can be stale, so
# close and open the hinge, then check `axe displays` names the inner screen
# active. As a backstop, LayoutTests fails if the app's window is still the
# folded size.
open_duo() { # udid
  command -v axe >/dev/null || die "axe missing (brew install cameroncooke/axe/axe)"
  xcrun simctl bootstatus "$1" -b >/dev/null
  local try
  for try in 1 2 3; do
    axe hinge set closed --timeout 15 --udid "$1" >/dev/null 2>&1 || true
    axe hinge set open --timeout 15 --udid "$1" >/dev/null 2>&1 || true
    if duo_shows "$1" "inner"; then
      # Left in portrait by an earlier run that didn't finish: turn it back.
      duo_shows "$1" "inner.*landscape" || axe rotate right --udid "$1" >/dev/null 2>&1 || true
      duo_shows "$1" "inner.*landscape" \
        || die "couldn't turn the ${PREFIX} ${DUO} to landscape: $(duo_displays "$1")"
      log "${PREFIX} ${DUO}: unfolded, $(duo_screen "$1")"
      return 0
    fi
    log "${PREFIX} ${DUO}: not unfolded yet (try ${try})"
  done
  die "couldn't unfold the ${PREFIX} ${DUO} simulator: $(duo_displays "$1")"
}

duo_displays() { # udid → the first lines of `axe displays`, errors included
  axe displays --udid "$1" 2>&1 | head -3 || true
}

duo_screen() { # udid → e.g. "inner  951×669 pt @3x  landscape"
  axe displays --udid "$1" 2>/dev/null | sed -n 's/^Active  *//p' | head -1 || true
}

# `axe displays` sometimes fails while the screens settle ("still changing",
# "inconsistent screen layout"), so read it up to three times.
duo_shows() { # udid, pattern for the active screen
  local try
  for try in 1 2 3; do
    if grep -q -- "$2" <<<"$(duo_screen "$1")"; then return 0; fi
    sleep 2
  done
  return 1
}

# Turns the unfolded Duo to portrait; XCUIDevice can't turn its inner
# screen from inside a test. Non-zero when it doesn't get there.
duo_portrait() { # udid
  axe rotate left --udid "$1" >/dev/null 2>&1 || true
  if ! duo_shows "$1" "inner.*portrait"; then
    log "couldn't turn the ${PREFIX} ${DUO} to portrait: $(duo_displays "$1")"
    return 1
  fi
  log "${PREFIX} ${DUO}: turned, $(duo_screen "$1")"
}

# The hinge angle in whole degrees (empty when axe can't read it).
duo_angle() { # udid
  axe hinge read --udid "$1" 2>/dev/null | sed -nE 's/^Hinge +([0-9]+)(\.[0-9]+)?°.*/\1/p' | head -1 || true
}

# Half open: neither closed nor flat (tabletop is 90°). The screen alone
# can't tell: open and half open both show the inner screen in portrait.
duo_half_open() { # udid
  local a
  a=$(duo_angle "$1")
  [[ "${a}" =~ ^[0-9]+$ ]] && ((a > 30 && a < 150))
}

# Half opens the Duo (90°, as on a table): its inner screen, in portrait.
# Non-zero when it doesn't get there.
duo_tabletop() { # udid
  local out
  out=$(axe hinge set tabletop --timeout 15 --udid "$1" 2>&1) || log "axe hinge set tabletop: ${out}"
  # The screen first: duo_shows waits for it to settle before the angle is read.
  if ! duo_shows "$1" "inner.*portrait" || ! duo_half_open "$1"; then
    log "couldn't half open the ${PREFIX} ${DUO}: hinge $(duo_angle "$1")°, $(duo_displays "$1")"
    return 1
  fi
  log "${PREFIX} ${DUO}: half open ($(duo_angle "$1")°), $(duo_screen "$1")"
}

# Closes the Duo: its outer screen (the app takes the way it's held).
# Non-zero when it doesn't get there.
duo_closed() { # udid
  local out
  out=$(axe hinge set closed --timeout 15 --udid "$1" 2>&1) || log "axe hinge set closed: ${out}"
  if ! duo_shows "$1" "outer"; then
    log "couldn't close the ${PREFIX} ${DUO}: $(duo_displays "$1")"
    return 1
  fi
  log "${PREFIX} ${DUO}: closed, $(duo_screen "$1")"
}

# One more LayoutTests run on the Duo, in the pose it's in. The tests get the
# pose as PHOTOX_DUO_POSE (xcodebuild passes TEST_RUNNER_ variables to the
# test runner without the prefix) and fail if the app isn't in it. Returns
# non-zero on any failure, never exits, so the next pose still runs.
duo_layout_pass() { # udid, -only-testing value, pose (portrait|tabletop|closed), pattern for the active screen
  local u="$1" only="$2" pose="$3" want="$4" prc=0
  local out="build/mobile/ui-duo-${pose}"
  rm -rf "${out}.xcresult" "${out}-test.log" "build/mobile/ui-attachments/duo-${pose}" \
    || { log "couldn't clear the ${pose} pass's old results"; return 1; }
  log "UI tests (${only}) on ${PREFIX} ${DUO}, ${pose} → ${out}-test.log"
  run_with_deadline "${DUO_POSE_DEADLINE_MIN}" . "${out}-test.log" \
    env TEST_RUNNER_PHOTOX_DUO_POSE="${pose}" xcodebuild test -project "${PROJECT}" -scheme "${SCHEME}" \
      -derivedDataPath "${DERIVED}" "${TEST_TIMEOUTS[@]}" -only-testing:"${only}" \
      -resultBundlePath "${out}.xcresult" -destination "platform=iOS Simulator,id=${u}" || prc=$?
  # One destination prints "Test Case", several print "Test case".
  grep -E "Test [Cc]ase .*(passed|failed)|error:" "${out}-test.log" || true
  # Screenshots only: a failed export leaves the results in the bundle.
  if ! mkdir -p "build/mobile/ui-attachments/duo-${pose}" \
    || ! xcrun xcresulttool export attachments --path "${out}.xcresult" \
      --output-path "build/mobile/ui-attachments/duo-${pose}" >/dev/null 2>&1; then
    log "couldn't export the ${pose} pass's attachments"
  fi
  if ! duo_shows "${u}" "${want}" || { [[ "${pose}" == tabletop ]] && ! duo_half_open "${u}"; }; then
    log "${PREFIX} ${DUO} wasn't confirmed ${pose} at the end of the run"
    [[ "${prc}" -eq 0 ]] && prc=1
  fi
  if [[ "${prc}" -eq 0 ]] && ! grep -qE "Test [Cc]ase .* passed" "${out}-test.log"; then
    log "no test ran in the ${pose} pass — see ${out}-test.log"
    prc=1
  fi
  return "${prc}"
}

cmd_ui() {
  local row name u rc=0 only="PhotoXMobileUITests" dests=() udids=() duo=""
  check_filter "${1:-}"
  [[ -n "${1:-}" ]] && only="PhotoXMobileUITests/$1"
  for row in "${SIMS[@]}"; do
    IFS='|' read -r name _ _ <<<"${row}"
    u=$(need_udid "${name}")
    trim_if_bloated "${u}"
    udids+=("${u}")
    BOOTED+=("${u}")
    dests+=(-destination "platform=iOS Simulator,id=${u}")
    [[ "${name}" == "${DUO}" ]] && duo="${u}"
  done
  [[ -n "${duo}" ]] && open_duo "${duo}"
  rm -rf build/mobile/ui.xcresult build/mobile/ui-attachments build/mobile/ui-duo-*.xcresult \
    build/mobile/ui-duo-*-test.log
  mkdir -p build/mobile/ui-attachments
  log "UI tests (${only}) on ${#udids[@]} simulators → build/mobile/ui-test.log"
  run_with_deadline "${UI_DEADLINE_MIN}" . build/mobile/ui-test.log \
    xcodebuild test -project "${PROJECT}" -scheme "${SCHEME}" -derivedDataPath "${DERIVED}" \
      "${TEST_TIMEOUTS[@]}" -only-testing:"${only}" -resultBundlePath build/mobile/ui.xcresult \
      "${dests[@]}" || rc=$?
  grep -E "Test case .*(passed|failed)|error:" build/mobile/ui-test.log || true
  xcrun xcresulttool export attachments --path build/mobile/ui.xcresult \
    --output-path build/mobile/ui-attachments >/dev/null 2>&1 || true
  if [[ -n "${duo}" ]] && ! duo_shows "${duo}" "inner.*landscape"; then
    log "${PREFIX} ${DUO} wasn't confirmed unfolded at the end of the run; its results may be from the outer screen"
    [[ "${rc}" -eq 0 ]] && rc=1
  fi

  # LayoutTests again on the Duo: turned to portrait, half open and closed
  # (whole suite or a LayoutTests filter only; skipped when the main run ran
  # no test).
  local layout="" drc=0
  case "${1:-}" in
    "") layout="PhotoXMobileUITests/LayoutTests" ;;
    LayoutTests|LayoutTests/*) layout="${only}" ;;
  esac
  grep -q "Test case " build/mobile/ui-test.log || layout=""
  # A main run that had to be stopped already fails; a stuck simulator would
  # only hold each pose's pass to its deadline too.
  if [[ "${rc}" -eq 124 && -n "${layout}" ]]; then
    log "skipping the ${PREFIX} ${DUO}'s other poses: the main run was stopped"
    layout=""
  fi
  if [[ -n "${duo}" && -n "${layout}" ]]; then
    # A pose that can't be reached fails its pass; the next one still runs.
    # A pass that had to be stopped skips the poses after it, as above.
    local pose prc
    for pose in portrait tabletop closed; do
      prc=0
      case "${pose}" in
        portrait)
          if duo_portrait "${duo}"; then
            duo_layout_pass "${duo}" "${layout}" portrait "inner.*portrait" || prc=$?
          else prc=1; fi ;;
        tabletop)
          if duo_tabletop "${duo}"; then
            duo_layout_pass "${duo}" "${layout}" tabletop "inner.*portrait" || prc=$?
          else prc=1; fi ;;
        closed)
          if duo_closed "${duo}"; then
            duo_layout_pass "${duo}" "${layout}" closed "outer" || prc=$?
          else prc=1; fi ;;
      esac
      [[ "${drc}" -eq 0 ]] && drc="${prc}"
      if [[ "${prc}" -eq 124 ]]; then
        log "skipping the ${PREFIX} ${DUO}'s other poses: the ${pose} pass was stopped"
        break
      fi
    done
  fi
  shutdown_ours
  [[ "${rc}" -eq 0 ]] || return "${rc}"
  [[ "${drc}" -eq 0 ]] || return "${drc}"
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
