#!/usr/bin/env bash
# check-repo.sh DIR: checks that the git repo at DIR has the three bot-flow callers of
# this repo's templates/workflows (sync-fork.yml, mirror.yml, prumo.yml) in .github/workflows, equal to the templates
# except for the comments after the first line and the bot-flow tag
# (rolfsimoes/gh-bot-flow/<path>@vX.Y.Z), with one tag
# in all of them (but with a .prumo.toml at the top of DIR, prumo.yml and check.yml must call
# rolfsimoes/prumo/check@vX.Y.Z in a uses: line, check.yml with the release scope and the tag, and
# prumo.yml not the old action of this repo; the rest of the two files is free); upstream-pr.yml is
# ignored, with its tag; .github/dependabot.yml equal to this repo's templates/dependabot.yml or to
# tests/earlier/dependabot.yml; its own .github/workflows/check.yml (files on disk);
# a root AGENTS.md whose bot-flow section (from <!-- bot-flow --> to <!-- /bot-flow -->) is equal to
# templates/agents-section.md or to a file tests/earlier/agents-section-*.md; and no tracked agent files below its root (AGENTS.md, CLAUDE.md and llms.txt
# are allowed at the root; node_modules is skipped).
# Prints one line per problem and exits 1; prints nothing and exits 0 when all is
# well; exits 2 on wrong usage.
set -euo pipefail
unset CDPATH

