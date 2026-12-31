#!/usr/bin/env bash
# check-repo.sh DIR: checks the git repo at DIR against this repo.
# Callers sync-fork.yml, mirror.yml and bot-flow-deliver.yml in
# .github/workflows equal templates/workflows, except comments after line 1,
# the branches: line of bot-flow-deliver.yml and the tag
# (rolfsimoes/gh-bot-flow/<path>@vX.Y.Z), which is one in all of them.
# With a .prumo.toml at the top: prumo.yml and check.yml call
# rolfsimoes/prumo/check@vX.Y.Z in a uses: line, check.yml with the release
# scope and the tag, and prumo.yml not the old action of this repo.
# Without it prumo.yml is free, but must not call the old action.
# upstream-pr.yml is ignored. Also checked:
# - .github/dependabot.yml equals templates/dependabot.yml or
#   tests/earlier/dependabot.yml;
# - .github/workflows/check.yml exists;
# - the root AGENTS.md section (<!-- bot-flow --> to <!-- /bot-flow -->)
#   equals templates/agents-section.md or tests/earlier/agents-section-*.md;
# - no tracked AGENTS.md, CLAUDE.md or llms.txt below the root
#   (node_modules is skipped).
# Prints one line per problem and exits 1; exits 2 on wrong usage.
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
  echo "check-repo.sh: DIR is not the top of a git repository" \
    "(not a git repository)" >&2
  exit 2
fi
wf=.github/workflows
bad=0

# norm FILE: the file with each bot-flow tag as vX.Y.Z, and without empty
# or comment lines; line 1 stays. Each project keeps its own lists: the
# branches: line of bot-flow-deliver.yml and a keep: input of sync-fork.yml
# are dropped too.
norm() {
  local tag='(rolfsimoes/gh-bot-flow/[A-Za-z0-9_./-]+)'
  tag+='@v[0-9]+\.[0-9]+\.[0-9]+'
  local drop='/^[[:space:]]*$/d'
  case $(basename "$1") in
    bot-flow-deliver.yml) drop='/^    branches: /d' ;;
    sync-fork.yml) drop='/^          keep: /d' ;;
  esac
  sed -E -e "2,\$ {/^[[:space:]]*#/d;/^[[:space:]]*\$/d;$drop;}" \
    -e "2,\$ s#$tag#\1@vX.Y.Z#" "$1"
}

# uses_call FILE REGEX: a uses: line (maybe after "- ", maybe quoted)
# that calls REGEX.
uses_call() {
  grep -Eq "^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*[\"']?$2" "$1"
}

# calls_prumo FILE: the file calls the action of prumo by a release tag.
calls_prumo() {
  local re='rolfsimoes/prumo/check@v[0-9]+[.][0-9]+[.][0-9]+'
  uses_call "$1" "${re}[\"']?([[:space:]]|\$)"
}

# releases_with_prumo FILE: one step calls the action of prumo with the
# release scope and the release tag. A step starts at a dash with the indent
# of the first dash after `steps:`; a deeper dash is part of a step.
# \047 is a single quote.
releases_with_prumo() {
  awk '
    BEGIN {
      q = "[\"\047]?"
      use_re = "^[[:space:]]*uses:[[:space:]]*" q
      use_re = use_re "rolfsimoes/prumo/check@v[0-9]+[.][0-9]+[.][0-9]+"
      use_re = use_re q "([[:space:]]|$)"
      scope_re = "(^|[{,[:space:]])release:[[:space:]]*" q "true" q
      scope_re = scope_re "([},[:space:]]|$)"
      tag_re = "(^|[{,[:space:]])tag:[[:space:]]*" q
      tag_re = tag_re "[$][{][{][[:space:]]*inputs[.]tag[[:space:]]*[}][}]"
    }
    function step_ends() {
      if (call && scope && tag) found = 1
      call = scope = tag = 0
    }
    { sub(/\r$/, ""); sub(/(^|[[:space:]])#.*$/, "") }
    /^[[:space:]]*steps:[[:space:]]*$/ { step_ends(); indent = -1 }
    /^[[:space:]]*-([[:space:]]|$)/ {
      match($0, /-/)
      if (indent < 0) indent = RSTART
      if (RSTART == indent) { step_ends(); sub(/-/, " ") }
    }
    $0 ~ use_re { call = 1 }
    $0 ~ scope_re { scope = 1 }
    $0 ~ tag_re { tag = 1 }
    END { step_ends(); exit !found }
  ' "$1"
}

for f in sync-fork.yml mirror.yml bot-flow-deliver.yml; do
  if [ ! -f "$wf/$f" ]; then
    echo "missing: .github/workflows/$f"
    bad=1
  elif ! diff -q <(norm "$ROOT/templates/workflows/$f") \
    <(norm "$wf/$f") >/dev/null; then
    echo "differs from bot-flow: .github/workflows/$f"
    bad=1
  fi
done

# prumo.yml is needed only with a .prumo.toml.
old_caller="old prumo caller: .github/workflows/prumo.yml"
old_caller+=" must call rolfsimoes/prumo/check@vX.Y.Z"
if [ -f .prumo.toml ]; then
  if [ ! -f "$wf/prumo.yml" ]; then
    echo "missing: .github/workflows/prumo.yml"
    bad=1
  elif ! calls_prumo "$wf/prumo.yml" ||
    uses_call "$wf/prumo.yml" 'rolfsimoes/gh-bot-flow/prumo@'; then
    echo "$old_caller"
    bad=1
  fi
elif [ -f "$wf/prumo.yml" ] &&
  uses_call "$wf/prumo.yml" 'rolfsimoes/gh-bot-flow/prumo@'; then
  echo "$old_caller"
  bad=1
fi

# The callers use one bot-flow tag.
tagre='rolfsimoes/gh-bot-flow/[A-Za-z0-9_./-]+'
tagre+='@v[0-9]+\.[0-9]+\.[0-9]+'
tags=$(for f in sync-fork.yml mirror.yml bot-flow-deliver.yml; do
  [ ! -f "$wf/$f" ] || grep -Eo "$tagre" "$wf/$f" || true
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
  printf '%s%s%s\n' \
    'no prumo rule in the release: .github/workflows/check.yml must call ' \
    'rolfsimoes/prumo/check@vX.Y.Z, with release: true and ' \
    'tag: ${{ inputs.tag }}'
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
# The AGENTS.md section is the template or an earlier one in tests/earlier.
section_ok=0
if [ -f AGENTS.md ]; then
  awk -v s='<!-- bot-flow -->' -v e='<!-- /bot-flow -->' \
    '$0 == s { p = 1 } p { print } p && $0 == e { exit }' AGENTS.md >"$sec"
  for f in "$ROOT/templates/agents-section.md" \
    "$ROOT"/tests/earlier/agents-section-*.md; do
    if [ -f "$f" ] && cmp -s "$sec" "$f"; then section_ok=1; fi
  done
fi
if [ "$section_ok" = 0 ]; then
  echo "differs from bot-flow: AGENTS.md section"
  bad=1
fi

list=$(mktemp) || exit 2
trap 'rm -f "$list" "$sec"' EXIT
git ls-files -z | sort -z >"$list" || {
  echo "check-repo.sh: git ls-files failed" >&2
  exit 2
}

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
