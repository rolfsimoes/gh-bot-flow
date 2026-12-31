# shellcheck shell=bash
# shellcheck disable=SC2140 # a string is joined from lines on purpose
# The commands follow and clean of gh bot-flow: the return of the work to
# the fork after the owner accepted a pull request. The action sync-fork
# runs both on each push to the main branch of the project. They ask no
# question and can run again.
#
# FORK_TOKEN, when set, is the fork owner's token for the calls that
# write to the fork. GH_TOKEN, or the account in gh, reads the project.
#
# follow moves a branch of the fork to a commit of the project, never
# forced. clean moves or deletes each work branch whose delivery was
# merged, and deliver/K itself. A branch moves only when it is still at
# the commit that was read, so a push made meanwhile is never lost. With
# a doubt, the branch stays and a warning gives the fix by hand.
# Details: docs/reference.md.

ZERO_SHA=0000000000000000000000000000000000000000

follow_usage() {
  cat <<'TEXT'
Make the fork follow the project.

The action sync-fork runs it after each push to the main branch of the
project, and a person can run it too. It moves the main branch of the
fork to the commit of the project, never forced.

USAGE
  gh bot-flow follow [-R OWNER/REPO] [--sha SHA] [--main NAME]
    [--branch NAME]

FLAGS
  --sha SHA               The commit of the project; without it, the head
                          of its main branch
  --main NAME             The main branch of the project; without it,
                          GitHub tells it
  --branch NAME           The branch of the fork to move; without it, the
                          main branch
  -R, --repo OWNER/REPO   The project; without it, that of the current
                          folder
TEXT
}

clean_usage() {
  cat <<'TEXT'
Clean the work branches of the fork after a pull request was accepted.

The action sync-fork runs it after each push to the main branch of the
project, and a person can run it too. For each pull request of the fork
owner that was merged from deliver/NAME, the work branch NAME is rebased
onto the main branch and keeps only the commits that are not accepted, so
the agent goes on working there. When none is left, a kept branch stays,
equal to the main branch, and another one is deleted. Then deliver/NAME
is deleted.

USAGE
  gh bot-flow clean [-R OWNER/REPO] [--sha SHA] [--main NAME]
    [--keep "BRANCH..."]

FLAGS
  --sha SHA               The commit of the project; without it, the head
                          of its main branch
  --main NAME             The main branch of the project; without it,
                          GitHub tells it
  --keep "BRANCH..."      The work branches that stay when nothing of them
                          is left (default: dev)
  -R, --repo OWNER/REPO   The project; without it, that of the current
                          folder
TEXT
}

# back_args COMMAND [ARG...]: reads the arguments.
# Sets UPSTREAM, SHA, DEFAULT_BRANCH, BRANCH and KEEP.
back_args() {
  local command=$1 info fork parent main pmain
  shift
  UPSTREAM='' SHA='' DEFAULT_BRANCH='' BRANCH='' KEEP=dev
  while [ $# -gt 0 ]; do
    case $1 in
      -h | --help) "${command}_usage"; exit 0 ;;
      -R | --repo | --sha | --main | --branch | --keep)
        case "$command $1" in
          "clean --branch" | "follow --keep")
            die "unknown flag $1." "See: gh bot-flow $command --help"
            ;;
        esac
        [ $# -gt 1 ] ||
          die "$1 needs a value." "See: gh bot-flow $command --help"
        case $1 in
          -R | --repo) UPSTREAM=$2 ;;
          --sha) SHA=$2 ;;
          --main) DEFAULT_BRANCH=$2 ;;
          --branch) BRANCH=$2 ;;
          --keep) KEEP=$2 ;;
        esac
        shift
        ;;
      *) die "unknown flag $(printf '%s' "$1" | tr '\n\r\t' '   ' | clean)." \
        "See: gh bot-flow $command --help" ;;
    esac
    shift
  done
  if [ -n "$SHA" ]; then
    [[ $SHA =~ ^[0-9a-f]{40}$ ]] ||
      die "$(printf '%s' "$SHA" | clean) is not the sha of a commit." \
        "Give all 40 characters."
  fi
  local name
  for name in $KEEP; do
    back_name "$name"
    case $name in
      deliver/*) die "$name is a delivery branch." "Keep a work branch." ;;
    esac
  done
  [ -z "$DEFAULT_BRANCH" ] || back_name "$DEFAULT_BRANCH"
  [ -z "$BRANCH" ] || back_name "$BRANCH"
  if [ -z "$UPSTREAM" ]; then
    UPSTREAM=$(gh repo view --json nameWithOwner \
      --jq .nameWithOwner 2>/dev/null) ||
      die "this folder is not a GitHub repository." \
        "Give its name with -R: gh bot-flow $command -R OWNER/REPO"
  fi
  [[ $UPSTREAM =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*/[A-Za-z0-9._-]+$ ]] ||
    die "$(printf '%s' "$UPSTREAM" | clean) is not the name of a repository." \
      "For example: -R my-org/my-app"
  if [ -z "$DEFAULT_BRANCH" ]; then
    # A fork stands for its project.
    info=$(gh api "repos/$UPSTREAM" \
      --jq '"\(.fork) \(.parent.full_name // "-") \(.default_branch) "
        + "\(.parent.default_branch // "-")"') ||
      die "cannot read $UPSTREAM."
    read -r fork parent main pmain <<<"$info"
    if [ "$fork" = true ]; then
      UPSTREAM=$parent DEFAULT_BRANCH=$pmain
    else
      DEFAULT_BRANCH=$main
    fi
  fi
  if [ -z "$SHA" ]; then
    SHA=$(gh api "repos/$UPSTREAM/git/ref/heads/$DEFAULT_BRANCH" \
      --jq .object.sha) ||
      die "cannot read $DEFAULT_BRANCH of $UPSTREAM."
  fi
  BRANCH=${BRANCH:-$DEFAULT_BRANCH}
}

