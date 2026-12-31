# shellcheck shell=bash
# shellcheck disable=SC2034,SC2140 # names cross files; strings join lines
# The command deliver of gh bot-flow. Loaded after common.sh.

deliver_usage() {
  cat <<'TEXT'
Hand the checked work of a branch to the project, as a draft pull request.

Run by a person or by the agent, it starts the workflow
bot-flow-deliver.yml of the fork for BRANCH, as a push to a branch of its
list does. That workflow runs the checks first, and only when they pass it
runs this command again with --commit, which does the delivery: it puts
the head of BRANCH on the branch deliver/BRANCH of the fork, and the pull
request comes from there, as a draft. A pull request of that branch that
waits takes the new work, and becomes a draft again. It asks no one for a
review: the owner marks the pull request ready. It stops when the pull
request has a conflict.

With --dry-run it only says whether there is something to deliver, and
changes nothing: the workflow of the fork asks it before its checks. It
ends with 0 when there is, and with 10 when there is not: the branch is
gone, the push is no longer its head (--commit), the return of bot-flow
wrote its head (refs/bot-flow-return/BRANCH of the fork) and no one
started the run by hand, or main has it all.

USAGE
  gh bot-flow deliver BRANCH [-R OWNER/REPO]
  gh bot-flow deliver BRANCH --commit SHA [--to BASE] [--event NAME]
    [--dry-run] [-R OWNER/REPO]

For example: gh bot-flow deliver dev

FLAGS
  --commit SHA            The workflow's step after its checks: deliver
                          SHA while it is the head
  --to BASE               With --commit: the target of the pull request;
                          default: the main branch
  --event NAME            The event of the run; all but workflow_dispatch
                          (by hand) stop at the return
  --dry-run               Only say whether there is something to deliver
                          (0: yes, 10: no)
  -R, --repo OWNER/REPO   The project; without it, that of the current
                          folder
TEXT
}

# branch_name NAME: stops unless this command takes NAME as a branch.
# The name goes into addresses and into deliver/NAME.
branch_name() {
  [[ $1 =~ ^[A-Za-z0-9_][A-Za-z0-9._/-]*$ && $1 != *..* && $1 != *//* &&
    $1 != */ && $1 != *.lock && $1 != *. && $1 != */.* ]] ||
    die "$(one_line "$1") is not a name of a branch that this command takes." \
      "A name has letters, digits, dots, dashes, underscores and slashes."
}

# branch_head NAME: puts in GOT the head of the branch NAME of the fork,
# or nothing when there is none.
branch_head() {
  ask "repos/$FORK/git/matching-refs/heads/$1" \
    --jq ".[] | select(.ref == \"refs/heads/$1\") | .object.sha" ||
    die "could not read the branch $1 of $FORK." "$WHY"
}

# deliver_pulls: looks for the open pull request of the delivery branch.
# Sets NUMBER, NODE, URL, DRAFT and OLD_HEAD; NUMBER is empty if none.
deliver_pulls() {
  local label number draft head node url base
  NUMBER='' NODE='' URL='' DRAFT='' OLD_HEAD=''
  ask --paginate "repos/$REPO/pulls?state=open&per_page=100" \
    --jq '.[] | "\(.head.label) \(.number) \(.draft) \(.head.sha) "
      + "\(.node_id) \(.html_url) \(.base.ref)"' ||
    die "could not read the pull requests of $REPO." "$WHY"
  while read -r label number draft head node url base; do
    [ "$label" = "$ME:$PR_BRANCH" ] || continue
    [ "$base" = "$DEFAULT" ] ||
      die "#$number comes from $PR_BRANCH and goes into $base,"\
" not into $DEFAULT." "Close it: $url"
    NUMBER=$number NODE=$node URL=$url DRAFT=$draft OLD_HEAD=$head
  done <<<"$GOT"
}

