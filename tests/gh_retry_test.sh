#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=../scripts/gh_retry.sh
source "$ROOT/scripts/gh_retry.sh"

fail() { printf '%s\n' "$*" >&2; exit 1; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

export GH_RETRY_DELAY=0
export GH_RETRY_ATTEMPTS=4

# ---- retryable error classification ------------------------------------------
gh_is_retryable_error "HTTP 618: 618  (https://release-assets.githubusercontent.com/...)" \
  || fail "HTTP 618 should be retryable"
gh_is_retryable_error "Error 618 jwt:jwt-not-provided" \
  || fail "618 jwt:jwt-not-provided should be retryable"
gh_is_retryable_error "HTTP 502: Bad Gateway" \
  || fail "HTTP 502 should be retryable"
gh_is_retryable_error "HTTP 429: Too Many Requests" \
  || fail "HTTP 429 should be retryable"
gh_is_retryable_error "Get https://example: read tcp: connection reset by peer" \
  || fail "connection reset should be retryable"
gh_is_retryable_error "Get https://example: unexpected EOF" \
  || fail "unexpected EOF should be retryable"

if gh_is_retryable_error "HTTP 404: Not Found"; then
  fail "HTTP 404 must not be retryable"
fi
if gh_is_retryable_error "release not found"; then
  fail "release not found must not be retryable"
fi
if gh_is_retryable_error "no assets match pattern foo-eof.apk"; then
  fail "filename containing eof must not be retryable"
fi

# ---- retries HTTP 618 and discards partial stdout from failed attempts -------
COUNT_FILE="$WORK/count"
echo 0 >"$COUNT_FILE"
flaky_cmd() {
  local n
  n=$(cat "$COUNT_FILE")
  n=$((n + 1))
  echo "$n" >"$COUNT_FILE"
  if [ "$n" -lt 3 ]; then
    printf 'partial-garbage-%d\n' "$n"
    echo "HTTP 618: 618 (https://release-assets.githubusercontent.com/test)" >&2
    return 1
  fi
  printf 'clean-output\n'
}

out=$(gh_retry flaky_cmd 2>"$WORK/flaky.err")
[ "$out" = "clean-output" ] || fail "expected clean stdout, got: $out"
[ "$(cat "$COUNT_FILE")" = "3" ] || fail "expected 3 attempts, got $(cat "$COUNT_FILE")"
grep -q "attempt 1/4 failed" "$WORK/flaky.err" || fail "expected retry log on stderr"

# ---- non-retryable error fails immediately without retrying ------------------
echo 0 >"$COUNT_FILE"
perm_fail_cmd() {
  local n
  n=$(cat "$COUNT_FILE")
  echo $((n + 1)) >"$COUNT_FILE"
  echo "HTTP 404: Not Found" >&2
  return 1
}

if gh_retry perm_fail_cmd >"$WORK/perm.out" 2>"$WORK/perm.err"; then
  fail "permanent error should fail"
fi
[ "$(cat "$COUNT_FILE")" = "1" ] || fail "permanent error should not retry, got $(cat "$COUNT_FILE")"
grep -q "HTTP 404" "$WORK/perm.err" || fail "expected original stderr on permanent failure"

# ---- exhausting retries preserves exit code and final stderr -----------------
echo 0 >"$COUNT_FILE"
always_618_cmd() {
  local n
  n=$(cat "$COUNT_FILE")
  echo $((n + 1)) >"$COUNT_FILE"
  echo "HTTP 618: 618 jwt:expired" >&2
  return 22
}

rc=0
gh_retry always_618_cmd >"$WORK/exhaust.out" 2>"$WORK/exhaust.err" || rc=$?
[ "$rc" -eq 22 ] || fail "expected exit code 22, got $rc"
[ "$(cat "$COUNT_FILE")" = "4" ] || fail "expected 4 attempts, got $(cat "$COUNT_FILE")"
grep -q "HTTP 618" "$WORK/exhaust.err" || fail "expected stderr after exhausting retries"

# ---- preserves caller's EXIT trap --------------------------------------------
trap_before=$(trap -p EXIT)
gh_retry true
trap_after=$(trap -p EXIT)
[ "$trap_before" = "$trap_after" ] || fail "gh_retry modified EXIT trap"

echo "gh_retry tests passed"