# back_name NAME: stops unless this command takes NAME as a branch.
back_name() {
  [[ $1 =~ ^[A-Za-z0-9_][A-Za-z0-9._/-]*$ && $1 != *..* && $1 != *//* &&
    $1 != */ && $1 != *.lock && $1 != *. && $1 != */.* ]] ||
    die "$(printf '%s' "$1" | tr '\n\r\t' '   ' | clean)"\
" is not a name of a branch that this command takes." \
      "A name has letters, digits, dots, dashes, underscores and slashes."
}

# fork_api ARGS: gh api with the fork token when there is one.
# The calls to the project keep GH_TOKEN.
fork_api() {
  if [ -n "${FORK_TOKEN:-}" ]; then
    GH_TOKEN=$FORK_TOKEN gh api "$@"
  else
    gh api "$@"
  fi
}
# fork_git ARGS: git with the fork token, for the calls that reach GitHub.
fork_git() {
  if [ -n "${FORK_TOKEN:-}" ]; then
    GH_TOKEN=$FORK_TOKEN git "$@"
  else
    git "$@"
  fi
}
# job_error TEXT: ends the run with an error.
job_error() { echo "::error::$1"; exit 1; }

# back_start: the fork, as owner/name, from the account of the fork token.
back_start() {
  owner=$(fork_api user --jq .login) ||
    job_error "Could not read the account of the fork token."
  fork="$owner/${UPSTREAM#*/}"
}

# move_branch NAME: points the fork branch to SHA, never forced.
# Right after a push the fork may not see the new commit yet ("Object
# does not exist"); then it tries again for up to a minute.
move_branch() {
  local err
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
    if err=$(fork_api -X PATCH "repos/$fork/git/refs/heads/$1" \
      -f "sha=$SHA" -F force=false --silent 2>&1); then
      return 0
    fi
    [[ $err == *"Object does not exist"* ]] || break
    sleep 5
  done
  [[ $err != *"not a fast forward"* ]] || return 2
  echo "$err" >&2
  return 1
}

# branch_sha NAME: the sha of the fork branch, or nothing.
# A failed lookup stops the run.
branch_sha() {
  fork_api "repos/$fork/git/matching-refs/heads/$1" \
    --jq ".[] | select(.ref == \"refs/heads/$1\") | .object.sha"
}

# The mark of the return, refs/bot-flow-return/K of the fork, names the
# head that the return wrote on K: deliver --dry-run delivers nothing
# for it. The rebase pushes it with K, in one atomic push.
# unmark K: deletes the mark, only from the value that was read.
# A failure is only a warning: the mark names a head K no longer has.
unmark() {
  local old id
  if old=$(fork_api "repos/$fork/git/matching-refs/bot-flow-return/$1" \
    --jq ".[] | select(.ref == \"refs/bot-flow-return/$1\") | .object.sha") &&
    id=$(fork_api "repos/$fork" --jq .node_id); then
    [ -n "$old" ] || return 0
    fork_api graphql -f "query=$REFS_QUERY" -f "id=$id" \
      -f "name=refs/bot-flow-return/$1" -f "before=$old" \
      -f "after=$ZERO_SHA" --silent && return 0
  fi
  echo "::warning::Could not delete the mark of $1 of $fork. It stays."
}

