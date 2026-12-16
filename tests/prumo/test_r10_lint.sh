#!/usr/bin/env bash
# prumo R10: shell files pass bash -n and shellcheck. Copied from prumo; do not edit here.
# It runs from the repo root, so shellcheck reads the settings file of the repo.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=/dev/null
source "$here/files.sh"
prumo_git_top R10

if ! command -v shellcheck >/dev/null 2>&1; then
  echo "R10: shellcheck is required and was not found" >&2
  exit 1
fi

cd "$PRUMO_ROOT"
bad=0
show() {
  echo "R10: $1: $2" >&2
  printf '%s\n' "$3" | sed 's/^/R10: /' >&2
  bad=1
}

# bash -n runs on each file; shellcheck runs once on all files, so it follows source between them.
files=()
while IFS= read -r -d '' rel; do
  files+=("$rel")
  out=$(bash -n -- "$rel" 2>&1) || show "$rel" "bash -n failed" "$out"
done < <(prumo_shell_files)

if ((${#files[@]} > 0)); then
  out=$(shellcheck -f gcc -- "${files[@]}" 2>&1) || show "shellcheck" "failed" "$out"
fi

exit "$bad"
