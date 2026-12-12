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
    *) echo "tool=${MODE:-unknown} tests=0 passed=0 failed=0 calls=0 timeouts=0 JOB_VALID=no reason=bad_args"; exit 2 ;;
  esac
done

if [ -z "$MODE" ] || [ -z "$LOG" ] || [ ${#CMD[@]} -eq 0 ]; then
  echo "tool=${MODE:-unknown} tests=0 passed=0 failed=0 calls=0 timeouts=0 JOB_VALID=no reason=bad_args"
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
TIMEOUTS=0
HAS_SUMMARY=no

parse_medusa() {
  local line
  line="$(grep -E 'Test summary:.*passed.*failed' "$LOG" | tail -n 1 || true)"
  if [ -n "$line" ]; then
    PASSED="$(echo "$line" | grep -oE '[0-9]+ test\(s\) passed' | head -n1 | grep -oE '[0-9]+' || echo 0)"
    FAILED="$(echo "$line" | grep -oE '[0-9]+ test\(s\) failed' | head -n1 | grep -oE '[0-9]+' || echo 0)"
    TESTS=$((PASSED + FAILED))
    HAS_SUMMARY=yes
  fi
  local c
  c="$(grep -oiE 'total calls[^0-9]*[0-9]+' "$LOG" | tail -n 1 | grep -oE '[0-9]+' | tail -n 1 || true)"
  if [ -z "$c" ]; then
    c="$(grep -oiE 'calls:[[:space:]]*[0-9]+' "$LOG" | tail -n 1 | grep -oE '[0-9]+' | tail -n 1 || true)"
  fi
  if [ -n "$c" ]; then CALLS="$c"; fi
}

parse_echidna() {
  local line
  line="$(grep -E 'tests:[[:space:]]*[0-9]+/[0-9]+' "$LOG" | tail -n 1 || true)"
  if [ -n "$line" ]; then
    PASSED="$(echo "$line" | grep -oE '[0-9]+/[0-9]+' | head -n1 | cut -d/ -f1 || echo 0)"
    TESTS="$(echo "$line" | grep -oE '[0-9]+/[0-9]+' | head -n1 | cut -d/ -f2 || echo 0)"
    FAILED=$((TESTS - PASSED))
    HAS_SUMMARY=yes
  fi
  # fallback: count passing/failing lines
  if [ "$HAS_SUMMARY" = "no" ]; then
    local p f
    p="$(grep -cE ': passing' "$LOG" 2>/dev/null || true)"
    f="$(grep -cE ': failing' "$LOG" 2>/dev/null || true)"
    p="${p:-0}"; f="${f:-0}"
    if [ "$p" -gt 0 ] || [ "$f" -gt 0 ]; then
      PASSED="$p"; FAILED="$f"; TESTS=$((PASSED + FAILED)); HAS_SUMMARY=yes
    fi
  fi
  local c
  c="$(grep -oiE 'Total calls:[[:space:]]*[0-9]+' "$LOG" | tail -n 1 | grep -oE '[0-9]+' | tail -n 1 || true)"
  if [ -z "$c" ]; then
    c="$(grep -oiE 'calls:[[:space:]]*[0-9]+' "$LOG" | tail -n 1 | grep -oE '[0-9]+' | tail -n 1 || true)"
  fi
  if [ -n "$c" ]; then CALLS="$c"; fi
}

parse_halmos() {
  local line
  line="$(grep -E 'Symbolic test result:.*passed' "$LOG" | tail -n 1 || true)"
  if [ -n "$line" ]; then
    PASSED="$(echo "$line" | grep -oE '[0-9]+ passed' | head -n1 | grep -oE '[0-9]+' || echo 0)"
    FAILED="$(echo "$line" | grep -oE '[0-9]+ failed' | head -n1 | grep -oE '[0-9]+' || echo 0)"
    local TO
    TO="$(echo "$line" | grep -oE '[0-9]+ timeout' | head -n1 | grep -oE '[0-9]+' || echo 0)"
    TIMEOUTS="${TO:-0}"
    TESTS=$((PASSED + FAILED + TIMEOUTS))
    CALLS="${TESTS}"
    HAS_SUMMARY=yes
  fi
}

parse_build() {
  if [ "$CMD_STATUS" -eq 0 ]; then
    TESTS=1; PASSED=1; FAILED=0; CALLS=1; TIMEOUTS=0; HAS_SUMMARY=yes
  else
    TESTS=1; PASSED=0; FAILED=1; CALLS=0; TIMEOUTS=0; HAS_SUMMARY=yes
  fi
}

case "$MODE" in
  medusa) parse_medusa ;;
  echidna) parse_echidna ;;
  halmos) parse_halmos ;;
  build) parse_build ;;
  *)
    if grep -qE 'Symbolic test result:.*passed' "$LOG" 2>/dev/null; then parse_halmos;
    elif grep -qE 'tests:[[:space:]]*[0-9]+/[0-9]+' "$LOG" 2>/dev/null; then parse_echidna;
    elif grep -qE 'Test summary:.*passed.*failed' "$LOG" 2>/dev/null; then parse_medusa;
    fi
    ;;
esac

BAD=no
BAD_REASON=""
for pat in 'AesonException' 'not found in PATH' 'Error in $' 'invalid address' 'ModuleNotFoundError' 'compile error' 'Compiler run failed' 'hevm internal error'; do
  if grep -Fq -- "$pat" "$LOG" 2>/dev/null; then BAD=yes; BAD_REASON="bad_marker"; break; fi
done
if grep -Eq 'panic:|SIGSEGV|segmentation violation' "$LOG" 2>/dev/null; then
  BAD=yes; BAD_REASON="panic"
fi
if [ "$CMD_STATUS" -eq 143 ]; then
  BAD=yes; BAD_REASON="exit_143"
fi

REASON="ok"
JOB_VALID=no
if [ "$HAS_SUMMARY" = "no" ]; then
  REASON="no_summary"
elif [ "$BAD" = "yes" ]; then
  REASON="$BAD_REASON"
elif [ "$MODE" = "halmos" ]; then
  if [ "${TESTS:-0}" -gt 0 ]; then JOB_VALID=yes; REASON="ok"; else REASON="no_tests"; fi
else
  if [ "${TESTS:-0}" -gt 0 ] && [ "${CALLS:-0}" -gt 0 ]; then JOB_VALID=yes; REASON="ok";
  elif [ "${TESTS:-0}" -le 0 ]; then REASON="no_tests";
  else REASON="no_calls"; fi
fi

echo "tool=$MODE tests=$TESTS passed=$PASSED failed=$FAILED calls=$CALLS timeouts=$TIMEOUTS JOB_VALID=$JOB_VALID reason=$REASON"
if [ "$JOB_VALID" != "yes" ]; then
  exit 1
fi
exit 0
