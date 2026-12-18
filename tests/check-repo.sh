#!/usr/bin/env bash
# check-repo.sh DIR: checks that the git repo at DIR has the four bot-flow callers of
# this repo's templates/workflows in .github/workflows, equal to the templates
# except for the bot-flow tag (rolfsimoes/gh-bot-flow/<path>@vX.Y.Z), with one tag
# in all of them; .github/dependabot.yml equal to this repo's
# templates/dependabot.yml; its own .github/workflows/check.yml (files on disk);
# a root AGENTS.md whose bot-flow section (from <!-- bot-flow --> to <!-- /bot-flow -->) is equal to
# templates/agents-section.md; and no tracked agent files below its root (AGENTS.md, CLAUDE.md and llms.txt
# are allowed at the root; node_modules is skipped).
# Prints one line per problem and exits 1; prints nothing and exits 0 when all is
# well; exits 2 on wrong usage.
set -euo pipefail

if [ $# -ne 1 ] || [ ! -d "$1" ]; then
  echo "usage: check-repo.sh DIR" >&2
  exit 2
fi

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CDPATH='' cd -P -- "$1"
top=$(git rev-parse --show-toplevel 2>/dev/null || true)
if [ -z "$top" ] || [ "$(CDPATH='' cd -P -- "$top" && pwd)" != "$(pwd)" ]; then
  echo "check-repo.sh: DIR is not the top of a git repository (not a git repository)" >&2
  exit 2
fi
wf=.github/workflows
bad=0

# norm FILE: the file with every bot-flow tag replaced by vX.Y.Z; the first line stays.
norm() {
  sed -E '2,$ s#(rolfsimoes/gh-bot-flow/[A-Za-z0-9_./-]+)@v[0-9]+\.[0-9]+\.[0-9]+#\1@vX.Y.Z#' "$1"
}

for f in sync-fork.yml upstream-pr.yml mirror.yml prumo.yml; do
  if [ ! -f "$wf/$f" ]; then
    echo "missing: .github/workflows/$f"
    bad=1
  elif ! diff -q <(norm "$ROOT/templates/workflows/$f") <(norm "$wf/$f") >/dev/null; then
    echo "differs from bot-flow: .github/workflows/$f"
    bad=1
  fi
done

# All bot-flow refs of the callers use one tag.
tags=$(for f in sync-fork.yml upstream-pr.yml mirror.yml prumo.yml; do
  [ ! -f "$wf/$f" ] || grep -Eo 'rolfsimoes/gh-bot-flow/[A-Za-z0-9_./-]+@v[0-9]+\.[0-9]+\.[0-9]+' "$wf/$f" || true
done | sed -E 's/.*@//' | sort -u)
if [ "$(printf '%s\n' "$tags" | grep -c .)" -gt 1 ]; then
  echo "mixed bot-flow tags: $(printf '%s' "$tags" | tr '\n' ' ')"
  bad=1
fi

if [ ! -f "$wf/check.yml" ]; then
  echo "missing: .github/workflows/check.yml"
  bad=1
fi

if [ ! -f .github/dependabot.yml ]; then
  echo "missing: .github/dependabot.yml"
  bad=1
elif ! cmp -s "$ROOT/templates/dependabot.yml" .github/dependabot.yml; then
  echo "differs from bot-flow: .github/dependabot.yml"
  bad=1
fi

if [ ! -f AGENTS.md ] || ! cmp -s <(awk -v s='<!-- bot-flow -->' -v e='<!-- /bot-flow -->' \
  '$0 == s { p = 1 } p { print } p && $0 == e { exit }' AGENTS.md) "$ROOT/templates/agents-section.md"; then
  echo "differs from bot-flow: AGENTS.md section"
  bad=1
fi

list=$(mktemp) || exit 2
trap 'rm -f "$list"' EXIT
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