# kept NAME: true when NAME is a kept branch.
kept() {
  local k
  for k in $KEEP; do [ "$k" != "$1" ] || return 0; done
  return 1
}

follow_command() {
  local sha_now rc
  back_args follow "$@"
  back_start
  sha_now=$(branch_sha "$BRANCH")
  if [ -z "$sha_now" ]; then
    echo "the fork has no branch $BRANCH; nothing to sync."
    return 0
  fi
  rc=0
  move_branch "$BRANCH" || rc=$?
  if [ "$rc" = 2 ]; then
    job_error "$fork $BRANCH has commits of its own. Nothing was forced."
  elif [ "$rc" != 0 ]; then
    job_error "Could not update $fork $BRANCH."
  fi
  echo "Synced $BRANCH of $fork."
}

# drop_at NAME SHA NUMBER: deletes the branch NAME of the fork, only when
# it is at SHA, the head of the merged pull request NUMBER.
# Any doubt leaves the branch, with a warning.
drop_at() {
  local now
  if ! now=$(branch_sha "$1"); then
    echo "::warning::Could not read $1 of $fork. It stays."
    return 0
  fi
  [ -n "$now" ] || return 0
  if [ "$now" != "$2" ]; then
    echo "::warning::$1 of $fork has commits after its merged pull request" \
      "#$3. It stays."
    return 0
  fi
  if fork_api graphql -f "query=$REFS_QUERY" -f "id=$FORK_ID" \
    -f "name=refs/heads/$1" -f "before=$2" -f "after=$ZERO_SHA" --silent; then
    echo "Deleted $1 of $fork."
  else
    echo "::warning::Could not delete $1 of $fork. It stays."
  fi
}

