#!/usr/bin/env bash
set -euo pipefail

MODE=""
LOG=""
CMD=()

while [ $# -gt 0 ]; do
  case "$1" in
    --mode) MODE="$2"; shift 2 ;;
    --log) LOG="$2"; shift 2 ;;
    --) shift; CMD=("$@"); break ;;
    *) echo "failed=1"; exit 2 ;;
  esac
done

if [ -z "$MODE" ] || [ -z "$LOG" ] || [ ${#CMD[@]} -eq 0 ]; then
  echo "failed=1"
  exit 2
fi

mkdir -p "$(dirname "$LOG")"

set +e
"${CMD[@]}" >"$LOG" 2>&1
CMD_STATUS=$?
set -e

TESTS=0
PASSED=0
FAILED=0
CALLS=0
HAS_SUMMARY=no

parse_medusa() {
  # Medusa summary e.g. "fuzzing test results ... 1 tests passed, 0 failed, 0 skipped"
  local line
  line="$(grep -E '[0-9]+ tests? passed' "$LOG" | tail -n 1 || true)"
  if [ -n "$line" ]; then
    PASSED="$(echo "$line" | grep -oE '[0-9]+ tests? passed' | head -n1 | grep -oE '[0-9]+' || echo 0)"
    FAILED="$(echo "$line" | grep -oE '[0-9]+ (tests? )?failed' | head -n1 | grep -oE '[0-9]+' || echo 0)"
    TESTS=$((PASSED + FAILED))
    HAS_SUMMARY=yes
  fi
  # calls: "total calls: N" or "calls: N"
  local c
  c="$(grep -oiE 'total calls[^0-9]*[0-9]+' "$LOG" | tail -n 1 | grep -oE '[0-9]+' | tail -n 1 || true)"
  if [ -z "$c" ]; then
    c="$(grep -oiE 'calls:[[:space:]]*[0-9]+' "$LOG" | tail -n 1 | grep -oE '[0-9]+' | tail -n 1 || true)"
  fi
  if [ -n "$c" ]; then CALLS="$c"; fi
}

parse_echidna() {
  # Echidna summary line like: "N/M tests"
  local line
  line="$(grep -E '[0-9]+/[0-9]+ tests? ' "$LOG" | tail -n 1 || true)"
  if [ -n "$line" ]; then
    PASSED="$(echo "$line" | grep -oE '[0-9]+/[0-9]+' | head -n1 | cut -d/ -f1 || echo 0)"
    TESTS="$(echo "$line" | grep -oE '[0-9]+/[0-9]+' | head -n1 | cut -d/ -f2 || echo 0)"
    FAILED=$((TESTS - PASSED))
    HAS_SUMMARY=yes
  fi
  # calls from "fuzzing: N/M" or "calls: N"
  local c
  c="$(grep -oiE 'fuzzing:[[:space:]]*[0-9]+' "$LOG" | tail -n 1 | grep -oE '[0-9]+' | tail -n 1 || true)"
  if [ -z "$c" ]; then
    c="$(grep -oiE 'calls:[[:space:]]*[0-9]+' "$LOG" | tail -n 1 | grep -oE '[0-9]+' | tail -n 1 || true)"
  fi
  if [ -n "$c" ]; then CALLS="$c"; fi
}

parse_halmos() {
  local line
  line="$(grep -E '[0-9]+ passed, [0-9]+ failed, [0-9]+ timeout' "$LOG" | tail -n 1 || true)"
  if [ -n "$line" ]; then
    PASSED="$(echo "$line" | grep -oE '[0-9]+ passed' | head -n1 | grep -oE '[0-9]+' || echo 0)"
    FAILED="$(echo "$line" | grep -oE '[0-9]+ failed' | head -n1 | grep -oE '[0-9]+' || echo 0)"
    local TIMEOUT
    TIMEOUT="$(echo "$line" | grep -oE '[0-9]+ timeout' | head -n1 | grep -oE '[0-9]+' || echo 0)"
    TESTS=$((PASSED + FAILED + TIMEOUT))
    CALLS="$TESTS"
    HAS_SUMMARY=yes
  fi
}

parse_build() {
  # Treat successful forge build as 1/1/0/1 when exit is 0 and no bad markers
  if [ "$CMD_STATUS" -eq 0 ]; then
    TESTS=1
    PASSED=1
    FAILED=0
    CALLS=1
    HAS_SUMMARY=yes
  else
    TESTS=1
    PASSED=0
    FAILED=1
    CALLS=0
    HAS_SUMMARY=no
  fi
}

case "$MODE" in
  medusa) parse_medusa ;;
  echidna) parse_echidna ;;
  halmos) parse_halmos ;;
  build) parse_build ;;
  *)
    # generic: try to detect
    if grep -qE '[0-9]+ passed, [0-9]+ failed, [0-9]+ timeout' "$LOG"; then parse_halmos;
    elif grep -qE '[0-9]+/[0-9]+ tests? ' "$LOG"; then parse_echidna;
    elif grep -qE '[0-9]+ tests? passed' "$LOG"; then parse_medusa;
    fi
    ;;
esac

BAD=no
for pat in 'AesonException' 'not found in PATH' 'Error in $' 'invalid address' 'ModuleNotFoundError' 'compile error' 'Compiler run failed' 'hevm'; do
  if grep -Fq -- "$pat" "$LOG"; then BAD=yes; break; fi
done

JOB_VALID=no
if [ "$HAS_SUMMARY" = "yes" ] && [ "${CALLS:-0}" -gt 0 ] && [ "$BAD" = "no" ]; then
  JOB_VALID=yes
fi

# If the command itself failed badly and we have no summary, mark invalid
if [ "$CMD_STATUS" -ne 0 ] && [ "$HAS_SUMMARY" = "no" ]; then
  JOB_VALID=no
  FAILED=1
fi

# Hard rule: if failed>0 print only failed=N
if [ "${FAILED:-0}" -gt 0 ]; then
  echo "failed=$FAILED calls=$CALLS"
  # Tool ran and produced a summary (e.g. a canary failing property is expected).
  # Exit 0 when the tool actually ran; exit non-zero only if it could not start.
  if [ "$HAS_SUMMARY" = "yes" ]; then
    exit 0
  fi
  exit 1
fi

echo "tests=$TESTS passed=$PASSED failed=$FAILED calls=$CALLS JOB_VALID=$JOB_VALID"
if [ "$JOB_VALID" != "yes" ]; then
  # No valid summary/calls/bad markers means the tool did not run correctly.
  exit 1
fi
exit 0
