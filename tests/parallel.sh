#!/usr/bin/env bash
# parallel.sh SUITE...: runs the suites at the same time.
# Prints the output of each in the order given.
# Exits 1 when any suite failed. Used by make check and .prumo/check.
set -u
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
pids=()

# Stops a process and the processes under it, parent first.
# shellcheck disable=SC2317,SC2329
kill_tree() {
  local c kids
  kids=$(pgrep -P "$1" 2>/dev/null)
  kill "$1" 2>/dev/null
  for c in $kids; do kill_tree "$c"; done
}

# Stops the running suites. Background jobs ignore SIGINT.
# shellcheck disable=SC2317,SC2329
stop() {
  local p
  for p in "${pids[@]}"; do kill_tree "$p"; done
  exit "$1"
}
trap 'stop 130' INT
trap 'stop 143' TERM
i=0
for suite in "$@"; do
  bash "$suite" >"$dir/$i.out" 2>&1 &
  pids+=("$!")
  i=$((i + 1))
done
rc=0
i=0
for suite in "$@"; do
  r=0
  wait "${pids[$i]}" || r=$?
  cat "$dir/$i.out"
  if [ "$r" != 0 ]; then
    echo "# $suite failed (exit $r)"
    rc=1
  fi
  i=$((i + 1))
done
exit "$rc"