if [ $# -ne 1 ] || [ ! -d "$1" ]; then
  echo "usage: check-repo.sh DIR" >&2
  exit 2
fi

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd -P -- "$1"
top=$(git rev-parse --show-toplevel 2>/dev/null || true)
if [ -z "$top" ] || [ "$(cd -P -- "$top" && pwd)" != "$(pwd)" ]; then
  echo "check-repo.sh: DIR is not the top of a git repository (not a git repository)" >&2
  exit 2
fi
wf=.github/workflows
bad=0

# norm FILE: the file with every bot-flow tag replaced by vX.Y.Z, and without the lines that are empty
# or only a comment; the first line stays.
norm() {
  sed -E -e '2,$ {/^[[:space:]]*#/d;/^[[:space:]]*$/d;}' -e '2,$ s#(rolfsimoes/gh-bot-flow/[A-Za-z0-9_./-]+)@v[0-9]+\.[0-9]+\.[0-9]+#\1@vX.Y.Z#' "$1"
}

# uses_call FILE REGEX: a uses: line (maybe after "- ", maybe quoted) that calls REGEX.
uses_call() {
  grep -Eq "^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*[\"']?$2" "$1"
}

# calls_prumo FILE: the file calls the action of prumo by a release tag.
calls_prumo() {
  uses_call "$1" "rolfsimoes/prumo/check@v[0-9]+[.][0-9]+[.][0-9]+[\"']?([[:space:]]|$)"
}

# releases_with_prumo FILE: one step of the file calls the action of prumo with the release scope and
# the release tag. A step starts at a dash with the indent of the first dash after `steps:`; a dash
# with more indent is part of a step. \047 is a single quote.
releases_with_prumo() {
  awk '
    function step_ends() { if (call && scope && tag) found = 1; call = scope = tag = 0 }
    { sub(/\r$/, ""); sub(/(^|[[:space:]])#.*$/, "") }
    /^[[:space:]]*steps:[[:space:]]*$/ { step_ends(); indent = -1 }
    /^[[:space:]]*-([[:space:]]|$)/ {
      match($0, /-/)
      if (indent < 0) indent = RSTART
      if (RSTART == indent) { step_ends(); sub(/-/, " ") }
    }
    /^[[:space:]]*uses:[[:space:]]*["\047]?rolfsimoes\/prumo\/check@v[0-9]+[.][0-9]+[.][0-9]+["\047]?([[:space:]]|$)/ { call = 1 }
    /(^|[{,[:space:]])release:[[:space:]]*["\047]?true["\047]?([},[:space:]]|$)/ { scope = 1 }
    /(^|[{,[:space:]])tag:[[:space:]]*["\047]?[$][{][{][[:space:]]*inputs[.]tag[[:space:]]*[}][}]/ { tag = 1 }
    END { step_ends(); exit !found }
  ' "$1"
}

for f in sync-fork.yml mirror.yml prumo.yml; do
  if [ ! -f "$wf/$f" ]; then
    echo "missing: .github/workflows/$f"
    bad=1
  elif [ "$f" = prumo.yml ] && [ -f .prumo.toml ]; then
    if ! calls_prumo "$wf/$f" || uses_call "$wf/$f" 'rolfsimoes/gh-bot-flow/prumo@'; then
      echo "old prumo caller: .github/workflows/prumo.yml must call rolfsimoes/prumo/check@vX.Y.Z"
      bad=1
    fi
  elif ! diff -q <(norm "$ROOT/templates/workflows/$f") <(norm "$wf/$f") >/dev/null; then
    echo "differs from bot-flow: .github/workflows/$f"
    bad=1
  fi
done

# All bot-flow refs of the callers use one tag (prumo.yml is not read when .prumo.toml exists).
tags=$(for f in sync-fork.yml mirror.yml prumo.yml; do
  [ ! -f "$wf/$f" ] || { [ "$f" = prumo.yml ] && [ -f .prumo.toml ]; } || grep -Eo 'rolfsimoes/gh-bot-flow/[A-Za-z0-9_./-]+@v[0-9]+\.[0-9]+\.[0-9]+' "$wf/$f" || true
done | sed -E 's/.*@//' | sort -u)
if [ "$(printf '%s\n' "$tags" | grep -c .)" -gt 1 ]; then
  echo "mixed bot-flow tags: $(printf '%s' "$tags" | tr '\n' ' ')"
  bad=1
fi

if [ ! -f "$wf/check.yml" ]; then
  echo "missing: .github/workflows/check.yml"
  bad=1
elif [ -f .prumo.toml ] && ! releases_with_prumo "$wf/check.yml"; then
  # shellcheck disable=SC2016
  printf '%s%s\n' 'no prumo rule in the release: .github/workflows/check.yml must call ' \
    'rolfsimoes/prumo/check@vX.Y.Z, with release: true and tag: ${{ inputs.tag }}'
  bad=1
fi

if [ ! -f .github/dependabot.yml ]; then
  echo "missing: .github/dependabot.yml"
  bad=1
elif ! cmp -s "$ROOT/templates/dependabot.yml" .github/dependabot.yml \
  && ! cmp -s "$ROOT/tests/earlier/dependabot.yml" .github/dependabot.yml; then
  echo "differs from bot-flow: .github/dependabot.yml"
  bad=1
fi

sec=$(mktemp) || exit 2
trap 'rm -f "$sec"' EXIT
# The section of AGENTS.md is the template, or the one of an earlier version in tests/earlier.
section_ok=0
if [ -f AGENTS.md ]; then
  awk -v s='<!-- bot-flow -->' -v e='<!-- /bot-flow -->' \
    '$0 == s { p = 1 } p { print } p && $0 == e { exit }' AGENTS.md >"$sec"
  for f in "$ROOT/templates/agents-section.md" "$ROOT"/tests/earlier/agents-section-*.md; do
    if [ -f "$f" ] && cmp -s "$sec" "$f"; then section_ok=1; fi
  done
fi
if [ "$section_ok" = 0 ]; then
  echo "differs from bot-flow: AGENTS.md section"
  bad=1
fi

list=$(mktemp) || exit 2
trap 'rm -f "$list" "$sec"' EXIT
git ls-files -z | sort -z >"$list" || { echo "check-repo.sh: git ls-files failed" >&2; exit 2; }

while IFS= read -r -d '' p; do
  case "$p" in
    */*) ;;
    *) continue ;;
  esac
  case "/$p/" in
    */node_modules/*) continue ;;
  esac
  case "${p##*/}" in
    AGENTS.md|CLAUDE.md|llms.txt)
      echo "agent file: $p"
      bad=1
      ;;
  esac
done <"$list"

exit "$bad"
