#!/usr/bin/env bash
set -euo pipefail

MODE=""
LOG=""
CMD=()
PARSE_ONLY=0

while [ $# -gt 0 ]; do
  case "$1" in
    --mode) MODE="$2"; shift 2 ;;
    --log) LOG="$2"; shift 2 ;;
    --parse-only) PARSE_ONLY=1; shift ;;
    --) shift; CMD=("$@"); break ;;
    *) echo "tool=${MODE:-unknown} tests=0 passed=0 failed=0 calls=0 timeouts=0 JOB_VALID=no reason=bad_args"; exit 2 ;;
  esac
done

if [ -z "$MODE" ] || [ -z "$LOG" ]; then
  echo "tool=${MODE:-unknown} tests=0 passed=0 failed=0 calls=0 timeouts=0 JOB_VALID=no reason=bad_args"
  exit 2
fi

if [ "$PARSE_ONLY" -eq 0 ] && [ ${#CMD[@]} -eq 0 ]; then
  echo "tool=${MODE:-unknown} tests=0 passed=0 failed=0 calls=0 timeouts=0 JOB_VALID=no reason=bad_args"
  exit 2
fi

CMD_STATUS=0
if [ "$PARSE_ONLY" -eq 0 ]; then
  mkdir -p "$(dirname "$LOG")"
  set +e
  "${CMD[@]}" >"$LOG" 2>&1
  CMD_STATUS=$?
  set -e
fi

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
  # Derive final result from per-test lines of the last status block,
  # keyed by test name (last occurrence wins). Never trust the
  # "tests: X/Y" progress line, where X/Y means failing/total.
  local counts p f
  counts="$(awk '
    /[A-Za-z0-9_]+\(.*\):[[:space:]]*(passing|failing|shrinking|solved)[[:space:]]*$/ {
      line = $0
      sub(/^[[:space:]]*\[[^]]*\][[:space:]]*/, "", line)
      if (match(line, /^[A-Za-z0-9_]+\(/)) {
        name = substr(line, 1, RLENGTH - 1)
        status = line
        sub(/^.*\):[[:space:]]*/, "", status)
        sub(/[[:space:]]*$/, "", status)
        if (status == "passing") st[name] = "passing"
        else st[name] = "failing"
      }
    }
    END {
      p = 0; f = 0
      for (k in st) { if (st[k] == "passing") p++; else f++ }
      print p + 0, f + 0
    }
  ' "$LOG" 2>/dev/null || true)"
  if [ -n "$counts" ]; then
    p="$(echo "$counts" | cut -d' ' -f1)"
    f="$(echo "$counts" | cut -d' ' -f2)"
    PASSED="${p:-0}"
    FAILED="${f:-0}"
    TESTS=$((PASSED + FAILED))
    if [ "$TESTS" -gt 0 ]; then HAS_SUMMARY=yes; fi
  fi
  local c
  c="$(grep -oiE 'Total calls:[[:space:]]*[0-9]+' "$LOG" | tail -n 1 | grep -oE '[0-9]+' | tail -n 1 || true)"
  if [ -z "$c" ]; then
    c="$(grep -oiE 'calls:[[:space:]]*[0-9]+' "$LOG" | tail -n 1 | grep -oE '[0-9]+' | tail -n 1 || true)"
  fi
  if [ -n "$c" ]; then CALLS="$c"; fi
}

parse_halmos() {
  local p f t line
  p="$(grep -cF '[PASS]' "$LOG" 2>/dev/null || true)"
  f="$(grep -cF '[FAIL]' "$LOG" 2>/dev/null || true)"
  t="$(grep -cF '[TIMEOUT]' "$LOG" 2>/dev/null || true)"
  p="${p:-0}"; f="${f:-0}"; t="${t:-0}"
  if [ "$p" -gt 0 ] || [ "$f" -gt 0 ] || [ "$t" -gt 0 ]; then
    PASSED="$p"; FAILED="$f"; TIMEOUTS="$t"
    TESTS=$((PASSED + FAILED + TIMEOUTS))
    CALLS="${TESTS}"
    HAS_SUMMARY=yes
    return
  fi
  line="$(grep -E 'Symbolic test result:.*passed' "$LOG" | tail -n 1 || true)"
  if [ -n "$line" ]; then
    PASSED="$(echo "$line" | grep -oE '[0-9]+ passed' | head -n1 | grep -oE '[0-9]+' || echo 0)"
    FAILED="$(echo "$line" | grep -oE '[0-9]+ failed' | head -n1 | grep -oE '[0-9]+' || echo 0)"
    local TO
    TO="$(echo "$line" | grep -oE '[0-9]+ timeouts?' | head -n1 | grep -oE '[0-9]+' || echo 0)"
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
    if grep -qF '[PASS]' "$LOG" 2>/dev/null || grep -qE 'Symbolic test result:.*passed' "$LOG" 2>/dev/null; then parse_halmos;
    elif grep -qE '^[[:space:]]*(\[[^]]*\][[:space:]]*)?[A-Za-z0-9_]+\([^)]*\):[[:space:]]*(passing|failing|shrinking|solved)' "$LOG" 2>/dev/null; then parse_echidna;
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