# still: the last line of a stop that leaves the pull request open.
still() {
  if [ "$DRAFT" = true ]; then
    printf '%s' "The pull request stays a draft: $URL"
  elif [ "$NO_DRAFTS" = 1 ]; then
    printf '%s' "This plan of GitHub has no drafts, "\
"so the pull request stays open: $URL"
  else
    printf '%s' "The pull request stays ready: $URL"
  fi
}

# no_conflict: reads the pull request until GitHub has looked for a
# conflict with SHA as its head, and stops when it found one. Right after
# a move, GitHub can still answer for the old head.
no_conflict() {
  local try head mergeable
  for try in 1 2 3 4 5 6; do
    ask "repos/$REPO/pulls/$NUMBER" --jq '"\(.head.sha) \(.mergeable)"' ||
      die "could not read #$NUMBER." "$WHY" "Run this again: $URL"
    read -r head mergeable <<<"$GOT"
    [ "$head" = "$SHA" ] || mergeable=null
    case $mergeable in
      false)
        die "#$NUMBER has a conflict with $DEFAULT." \
          "Take $DEFAULT into $WORK_BRANCH, solve the conflict, and push:"\
" git pull --no-rebase https://github.com/$REPO.git $DEFAULT" \
          "$(still)"
        ;;
      true) return 0 ;;
    esac
    [ "$try" = 6 ] || sleep "${BOT_FLOW_WAIT:-$LOOK_SECONDS}"
  done
  say "  NOTE: GitHub has not looked for a conflict yet." \
    "The pull request shows it when it has."
}

