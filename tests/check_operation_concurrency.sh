#!/usr/bin/env bash
set -euo pipefail

: "${DBPM_DB_USER:?Set DBPM_DB_USER}"
: "${DBPM_DB_PASSWORD:?Set DBPM_DB_PASSWORD}"
: "${DBPM_DB_DSN:?Set DBPM_DB_DSN}"

test_dir=$(mktemp -d)
trap 'rm -r "$test_dir"' EXIT
connection="${DBPM_DB_USER}/${DBPM_DB_PASSWORD}@${DBPM_DB_DSN}"
test_scope="APPLICATION:CHECK_OP_${RANDOM}_${RANDOM}"
participant_scope="APPLICATION:CHECK_PART_${RANDOM}_${RANDOM}"

sql -s "$connection" @tests/operation_concurrency_holder.sql "$test_scope" "$participant_scope" >"$test_dir/holder.log" 2>&1 &
holder_pid=$!
ready=false
for attempt in $(seq 1 20); do
  if sql -s "$connection" @tests/operation_concurrency_ready.sql "$test_scope" >"$test_dir/ready.log" 2>&1 && rg -q 'HOLDER_READY' "$test_dir/ready.log"; then
    ready=true
    break
  fi
  if ! kill -0 "$holder_pid" 2>/dev/null; then break; fi
  sleep 0.25
done
if [[ "$ready" != true ]]; then
  sed -n '1,100p' "$test_dir/holder.log"
  sed -n '1,100p' "$test_dir/ready.log"
  exit 1
fi
start_seconds=$SECONDS
sql -s "$connection" @tests/operation_concurrency_contender.sql "$participant_scope" >"$test_dir/contender.log" 2>&1 || {
  sed -n '1,100p' "$test_dir/contender.log"
  wait "$holder_pid" || true
  exit 1
}
elapsed_seconds=$((SECONDS - start_seconds))
if (( elapsed_seconds >= 15 )); then
  printf 'Contender took %s seconds; expected prompt busy response\n' "$elapsed_seconds"
  exit 1
fi
wait "$holder_pid"
rg -q 'CONTENDER_BUSY' "$test_dir/contender.log"
rg -q 'HOLDER_RELEASED' "$test_dir/holder.log"
printf 'Two-session operation contention passed\n'
