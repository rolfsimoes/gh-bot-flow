#!/usr/bin/env bash
# public-files.sh SHA DROPPED FILES: the public files of the commit SHA, as the mirror makes them.
#
# Run it in a repository. It writes to the file DROPPED the paths of that commit which the mirror
# leaves out, each ended by a NUL. It writes the other files, with their modes, to the new folder FILES,
# makes it a git work tree whose index lists all of them, with no commit, and prints the git tree of the
# public files. A folder FILES that exists is refused. The index and the work tree of the repository
# stay as they were.
#
# Left out, when present: AGENTS.md, CLAUDE.md and llms.txt at any depth, the files sync-fork.yml,
# upstream-pr.yml, mirror.yml and prumo.yml in .github/workflows, .github/dependabot.yml,
# .github/bot-flow.toml, and the folder .prumo/ at the top with everything under it.
#
# It runs with bash 3.2 and the tools of BSD, since the command release runs it on the machine of the
# owner. The action mirror-tree runs it too.
set -euo pipefail
unset CDPATH

if [ $# -ne 3 ]; then
  echo "usage: public-files.sh SHA DROPPED FILES" >&2
  exit 2
fi
sha=$1
dropped=$2
files=$3

if [ -e "$files" ] || [ -L "$files" ]; then
  echo "public-files.sh: $files exists already." >&2
  exit 1
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/public-files.XXXXXX")
made=0
done_ok=0
cleanup() {
  rm -rf "$work"
  if [ "$made" = 1 ] && [ "$done_ok" = 0 ]; then rm -rf "$files"; fi
}
trap cleanup EXIT

idx=$work/index
list=$work/list
GIT_INDEX_FILE=$idx git read-tree "$sha"
git ls-tree -r -z --name-only "$sha" >"$list"
while IFS= read -r -d '' path; do
  case "$path" in
    .prumo/*) printf '%s\0' "$path"; continue ;;
  esac
  case "${path##*/}" in
    AGENTS.md|CLAUDE.md|llms.txt) ;;
    *)
      case "$path" in
        .github/workflows/sync-fork.yml|.github/workflows/upstream-pr.yml|.github/workflows/mirror.yml|.github/workflows/prumo.yml|.github/dependabot.yml|.github/bot-flow.toml) ;;
        *) continue ;;
      esac
      ;;
  esac
  printf '%s\0' "$path"
done <"$list" >"$dropped"
GIT_INDEX_FILE=$idx git update-index -z --force-remove --stdin <"$dropped"
tree=$(GIT_INDEX_FILE=$idx git write-tree)

# The files of that tree, in a git work tree whose index lists every one, ignored ones too.
mkdir -p "$files"
made=1
GIT_INDEX_FILE=$idx git checkout-index -a -f --prefix="$files/"
git -C "$files" init -q
git -C "$files" add -A -f
done_ok=1
printf '%s\n' "$tree"
