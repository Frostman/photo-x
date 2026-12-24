#!/bin/bash
# smb-test-server.sh — a throwaway SMB server on this Mac for the direct-SMB
# tests (PhotoXSMB's smb-test, the mobile app's unit and UI tests). It is
# impacket's smbserver.py (SMB 2, signing, no encryption), listening on
# 127.0.0.1 only, serving a fresh folder under build/smb/ with synthetic
# files: `shoot/` (6 HIF + 1 ARW of random bytes) and an empty `scratch/`.
# Tests write only inside `scratch/` and remove what they made.
#
#   smb-test-server.sh setup          the Python venv with the pinned
#                                     packages (smb-test-server.requirements.txt)
#                                     in build/smbserver-venv; idempotent,
#                                     also run by bootstrap
#   smb-test-server.sh run <cmd…>     set up, start the server, run <cmd…>
#                                     with PHOTOX_SMB_TEST(_ROOT) and
#                                     PHOTOX_SMB_TEST_REQUIRED (the tests then
#                                     fail rather than skip without a server),
#                                     and their TEST_RUNNER_ copies (xcodebuild
#                                     hands those to the tests); then stop it
#                                     and remove its folder. Fails if the
#                                     server doesn't start, or if the tests
#                                     left anything in `scratch/`.
#
# Server log: build/smb/server.log. The address, user and password are made
# up for this server and mean nothing elsewhere.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

VENV=build/smbserver-venv
REQUIREMENTS=scripts/smb-test-server.requirements.txt
PORT=4450
SHARE=photos
USER_NAME=tester
PASSWORD=test-pass

log() { echo "[smb-test-server] $*"; }
die() { echo "[smb-test-server] $*" >&2; exit 1; }

cmd_setup() {
  local stamp="${VENV}/requirements.txt"
  if [[ -x "${VENV}/bin/smbserver.py" ]] && cmp -s "${REQUIREMENTS}" "${stamp}"; then
    return 0
  fi
  command -v python3 >/dev/null || die "python3 missing"
  log "making ${VENV} from ${REQUIREMENTS}"
  rm -rf "${VENV}"
  mkdir -p build
  python3 -m venv "${VENV}"
  # No pip cache: it would go to ~/Library/Caches.
  "${VENV}/bin/python" -I -m pip install -q --no-cache-dir --no-deps --disable-pip-version-check -r "${REQUIREMENTS}" \
    || die "couldn't install the packages into ${VENV}"
  cp "${REQUIREMENTS}" "${stamp}"
}

port_answers() {
  nc -z -G 1 127.0.0.1 "${PORT}" >/dev/null 2>&1
}

# Our server listens on the port (nothing else did before it started).
ours_listens() {
  lsof -a -n -P -p "${SERVER_PID}" -iTCP:"${PORT}" -sTCP:LISTEN >/dev/null 2>&1
}

cmd_run() {
  [[ $# -gt 0 ]] || die "usage: $0 run <command…>"
  cmd_setup
  port_answers && die "something already listens on 127.0.0.1:${PORT}; stop it first"

  mkdir -p build/smb
  ROOT="$(pwd)/build/smb/share-$$"
  SERVER_PID=""
  CHILD=""
  trap cleanup EXIT
  trap 'forward TERM 143' TERM
  trap 'forward HUP 129' HUP
  trap 'forward INT 130' INT
  rm -rf "${ROOT}"
  mkdir -p "${ROOT}/shoot" "${ROOT}/scratch"
  local i
  for i in 1 2 3 4 5 6; do
    head -c $((300000 + i * 1000)) /dev/urandom > "${ROOT}/shoot/DSC0000${i}.HIF"
  done
  head -c 3000000 /dev/urandom > "${ROOT}/shoot/DSC00001.ARW"

  # -u: unbuffered, so the log has what it said even when it's stopped.
  "${VENV}/bin/python" -I -u "${VENV}/bin/smbserver.py" -smb2support -ip 127.0.0.1 -port "${PORT}" \
    -username "${USER_NAME}" -password "${PASSWORD}" "${SHARE}" "${ROOT}" \
    > build/smb/server.log 2>&1 &
  SERVER_PID=$!
  local tries=0
  until ours_listens; do
    kill -0 "${SERVER_PID}" 2>/dev/null || die "the server stopped at start (build/smb/server.log)"
    tries=$((tries + 1))
    [[ ${tries} -lt 50 ]] || die "the server didn't listen on 127.0.0.1:${PORT} (build/smb/server.log)"
    sleep 0.2
  done
  log "serving ${ROOT} on 127.0.0.1:${PORT} (pid ${SERVER_PID})"

  local spec="127.0.0.1:${PORT}:${SHARE}:${USER_NAME}:${PASSWORD}" rc=0
  # In the background as a job of its own (set -m: its own process group,
  # with INT not ignored), so a signal to this script reaches it and all it
  # started (forward).
  set -m
  PHOTOX_SMB_TEST="${spec}" PHOTOX_SMB_TEST_ROOT="${ROOT}" PHOTOX_SMB_TEST_REQUIRED=1 \
    TEST_RUNNER_PHOTOX_SMB_TEST="${spec}" TEST_RUNNER_PHOTOX_SMB_TEST_ROOT="${ROOT}" \
    TEST_RUNNER_PHOTOX_SMB_TEST_REQUIRED=1 \
    "$@" </dev/null &
  CHILD=$!
  set +m
  wait "${CHILD}" || rc=$?
  CHILD=""

  if [[ ! -d "${ROOT}/scratch" ]]; then
    log "scratch/ is gone (the tests must leave it)"
    [[ ${rc} -eq 0 ]] && rc=1
  else
    local left name
    left=$(ls -A "${ROOT}/scratch")
    if [[ -n "${left}" ]]; then
      log "the tests left this in scratch/ (they must remove what they make):"
      while IFS= read -r name; do log "  ${name}"; done <<<"${left}"
      [[ ${rc} -eq 0 ]] && rc=1
    fi
  fi
  return ${rc}
}

# Stops the command and everything it started (its process group) on a
# signal, then this script (cleanup runs on exit).
forward() {
  log "got ${1}: stopping the tests"
  if [[ -n "${CHILD:-}" ]]; then
    kill -TERM -- "-${CHILD}" 2>/dev/null || true
    wait "${CHILD}" 2>/dev/null || true
  fi
  exit "$2"
}

cleanup() {
  if [[ -n "${SERVER_PID:-}" ]]; then
    kill "${SERVER_PID}" 2>/dev/null || true
    wait "${SERVER_PID}" 2>/dev/null || true
  fi
  [[ -n "${ROOT:-}" ]] && rm -rf "${ROOT}"
}

case "${1:-}" in
  setup) cmd_setup ;;
  run)   shift; cmd_run "$@" ;;
  *) die "usage: $0 setup | run <command…>" ;;
esac
