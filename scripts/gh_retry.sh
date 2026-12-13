#!/usr/bin/env bash

# Retry read-only GitHub CLI calls on transient CDN/API errors such as
# release-assets.githubusercontent.com HTTP 618 (jwt:expired / jwt-not-provided),
# HTTP 429/5xx, and transient network/TLS timeouts.
#
# Stdout is buffered and emitted only on success (or final failure) so retrying
# a command whose stdout is redirected to a file never concatenates partial
# output. Traps are not modified, so sourcing this in scripts with EXIT traps
# (such as manifest.sh) is safe.

gh_is_retryable_error() {
  local err=${1-}
  local lower=${err,,}

  case "$lower" in
    *"http 618"*|*"618 jwt:"*|*"jwt:expired"*|*"jwt:jwt-not-provided"*|\
    *"http 408"*|*"http 429"*|*"too many requests"*|*"rate limit"*|\
    *"http 5"[0-9][0-9]*|*"bad gateway"*|*"service unavailable"*|*"gateway timeout"*|\
    *"connection reset"*|*"connection refused"*|*"connection lost"*|*"broken pipe"*|\
    *"timed out"*|*"timeout"*|*"context deadline exceeded"*|\
    *"tls handshake"*|*"unexpected eof"*|*": eof"*|*"stream error"*|\
    *"temporary failure"*|*"server closed idle connection"*)
      return 0
      ;;
  esac
  return 1
}

gh_retry() {
  local max_attempts=${GH_RETRY_ATTEMPTS:-5}
  local delay=${GH_RETRY_DELAY:-2}
  local attempt=1
  local rc=0
  local tmp_out tmp_err err_text first_line

  if [ "$#" -eq 0 ]; then
    echo "gh_retry: command required" >&2
    return 1
  fi

  tmp_out=$(mktemp)
  tmp_err=$(mktemp)

  while true; do
    : >"$tmp_out"
    : >"$tmp_err"
    if "$@" >"$tmp_out" 2>"$tmp_err"; then
      cat "$tmp_out"
      cat "$tmp_err" >&2
      rm -f "$tmp_out" "$tmp_err"
      return 0
    else
      rc=$?
    fi

    err_text=$(cat "$tmp_err")
    if [ "$attempt" -ge "$max_attempts" ] || ! gh_is_retryable_error "$err_text"; then
      cat "$tmp_out"
      cat "$tmp_err" >&2
      rm -f "$tmp_out" "$tmp_err"
      return "$rc"
    fi

    first_line=${err_text%%$'\n'*}
    printf 'gh_retry: attempt %d/%d failed (rc=%d); retrying in %ss: %s\n' \
      "$attempt" "$max_attempts" "$rc" "$delay" "$first_line" >&2
    if [ "$delay" != "0" ]; then
      sleep "$delay"
      delay=$((delay * 2))
    fi
    attempt=$((attempt + 1))
  done
}
