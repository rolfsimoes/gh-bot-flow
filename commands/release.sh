# shellcheck shell=bash
# The command release of gh bot-flow. Loaded after common.sh.

release_usage() {
  cat <<'TEXT'
Show the public files of a version before its tag.

The agent runs it when the owner asks for a release, before it gives the
tag command. It writes the files that the mirror will publish in a new
folder, for the last checks, and prints the commands for the owner. It
changes nothing on GitHub. It refuses when the mirror.yml of the project
calls another version of bot-flow than this extension, and says which one
to update.

USAGE
  gh bot-flow release vX.Y.Z [FOLDER] [-R OWNER/REPO]

FOLDER must not exist. Without it, the folder is REPO-vX.Y.Z, in the
current one.

FLAGS
  -R, --repo OWNER/REPO   The project; without it, that of the current
                          folder
TEXT
}

# higher TAG OTHER: true when the version TAG is higher than OTHER.
# The numbers have no zero in front, so the longer one is the higher one.
higher() {
  local a b i
  IFS=. read -r -a a <<<"${1#v}"
  IFS=. read -r -a b <<<"${2#v}"
  for i in 0 1 2; do
    [ "${a[$i]}" != "${b[$i]}" ] || continue
    if [ ${#a[$i]} != ${#b[$i]} ]; then
      [ ${#a[$i]} -gt ${#b[$i]} ]
    else
      [[ ${a[$i]} > ${b[$i]} ]]
    fi
    return
  done
  return 1
}

# same_version: the project publishes with mirror.yml. The list of the
# files that the mirror leaves out is that of the version it calls, so
# this extension must be of that version. A mirror.yml that calls no
# version of mirror-tree (the copy in gh-bot-flow itself) uses the list
# of this tree.
same_version() {
  local mine pinned
  if ! ask "repos/$REPO/contents/.github/workflows/mirror.yml?ref=$DEFAULT" \
    -H 'Accept: application/vnd.github.raw'; then
    not_there ||
      die "could not read .github/workflows/mirror.yml of $REPO." "$WHY"
    die "$REPO has no mirror." "To set it up: gh bot-flow mirror $REPO"
  fi
  pinned=$(sed -n '/^[[:space:]]*#/d;
    s#.*rolfsimoes/gh-bot-flow/mirror-tree@\(v[0-9][0-9.]*\).*#\1#p' \
    <<<"$GOT" | sort -u)
  [[ $pinned != *$'\n'* ]] ||
    die "the mirror.yml of $REPO calls mirror-tree at more than one version:" \
      "$(tr '\n' ' ' <<<"$pinned")" "Use one version in every line."
  mine=v$(cat "$HERE/VERSION") ||
    die "the file VERSION is missing next to gh-bot-flow."
  [ -n "$pinned" ] && [ "$pinned" != "$mine" ] || return 0
  if higher "$pinned" "$mine"; then
    die "$REPO publishes with bot-flow $pinned, and this extension is $mine." \
      "Update the extension: gh extension upgrade bot-flow"
  fi
  die "$REPO publishes with bot-flow $pinned, and this extension is $mine." \
    "The project takes $mine first, in a pull request."
}

release() {
  local tag folder other highest='' place
  cmd_args release "$@"
  tag=${WORDS[0]:-}
  [ -n "$tag" ] ||
    die "tell which version." "For example: gh bot-flow release v1.2.0"
  [ ${#WORDS[@]} -le 2 ] || die "only one version and one folder at a time."
  [[ $tag =~ $VERSION_FORM ]] ||
    die "$(clean <<<"$tag") is not of the form vMAJOR.MINOR.PATCH."
  cmd_start release

  ask --paginate "repos/$REPO/git/matching-refs/tags/v?per_page=100" \
    --jq '.[].ref | ltrimstr("refs/tags/")' ||
    die "could not read the tags of $REPO." "$WHY"
  while IFS= read -r other; do
    [ "$other" != "$tag" ] || die "the tag $tag exists already in $REPO."
    [[ $other =~ $VERSION_FORM ]] || continue
    if [ -z "$highest" ] || higher "$other" "$highest"; then highest=$other; fi
  done <<<"$GOT"
  if [ -n "$highest" ] && higher "$highest" "$tag"; then
    die "$tag is lower than the last release, $highest."
  fi
  same_version

  folder=${WORDS[1]:-}
  folder=${folder:-${REPO#*/}-$tag}
  case $folder in /*) place=$folder ;; *) place=$PWD/$folder ;; esac
  if [ -e "$place" ] || [ -L "$place" ]; then
    die "$(one_line "$folder") exists already."
  fi
  # git must work in the temporary repository, also when a hook of
  # another one runs this.
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
  WORK=$TEMP/repo
  git init -q "$WORK" || die "could not make a temporary repository."
  quiet_git fetch -q --no-tags --depth=1 "https://github.com/$REPO.git" \
    "+refs/heads/$DEFAULT:refs/project" ||
    die "could not download $REPO."
  # The script removes the folder when it fails half way.
  (cd "$WORK" &&
    bash "$HERE/mirror-tree/public-files.sh" refs/project "$TEMP/dropped" \
      "$place") >/dev/null ||
    die "could not write the public files in $(one_line "$folder")."

  ok "the public files of $tag are in $(one_line "$folder")"
  say "Run there what .github/workflows/check.yml runs, with the tag $tag." \
    "When all of it passes, give the owner these commands:"
  say "  git switch $DEFAULT && git pull --ff-only && git tag $tag" \
    "&& git push origin $tag"
}
