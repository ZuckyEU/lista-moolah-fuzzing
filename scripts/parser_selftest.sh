#!/usr/bin/env bash
# Parser self-test: validates scripts/run_tool.sh against synthetic fixtures.
# Exits non-zero if any expected count does not match.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIX="$ROOT/fixtures"
PARSER="$ROOT/scripts/run_tool.sh"
FAIL=0

check() {
  local mode="$1"
  local file="$2"
  local exp="$3"
  local out
  out="$(bash "$PARSER" --mode "$mode" --log "$FIX/$file" --parse-only 2>&1)" || true
  if printf '%s\n' "$out" | grep -Fq -- "$exp"; then
    echo "selftest ok mode=$mode fixture=$file"
  else
    echo "selftest FAIL mode=$mode fixture=$file expected=[$exp] got=[$out]"
    FAIL=1
  fi
}

check echidna echidna-all-pass.txt "tests=25 passed=25 failed=0 calls=866101 timeouts=0"
check echidna echidna-one-fail.txt "tests=25 passed=24 failed=1 calls=1000 timeouts=0"
check medusa  medusa-pass.txt      "tests=24 passed=24 failed=0 calls=500000 timeouts=0"
check medusa  medusa-one-fail.txt  "tests=25 passed=24 failed=1 calls=500000 timeouts=0"
check halmos  halmos-pass.txt      "tests=5 passed=5 failed=0 calls=5 timeouts=0"
check halmos  halmos-fail.txt      "tests=5 passed=4 failed=1 calls=5 timeouts=0"

if [ "$FAIL" -ne 0 ]; then
  echo "parser_selftest=fail"
  exit 1
fi
echo "parser_selftest=pass"
exit 0