deliver() {
  local branch parent head commits ahead
  cmd_args deliver "$@"
  branch=${WORDS[0]:-}
  [ -n "$branch" ] ||
    die "tell which branch to deliver." "For example: gh bot-flow deliver dev"
  [ ${#WORDS[@]} = 1 ] || die "only one branch at a time."
  branch_name "$branch"
  case $branch in
    deliver/*)
      die "$branch is a delivery branch." \
        "Give the work branch, without deliver/."
      ;;
  esac
  if [ -n "$TO_ARG" ]; then
    [ -n "$COMMIT_ARG" ] ||
      die "--to goes only with --commit,"\
" which the workflow of the fork gives." \
        "Start the workflow, which runs the checks first:"\
" gh bot-flow deliver $branch"
    branch_name "$TO_ARG"
    case $TO_ARG in
      deliver/*)
        die "$TO_ARG is a delivery branch." \
          "Give the branch that the work goes into."
        ;;
    esac
  fi
  if [ -n "$COMMIT_ARG" ]; then
    [[ $(lower "$COMMIT_ARG") =~ ^[0-9a-f]{7,40}$ ]] ||
      die "$(one_line "$COMMIT_ARG") is not a commit." \
        "Give 7 to 40 characters of its sha."
  fi
  [ -z "$EVENT_ARG" ] || [[ $EVENT_ARG =~ ^[a-z_]+$ ]] ||
    die "$(one_line "$EVENT_ARG") is not the name of an event." \
      "For example: --event push"
  NO_DRAFTS=0
  cmd_start deliver
  [ "$branch" != "$DEFAULT" ] ||
    die "$branch is the main branch of $REPO." \
      "Deliver a work branch: gh bot-flow deliver dev"
  # From here on, DEFAULT is the branch that the pull request goes into.
  DEFAULT=${TO_ARG:-$DEFAULT}
  [ "$branch" != "$DEFAULT" ] || die "$branch cannot go into itself."
  PR_BRANCH=deliver/$branch WORK_BRANCH=$branch

  FORK=$ME/${REPO#*/}
  if ! ask "repos/$FORK" --jq '"\(.parent.full_name // "-") \(.node_id)"'; then
    not_there || die "could not read $FORK." "$WHY"
    GOT='- -'
  fi
  read -r parent FORK_ID <<<"$GOT"
  [ "$parent" = "$REPO" ] || die "$ME has no fork of $REPO."
  # git keeps a branch in a file: a branch named deliver leaves no place
  # for the folder deliver/.
  branch_head deliver
  [ -z "$GOT" ] ||
    die "$FORK has a branch named deliver, so it cannot have deliver/$branch." \
      "Give it another name:"\
" git push origin deliver:NEW-NAME && git push origin --delete deliver"
  branch_head "$branch"
  head=$GOT
  if [ -z "$head" ]; then
    if [ "$DRY_RUN" = 1 ]; then
      say "$FORK has no branch $branch, so there is nothing to deliver."
      exit 10
    fi
    die "$FORK has no branch $branch." "Push it first: git push origin $branch"
  fi
  # By hand: the workflow of the fork runs the checks, then it delivers.
  if [ -z "$COMMIT_ARG" ] && [ "$DRY_RUN" = 0 ]; then
    if ! gh workflow run bot-flow-deliver.yml --ref "$branch" -R "$FORK" \
      >/dev/null 2>"$TEMP/error"; then
      die "could not start the workflow bot-flow-deliver.yml of $FORK"\
" for $branch." "$(one_line "$(cat "$TEMP/error")")"
    fi
    ok "the workflow bot-flow-deliver.yml of $FORK runs for $branch:" \
      "the checks first, then the delivery"
    say "  https://github.com/$FORK/actions/workflows/bot-flow-deliver.yml"
    return 0
  fi
  # A newer push has its own run, after its own checks.
  if [ -n "$COMMIT_ARG" ] && [[ $head != "$(lower "$COMMIT_ARG")"* ]]; then
    say "$branch is at ${head:0:7} now, not at $(one_line "$COMMIT_ARG")." \
      "The run of the newer push delivers it."
    [ "$DRY_RUN" = 0 ] || exit 10
    return 0
  fi
  SHA=$head SHORT=${head:0:7}
  # The head that the return of bot-flow wrote is no work of the agent:
  # its push delivers nothing. The agent's next push delivers, or a run
  # that someone started (workflow_dispatch), which also runs the checks.
  if [ "$DRY_RUN" = 1 ] && [ "$EVENT_ARG" != workflow_dispatch ]; then
    ask "repos/$FORK/git/matching-refs/bot-flow-return/$branch" \
      --jq ".[] | select(.ref == \"refs/bot-flow-return/$branch\")
        | .object.sha" ||
      die "could not read the mark of the return in $FORK." "$WHY"
    if [ "$GOT" = "$SHA" ]; then
      say "the return of bot-flow wrote $branch at $SHORT," \
        "so there is nothing to deliver." \
        "The next push of the agent delivers, or:" \
        "gh bot-flow deliver $branch"
      exit 10
    fi
  fi

  read_commits "$SHA" ||
    die "could not compare $SHORT with $DEFAULT of $REPO." "$WHY"
  commits=$GOT
  read -r _ _ ahead <<<"$commits"
  if [ "$ahead" = 0 ]; then
    say "$branch has nothing that $DEFAULT lacks," \
      "so there is nothing to deliver."
    [ "$DRY_RUN" = 0 ] || exit 10
    return 0
  fi
  if [ "$DRY_RUN" = 1 ]; then
    say "$branch has something to deliver."
    return 0
  fi
  deliver_pulls
  # The same commit again: the pull request stays as it is, also when
  # the owner marked it ready.
  if [ -z "$NUMBER" ] || [ "$OLD_HEAD" != "$SHA" ]; then
    move_branch
    make_texts "$commits"
    if [ -z "$NUMBER" ]; then
      open_pull
    elif [ "$MOVED" = 1 ]; then
      follow_pull
    fi
  fi
  no_conflict
  if [ "$DRAFT" = true ]; then
    ok "#$NUMBER is open as a draft"
  else
    ok "#$NUMBER is open"
  fi
  say "  $URL"
}