# read_delivered: sets DELIVERED, the lines "BRANCH HEAD NUMBER" of the
# merged pull requests of the fork owner from deliver/NAME, newest first.
# Empty when the list cannot be read, with a warning: then no work branch
# off the keep list and no delivery branch changes.
read_delivered() {
  local q
  q="state=closed&base=$DEFAULT_BRANCH&sort=updated&direction=desc"
  q="$q&per_page=100"
  if ! DELIVERED=$(gh api "repos/$UPSTREAM/pulls?$q" \
    --jq ".[] | select(.merged_at != null)
    | select(.head.label // \"\" | startswith(\"$owner:deliver/\"))
    | \"\(.head.ref) \(.head.sha) \(.number)\""); then
    echo "::warning::Could not read the merged pull requests of" \
      "$UPSTREAM. Delivery branches stay."
    DELIVERED=''
  fi
}

# delivered_works: the work branches of DELIVERED (deliver/NAME gives
# NAME), each once, newest first.
delivered_works() {
  local name sha number work seen=" "
  while read -r name sha number; do
    case $name in deliver/*) work=${name#deliver/} ;; *) continue ;; esac
    [[ $work =~ ^[A-Za-z0-9_][A-Za-z0-9._/-]*$ && $work != *..* ]] || continue
    [[ $seen != *" $work "* ]] || continue
    seen="$seen$work "
    echo "$work"
  done <<<"$DELIVERED"
}

# drop_delivered: after a pull request of the fork owner from
# deliver/NAME was merged, deliver/NAME goes away; the work branch NAME
# was cleaned before. Only when it is still at the merged head, and only
# for the newest such pull request of that name.
drop_delivered() {
  local name sha number seen=" "
  [ -n "$DELIVERED" ] || return 0
  if ! FORK_ID=$(fork_api "repos/$fork" --jq .node_id); then
    echo "::warning::Could not read $fork. Delivery branches stay."
    return 0
  fi
  while read -r name sha number; do
    [[ $name =~ ^deliver/[A-Za-z0-9_][A-Za-z0-9._/-]*$ &&
      $name != *..* ]] || continue
    [[ $seen != *" $name "* ]] || continue
    seen="$seen$name "
    drop_at "$name" "$sha" "$number"
  done <<<"$DELIVERED"
}

# shellcheck disable=SC2016 # variables of GraphQL
REFS_QUERY='mutation($id:ID!,$name:GitRefname!,$before:GitObjectID!,'\
'$after:GitObjectID!){updateRefs(input:{repositoryId:$id,refUpdates:'\
'[{name:$name,beforeOid:$before,afterOid:$after,force:true}]})'\
'{clientMutationId}}'

# clean_work K: cleans the work branch K after its delivery was accepted:
# K keeps only the commits that were not accepted, rebased onto main.
# When none is left, a kept branch goes to main and another one is
# deleted. It runs in a subshell of its own: an exit ends only this
# branch.
clean_work() {
  # work is not local: the trap of the subshell reads it after the end.
  local K=$1 id err dev_now dev_sha open merged q rc main old_mark
  local fork_url accepted fetched shared new count newer moved
  # reset_dev COMMIT: nothing of K is left. A kept K goes to COMMIT by
  # force; another K is deleted. The update names the commit that was
  # read: GitHub changes K only when K is still there, so a push made
  # meanwhile is kept.
  reset_dev() {
    local after=$1
    kept "$K" || after=$ZERO_SHA
    id=$(fork_api "repos/$fork" --jq .node_id) ||
      job_error "Could not read $fork."
    if ! err=$(fork_api graphql -f "query=$REFS_QUERY" -f "id=$id" \
      -f "name=refs/heads/$K" -f "before=$dev_sha" -f "after=$after" \
      --silent 2>&1); then
      # The text of the API does not say why, so K is read again.
      # A failed read is an error too. When K is at COMMIT, the update
      # was made and only its answer was lost.
      dev_now=$(branch_sha "$K") || dev_now=$dev_sha
      if [ "$dev_now" = "$dev_sha" ]; then
        echo "$err" >&2
        job_error "Could not update $fork $K."
      elif [ "$dev_now" != "${after#"$ZERO_SHA"}" ]; then
        echo "$K moved; left as is."
        echo "$moved"
        return 0
      fi
    fi
    if kept "$K"; then
      echo "$K reset to $DEFAULT_BRANCH ($1)."
    else
      echo "Deleted $K of $fork."
    fi
    # A mark of an earlier rebase names a head that K no longer has.
    unmark "$K"
  }
  moved="::warning::$K moved meanwhile and still holds accepted commits."
  moved="$moved Run this job again."

  # Read once: the checks, the replay and the guard of each update use it.
  dev_sha=$(branch_sha "$K") || job_error "Could not read $K of $fork."
  [ -n "$dev_sha" ] || exit 0
  if [ "$dev_sha" = "$SHA" ]; then
    if kept "$K"; then
      echo "$K is already at $DEFAULT_BRANCH ($SHA)."
    else
      reset_dev "$SHA"
    fi
    exit 0
  fi
  # An open pull request from deliver/K, a new delivery, goes on with K
  # as it is.
  open=$(gh api "repos/$UPSTREAM/pulls?state=open&head=$owner:deliver/$K" \
    --jq length) ||
    job_error "Could not read the open pull requests of $UPSTREAM."
  if [ "$open" != "0" ]; then
    echo "$K has an open pull request; left as is."
    exit 0
  fi
  # The accepted heads, the newest first, as lines
  # "MERGED_AT HEAD SQUASH". Only pull requests into this branch count:
  # what another branch took is not here. One page is enough: the newest
  # head covers the older ones, and K starts again after each merge.
  q="state=closed&head=$owner:deliver/$K&base=$DEFAULT_BRANCH"
  q="$q&sort=updated&direction=desc&per_page=100"
  merged=$(gh api "repos/$UPSTREAM/pulls?$q" \
    --jq '.[] | select(.merged_at != null)
    | "\(.merged_at) \(.head.sha) \(.merge_commit_sha // "none")"') ||
    job_error "Could not read the closed pull requests of $UPSTREAM."
  merged=$(LC_ALL=C sort -r <<<"$merged")
  if grep -Fq " $dev_sha " <<<"$merged"; then
    reset_dev "$SHA"
    exit 0
  fi

  # The API refuses this update when K has commits of its own, so none
  # can be lost. Only a kept branch moves forward; another one is
  # rebased or deleted below.
  rc=2
  ! kept "$K" || { rc=0; move_branch "$K" || rc=$?; }
  if [ "$rc" = 0 ]; then
    echo "$K moved to $DEFAULT_BRANCH ($SHA)."
    exit 0
  fi
  [ "$rc" = 2 ] || job_error "Could not update $fork $K."
  if [ -z "$merged" ]; then
    echo "$K has commits of its own; left as is."
    exit 0
  fi

  # From here git decides, in a repository of this run with a git config
  # of its own: gh writes the credential helper there, and nothing of
  # the machine (hooks, signing, cleanup of messages) changes the result.
  work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/sync-fork.XXXXXX")
  trap 'rm -rf "$work"' EXIT
  export GIT_CONFIG_GLOBAL=$work/gitconfig GIT_CONFIG_NOSYSTEM=1
  git init -q -b work --template= "$work/repo"
  cd "$work/repo" || job_error "Could not enter the repository of the replay."
  git config maintenance.auto false
  # Files are taken as they are in the commits: no change of line ends,
  # no filter.
  mkdir -p .git/info
  echo '* -text !filter !ident !working-tree-encoding' >.git/info/attributes
  # git asks gh for the credential; gh reads the token from GH_TOKEN.
  setup_git() {
    if [ -n "${FORK_TOKEN:-}" ]; then
      GH_TOKEN=$FORK_TOKEN gh auth setup-git
    else
      gh auth setup-git
    fi
  }
  setup_git ||
    job_error "Could not set up the git credential of the fork token."
  fork_url="https://github.com/$fork.git"
  # The branch as it is now, not SHA: a pull request merged after SHA may
  # be in the list above.
  fork_git fetch -q --no-tags "https://github.com/$UPSTREAM.git" \
    "refs/heads/$DEFAULT_BRANCH" ||
    job_error "Could not fetch $DEFAULT_BRANCH of $UPSTREAM."
  main=$(git rev-parse FETCH_HEAD)
  fork_git fetch -q --no-tags "$fork_url" "$dev_sha" ||
    job_error "Could not fetch $K of $fork."
  # The mark of the return, read once: the push below and the commands
  # for a fix by hand move it with K.
  old_mark=$(fork_api "repos/$fork/git/matching-refs/bot-flow-return/$K" \
    --jq ".[] | select(.ref == \"refs/bot-flow-return/$K\") | .object.sha") ||
    job_error "Could not read the mark of $K of $fork."

  # holds HEAD SHA: true when HEAD holds the commit SHA; false too when
  # no one knows SHA.
  holds() { git merge-base --is-ancestor "$2" "$1" 2>/dev/null; }

  # The newest accepted commit that K still holds: the project has the
  # squash of its pull request and not the commit itself, and K did not
  # take the squash by a merge. It is the accepted head, or the last
  # commit that K shares with it: the button "Update branch" of a pull
  # request puts a merge of the project on top of the head, and K does
  # not have that merge. Only the newest head is fetched.
  accepted="" fetched=0
  local sha squash
  while read -r _ sha squash; do
    if ! holds "$main" "$squash" || holds "$dev_sha" "$squash"; then
      continue
    fi
    if [ "$fetched" = 0 ] && ! git cat-file -e "$sha^{commit}" 2>/dev/null; then
      fork_git fetch -q --no-tags "$fork_url" "$sha" 2>/dev/null || true
    fi
    fetched=1
    shared=$(git merge-base "$dev_sha" "$sha" 2>/dev/null) || continue
    if ! holds "$main" "$shared"; then
      accepted=$shared
      break
    fi
  done <<<"$merged"
  if [ -z "$accepted" ]; then
    echo "$K has commits of its own; left as is."
    exit 0
  fi

  # by_hand REASON [COMMANDS]: stops with a warning, and with the
  # commands that fix K in the clone of the agent: those of the replay,
  # if none are given. They are one line, so that a failure stops the
  # rest, and the lease takes only the K that was read here. The fix is
  # work of the return: its push carries the mark, so it delivers
  # nothing.
  by_hand() {
    local lease="--force-with-lease=refs/bot-flow-return/$K:$old_mark"
    local refs="origin $K:refs/heads/$K $K:refs/bot-flow-return/$K"
    local replay="git rebase --onto upstream/$DEFAULT_BRANCH $accepted $K"
    replay="$replay && git push --atomic"
    replay="$replay --force-with-lease=refs/heads/$K:$dev_sha"
    replay="$replay $lease $refs"
    echo "To fix $K by hand, run this line in your clone," \
      "where origin is the fork and upstream is"
    echo "$UPSTREAM:"
    echo "  git fetch origin && git fetch upstream && git switch $K" \
      "&& git merge --ff-only origin/$K && ${2:-$replay}"
    echo "If it stops at a conflict: solve it, finish that step," \
      "then run the last command."
    echo "::warning::$K holds accepted commits, and $1. It was not changed."
    exit 0
  }

  # Replay the commits after the accepted head on the project, and
  # update K. A replay leaves merge commits out, with what was edited
  # only in them: here the project is merged.
  [ "$(git rev-list --count --min-parents=2 "$accepted..$dev_sha")" = 0 ] ||
    by_hand "the new work has a merge commit" \
      "git merge --no-edit upstream/$DEFAULT_BRANCH && git push --atomic"\
" --force-with-lease=refs/bot-flow-return/$K:$old_mark"\
" origin $K:refs/heads/$K $K:refs/bot-flow-return/$K"
  # The committer is the one who makes the new commits: this run.
  # The author stays.
  GIT_COMMITTER_EMAIL="41898282+github-actions[bot]"
  GIT_COMMITTER_EMAIL="$GIT_COMMITTER_EMAIL@users.noreply.github.com"
  export GIT_COMMITTER_NAME="github-actions[bot]" GIT_COMMITTER_EMAIL
  git checkout -q --detach "$dev_sha"
  # The output holds messages of commits, which the runner could take as
  # commands: it is not shown.
  if ! git rebase --empty=drop --onto "$main" "$accepted" \
    >"$work/rebase.log" 2>&1; then
    [ -z "$(git ls-files --unmerged)" ] ||
      by_hand "the new commit $(git rev-parse REBASE_HEAD) has a conflict"\
" with $DEFAULT_BRANCH"
    by_hand "the new ones could not be replayed on $DEFAULT_BRANCH"
  fi
  new=$(git rev-parse HEAD)
  # When the project has the files of the accepted head, the replay must
  # give the files of K.
  if [ "$(git rev-parse "$main^{tree}")" = \
    "$(git rev-parse "$accepted^{tree}")" ] &&
    [ "$(git rev-parse "$new^{tree}")" != \
      "$(git rev-parse "$dev_sha^{tree}")" ]; then
    by_hand "the replay of the new ones gave other files"
  fi
  if [ "$new" = "$main" ]; then
    reset_dev "$main"
    exit 0
  fi
  # The branch and its mark move in one atomic push: the run of the fork
  # that the push starts sees the mark, and delivers nothing for this
  # head. Each moves only from the value that was read.
  if ! fork_git push -q --atomic \
    --force-with-lease="refs/heads/$K:$dev_sha" \
    --force-with-lease="refs/bot-flow-return/$K:$old_mark" "$fork_url" \
    "$new:refs/heads/$K" "$new:refs/bot-flow-return/$K"; then
    # When K is at the new commit, the push was made and only its answer
    # was lost.
    dev_now=$(branch_sha "$K") ||
      job_error "Could not update $fork $K, nor read it again."
    [ "$dev_now" != "$dev_sha" ] || by_hand "the fork refused the update"
    if [ "$dev_now" != "$new" ]; then
      echo "$moved"
      exit 0
    fi
  fi
  count=$(git rev-list --count "$main..$new")
  newer="$count newer ones"
  [ "$count" != 1 ] || newer="newer one"
  echo "$K held accepted commits. Now it holds only the $newer."
  echo "  old $K: $dev_sha"
  echo "  new $K: $new"
  echo "To bring a clone in line (origin is the fork), with the commits" \
    "you did not push kept on top:"
  echo "  git fetch origin && git rebase --onto origin/$K $dev_sha $K"
}

clean_command() {
  local k r works rc=0
  back_args clean "$@"
  back_start
  read_delivered
  works=$KEEP
  for k in $(delivered_works); do kept "$k" || works="$works $k"; done
  # The work branches first: an accepted head that only deliver/K holds,
  # such as the merge of "Update branch", is still there for the replay.
  for k in $works; do
    # A subshell tested by || or if would run with set -e off; this one
    # keeps it, so a failed read stops.
    set +e
    (set -e; clean_work "$k")
    r=$?
    set -e
    [ "$r" = 0 ] || rc=1
  done
  drop_delivered
  return "$rc"
}
