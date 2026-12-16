#!/usr/bin/env bash
# prumo R07 R08 R10: the file list shared by the checks. Copied from prumo; do not edit here.
# Sourced by the checks, not run. It only defines functions and PRUMO_ROOT, the repo top (two
# folders above this file). It takes no argument.
#
# The list is what git knows: tracked files and files not ignored. Cache, environment, build and
# metadata folders are skipped. Lists are NUL separated, as paths relative to the root.
# Each check calls `prumo_git_top RULE` in the main shell before it uses a list. Outside the top of
# a git work tree, or when the git listing fails, it prints `RULE: not a git work tree: <root>` and
# exits 1. Without a rule id it prints `files: a rule id is required` and exits 1.

PRUMO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
PRUMO_SKIPPED_FOLDERS=(
  .git __pycache__ .pytest_cache .ruff_cache .mypy_cache .tox .venv venv env node_modules build dist
)

# Succeeds when a relative path has a skipped folder (or a skipped name) in it.
prumo_is_skipped() {
  local name
  for name in "${PRUMO_SKIPPED_FOLDERS[@]}"; do
    case "/$1/" in *"/$name/"*) return 0 ;; esac
  done
  case "/$1/" in *.egg-info/*) return 0 ;; esac
  return 1
}

# The listing command of the repo files: NUL separated names.
prumo_git_list() {
  git -C "$PRUMO_ROOT" ls-files --cached --others --exclude-standard -z
}

# Exits 1 unless the root is the top of a git work tree and the git listing works. Call it in the
# main shell with the rule id.
prumo_git_top() {
  if [[ $# -lt 1 || -z $1 ]]; then
    echo "files: a rule id is required" >&2
    exit 1
  fi
  local top
  if ! top="$(git -C "$PRUMO_ROOT" rev-parse --show-toplevel 2>/dev/null)" ||
    [[ "$(cd "$top" && pwd -P)" != "$PRUMO_ROOT" ]] ||
    ! prumo_git_list >/dev/null 2>&1; then
    echo "$1: not a git work tree: $PRUMO_ROOT" >&2
    exit 1
  fi
}

# Prints each repo file as a relative path ending in NUL.
prumo_repo_files() {
  local rel
  while IFS= read -r -d '' rel; do
    prumo_emit_file "$rel"
  done < <(prumo_git_list)
}

prumo_emit_file() {
  local rel=${1#./}
  [[ -n $rel ]] || return 0
  if prumo_is_skipped "$rel"; then return 0; fi
  [[ -f "$PRUMO_ROOT/$rel" ]] || return 0
  printf '%s\0' "$rel"
}

# Prints the repo files that hold no NUL byte.
prumo_text_files() {
  local rel
  while IFS= read -r -d '' rel; do
    if cmp -s <(tr -d "\0" <"$PRUMO_ROOT/$rel" 2>/dev/null) "$PRUMO_ROOT/$rel"; then
      printf '%s\0' "$rel"
    fi
  done < <(prumo_repo_files)
}

# Prints the shell files: named *.sh or *.bash, or a first line that is a bash or sh shebang.
prumo_shell_files() {
  local rel first
  local shebang="^#![[:space:]]*(/[^[:space:]]*/)?(env[[:space:]]+(-S[[:space:]]+)?)?"
  shebang+="(ba)?sh([[:space:]]|$)"
  while IFS= read -r -d '' rel; do
    case $rel in
      *.sh | *.bash)
        printf '%s\0' "$rel"
        continue
        ;;
    esac
    first="$(head -n 1 -- "$PRUMO_ROOT/$rel" 2>/dev/null | tr -d '\0')" || true
    if [[ $first =~ $shebang ]]; then printf '%s\0' "$rel"; fi
  done < <(prumo_repo_files)
}
