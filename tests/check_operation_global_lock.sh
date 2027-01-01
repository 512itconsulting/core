#!/usr/bin/env bash
set -euo pipefail

: "${DBPM_DB_USER:?Set DBPM_DB_USER}"
: "${DBPM_DB_PASSWORD:?Set DBPM_DB_PASSWORD}"
: "${DBPM_DB_DSN:?Set DBPM_DB_DSN}"

test_dir=$(mktemp -d)
trap 'rm -r "$test_dir"' EXIT
connection="${DBPM_DB_USER}/${DBPM_DB_PASSWORD}@${DBPM_DB_DSN}"

sql -s "$connection" @tests/operation_global_lock_holder.sql >"$test_dir/holder.log" 2>&1 &
holder_pid=$!
ready=false
for attempt in $(seq 1 80); do
  if rg -q 'GLOBAL_LOCK_HELD' "$test_dir/holder.log"; then
    ready=true
    break
  fi
  if ! kill -0 "$holder_pid" 2>/dev/null; then break; fi
  sleep 0.25
done
if [[ "$ready" != true ]]; then
  sed -n '1,100p' "$test_dir/holder.log"
  exit 1
fi

sql -s "$connection" @tests/operation_global_lock_contender.sql >"$test_dir/contender.log" 2>&1 &
contender_pid=$!
entered=false
for attempt in $(seq 1 80); do
  if rg -q 'CONTENDER_ENTERING_API' "$test_dir/contender.log"; then
    entered=true
    break
  fi
  if ! kill -0 "$contender_pid" 2>/dev/null; then break; fi
  sleep 0.25
done
if [[ "$entered" != true ]] || ! kill -0 "$contender_pid" 2>/dev/null || rg -q 'GLOBAL_LOCK_RELEASED' "$test_dir/holder.log"; then
  sed -n '1,100p' "$test_dir/contender.log"
  printf 'Contender did not reach the held global lock\n'
  wait "$holder_pid" || true
  exit 1
fi
wait "$holder_pid"
wait "$contender_pid"
rg -q 'GLOBAL_LOCK_RELEASED' "$test_dir/holder.log"
rg -q 'GLOBAL_LOCK_CONTENDER_COMPLETE' "$test_dir/contender.log"
printf 'Uncommitted global-lock contention passed\n'
