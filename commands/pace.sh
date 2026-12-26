# shellcheck shell=bash
# The commands ready and release of gh bot-flow. gh-bot-flow loads this file, and gives its helpers.
# Both run as the account in gh, ask no question and can run again after a stop. They need bash 3.2 and
# gh, and no jq program: the time and the dates come from gh --jq, since BSD and GNU date differ.

# The seconds between two looks at the checks. BOT_FLOW_WAIT changes it.
LOOK_SECONDS=10
# The seconds that a project has to start its first check, before ready says that there is none.
FIRST_CHECK_SECONDS=120

PR_BRANCH=bot-flow-pr
# The branch of the fork that one run of ready holds, so that two runs never meet.
LOCK_BRANCH=bot-flow-lock
NO_SHA=0000000000000000000000000000000000000000
VERSION_FORM='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'

ready_usage() {
  cat <<'TEXT'
Hand a checked commit to the owner, as a pull request.

The agent runs it, signed in as itself, when someone who did not write the work has read COMMIT and found
nothing that must be fixed. The commit must be in the fork: push it to dev first.

It puts the commit on the branch bot-flow-pr of the fork, opens the pull request as a draft, waits for the
checks, marks it ready and asks for the review. When a pull request waits for the owner, it takes the new
work. After a stop, run the same command again: it goes on from where things are.

For an urgent fix of published work, start a branch hotfix/NAME of the fork from the main branch of the
project, with only the fix, push it, and give its name in the place of COMMIT. Its pull request goes
beside the one that waits.

USAGE
  gh bot-flow ready COMMIT [-R OWNER/REPO]
  gh bot-flow ready hotfix/NAME [-R OWNER/REPO]

For example: gh bot-flow ready $(git rev-parse HEAD)

FLAGS
  -R, --repo OWNER/REPO   The project; without it, that of the current folder

The limits are settings of the project, in .github/bot-flow.toml of its main branch.
TEXT
}

release_usage() {
  cat <<'TEXT'
Show the public files of a version before its tag.

The agent runs it when the owner asks for a release, before it gives the tag command. It writes the files
that the mirror will publish in a new folder, for the last checks, and prints the commands for the owner.
It changes nothing on GitHub. It refuses when the mirror.yml of the project calls another version of
bot-flow than this extension, and says which one to update.

USAGE
  gh bot-flow release vX.Y.Z [FOLDER] [-R OWNER/REPO]

FOLDER must not exist. Without it, the folder is REPO-vX.Y.Z, in the current one.

FLAGS
  -R, --repo OWNER/REPO   The project; without it, that of the current folder
TEXT
}

# ---------- both commands ----------

# one_line TEXT: a text from outside, in one line, without control characters.
one_line() { printf '%s' "$1" | tr '\n\r\t' '   ' | clean; }

# pace_args COMMAND [ARG...]: reads the arguments. Sets WORDS (those that are no flag) and REPO_ARG.
pace_args() {
  local command=$1
  shift
  WORDS=() REPO_ARG=''
  while [ $# -gt 0 ]; do
    case $1 in
      -h | --help) "${command}_usage"; exit 0 ;;
      -R | --repo)
        [ $# -gt 1 ] || die "$1 needs the project." "For example: -R my-org/my-app"
        pace_repo "$2"
        shift
        ;;
      --repo=*) pace_repo "${1#--repo=}" ;;
      -*) die "unknown flag $(one_line "$1")." "See: gh bot-flow $command --help" ;;
      *) WORDS+=("$1") ;;
    esac
    shift
  done
}

pace_repo() {
  [ -z "$REPO_ARG" ] || die "only one repository at a time."
  [[ $1 =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*/[A-Za-z0-9._-]+$ ]] ||
    die "$(one_line "$1") is not the name of a repository." "For example: -R my-org/my-app"
  REPO_ARG=$1
}

# pace_start COMMAND: finds the project, as check does, and makes the temporary folder TEMP. Sets REPO,
# ME and DEFAULT.
pace_start() {
  if [ -z "$REPO_ARG" ]; then
    REPO_ARG=$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null) ||
      die "this folder is not a GitHub repository." "Give its name with -R: gh bot-flow $1 ... -R OWNER/REPO"
  fi
  # As check: no administrator is needed, and a fork stands for its project.
  read_project check "bot-flow works only in an organization." "$REPO_ARG"
  # The name goes in addresses and in the commands for the owner.
  [[ $DEFAULT =~ ^[A-Za-z0-9_][A-Za-z0-9._/-]*$ ]] ||
    die "the name of the main branch of $REPO has characters that this command does not take."
  TEMP=$(mktemp -d)
  trap 'rm -rf "$TEMP"' EXIT
}

# ask ARG...: gh api. Its answer goes to GOT. When it fails, WHY is what gh says, in one line.
ask() {
  WHY=''
  if GOT=$(gh api "$@" 2>"$TEMP/error"); then return 0; fi
  WHY=$(one_line "$(cat "$TEMP/error")")
  return 1
}

# not_there: the call that failed got a 404. Any other failure is not "nothing there".
not_there() { case $WHY in *"HTTP 404"*) return 0 ;; esac; return 1; }

# no_drafts: the call that failed says that the plan has no drafts. The answer may also hold the name of
# the mutation, which has the word too.
no_drafts() {
  local answer
  answer=$(lower "$GOT $WHY")
  answer=${answer//convertpullrequesttodraft/}
  case $answer in *"already exists"*) return 1 ;; *draft*) return 0 ;; esac
  return 1
}

# read_limits WHERE TEXT: takes the settings in the text. WHERE names the file in the message.
read_limits() {
  local line n=0 key value bad
  local blank='^[[:blank:]]*(#.*)?$'
  local form='^[[:blank:]]*([a-z_]+)[[:blank:]]*=[[:blank:]]*([^[:blank:]#]+)[[:blank:]]*(#.*)?$'
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1)) bad=0
    line=${line%$'\r'}
    [[ ! $line =~ $blank ]] || continue
    if [[ $line =~ $form ]]; then
      key=${BASH_REMATCH[1]} value=${BASH_REMATCH[2]}
      case $key in
        needs_checks) case $value in true | false) ;; *) bad=1 ;; esac ;;
        *) if [[ $value =~ ^[0-9]{1,5}$ ]]; then value=$((10#$value)); else bad=1; fi ;;
      esac
      case $key in
        minutes_for_checks) LIMIT_MINUTES=$value ;;
        needs_checks) NEEDS_CHECKS=$value ;;
        seconds_for_late_checks) LATE_SECONDS=$value ;;
        *) bad=1 ;;
      esac
    else
      bad=1
    fi
    [ "$bad" = 0 ] || die "$1, line $n: $(clean <<<"$line")"
  done <<<"$2"
}

# limits: sets LIMIT_MINUTES, NEEDS_CHECKS and LATE_SECONDS: those of
# gh-bot-flow, then those of the main branch of the project, where no work of the fork can change them.
limits() {
  local text
  LIMIT_MINUTES='' NEEDS_CHECKS='' LATE_SECONDS=''
  text=$(cat "$HERE/defaults.toml") || die "the file defaults.toml is missing next to gh-bot-flow."
  read_limits "defaults.toml of gh-bot-flow" "$text"
  [[ -n $LIMIT_MINUTES && -n $NEEDS_CHECKS && -n $LATE_SECONDS ]] ||
    die "the file defaults.toml of gh-bot-flow lacks a setting."
  if ask "repos/$REPO/contents/.github/bot-flow.toml?ref=$DEFAULT" -H 'Accept: application/vnd.github.raw'; then
    read_limits ".github/bot-flow.toml of $REPO" "$GOT"
  else
    not_there || die "could not read .github/bot-flow.toml of $REPO." "$WHY"
  fi
}

# ---------- ready ----------

# lacks N: stops, since the commit lacks N commits of the main branch. They come in by a merge: a rebase
# would change commits of dev that are pushed, and then a plain push is refused.
lacks() {
  local what="$1 commits"
  [ "$1" != 1 ] || what="1 commit"
  die "$SHORT lacks $what of $DEFAULT." \
    "Take them, and have the result checked again: git pull --no-rebase --no-edit https://github.com/$REPO.git $DEFAULT && git push origin $WORK_BRANCH"
}

# read_commits SHA: puts in GOT a line "= BEHIND AHEAD" for each page, and a line "c PARENTS SUBJECT" for
# each commit that the main branch lacks, oldest first.
read_commits() {
  ask --paginate "repos/$REPO/compare/$DEFAULT...$ME:$1?per_page=100" \
    --jq '"= \(.behind_by) \(.ahead_by)",
      (.commits[] | "c \(.parents | length) \(.commit.message | split("\n")[0] // "")")'
}

# make_texts LIST: sets TITLE and TEXT for the commits that read_commits gave. A merge commit (main taken
# into dev) is no work of dev, so it is left out, unless there is nothing else. GitHub takes 256
# characters for a title and 65536 for a text. In LC_ALL=C awk reads bytes: a character starts at each
# byte that does not continue one.
make_texts() {
  local form subjects='' count more=''
  for form in '[01]' '[0-9]*'; do
    [ -n "$subjects" ] || subjects=$(LC_ALL=C sed -n "s/^c $form //p" <<<"$1" |
      LC_ALL=C tr -d '\000-\011\013-\037\177' | LC_ALL=C sed 's/^ *$/(no message)/')
  done
  count=$(grep -c '' <<<"$subjects")
  [ "$count" = 1 ] || more=" (+$((count - 1)) more)"
  TITLE=$(tail -n 1 <<<"$subjects" | LC_ALL=C awk -v max=$((256 - ${#more})) '
    {
      n = 0
      for (i = 1; i <= length($0); i++) {
        c = substr($0, i, 1)
        if (c < "\200" || c > "\277") { n++; if (n == max - 2) cut = i - 1 }
      }
      if (n > max) print substr($0, 1, cut) "..."; else print
    }')$more
  TEXT=$(LC_ALL=C awk '
    { size += length($0) + 3 }
    size <= 60000 { print "- " $0; next }
    !cut { print "- ..."; cut = 1 }' <<<"$subjects")
}

# make_draft: the pull request becomes a draft. Fails when GitHub refuses. On a plan without drafts it
# stays as it is, and that is no failure.
make_draft() {
  # shellcheck disable=SC2016 # a variable of GraphQL
  if ask graphql -f 'query=mutation($id:ID!){convertPullRequestToDraft(input:{pullRequestId:$id}){clientMutationId}}' \
    -f "id=$NODE" --silent; then
    DRAFT=true
    return 0
  fi
  no_drafts || return 1
  NO_DRAFTS=1
}

# changed: the pull request is not what was read. Ends the command.
changed() { die "#$NUMBER changed just now." "Run this again."; }

# find_pulls: looks for the open pull request. Sets NUMBER, NODE, URL, DRAFT and OLD_HEAD; NUMBER is empty
# when there is none. One from dev stops the command.
find_pulls() {
  local label number draft head node url
  NUMBER='' NODE='' URL='' DRAFT='' OLD_HEAD=''
  ask --paginate "repos/$REPO/pulls?state=open&base=$DEFAULT&per_page=100" \
    --jq '.[] | "\(.head.label) \(.number) \(.draft) \(.head.sha) \(.node_id) \(.html_url)"' ||
    die "could not read the pull requests of $REPO." "$WHY"
  while read -r label number draft head node url; do
    case $label in
      "$ME:dev")
        die "the pull request #$number comes from dev, as in versions before 0.27.0." \
          "It has to be accepted or closed first: $url"
        ;;
      "$ME:$PR_BRANCH") NUMBER=$number NODE=$node URL=$url DRAFT=$draft OLD_HEAD=$head ;;
    esac
  done <<<"$GOT"
}

# update_ref NAME BEFORE AFTER: moves the branch NAME of the fork from BEFORE to AFTER (40 zeros: no
# branch). GitHub does it only when the branch is still at BEFORE, so nothing that came meanwhile is lost.
update_ref() {
  # shellcheck disable=SC2016 # variables of GraphQL
  ask graphql -f 'query=mutation($id:ID!,$name:GitRefname!,$before:GitObjectID!,$after:GitObjectID!){updateRefs(input:{repositoryId:$id,refUpdates:[{name:$name,beforeOid:$before,afterOid:$after,force:true}]}){clientMutationId}}' \
    -f "id=$FORK_ID" -f "name=refs/heads/$1" -f "before=$2" -f "after=$3" --silent
}

# take_lock: one run of ready at a time for the fork. The lock is a branch of the fork at a commit made
# now, so its date says when the run began. A lock older than the longest a run can take by the
# settings is left by a run that was stopped, and is taken over; with no limit for the checks it never is.
take_lock() {
  local lock old age since longest
  ask "repos/$FORK/commits/$SHA" --jq .commit.tree.sha || die "could not read the commit $SHORT of $FORK." "$WHY"
  # The message makes the lock of each run its own, also for two runs of one commit in one second.
  ask -X POST "repos/$FORK/git/commits" -f "message=bot-flow ready lock $$ $RANDOM$RANDOM" -f "tree=$GOT" -f "parents[]=$SHA" \
    --jq .sha || die "could not make the lock of ready in $FORK." "$WHY"
  lock=$GOT
  if update_ref "$LOCK_BRANCH" "$NO_SHA" "$lock"; then LOCK_SHA=$lock; return 0; fi
  ask "repos/$FORK/git/matching-refs/heads/$LOCK_BRANCH" \
    --jq ".[] | select(.ref == \"refs/heads/$LOCK_BRANCH\") | .object.sha" ||
    die "could not read the lock of ready in $FORK." "$WHY"
  old=$GOT
  # The lock was made, and only GitHub's answer was lost.
  if [ "$old" = "$lock" ]; then LOCK_SHA=$lock; return 0; fi
  if [ -z "$old" ]; then
    update_ref "$LOCK_BRANCH" "$NO_SHA" "$lock" || die "the lock of ready in $FORK moved just now." "Run this again."
    LOCK_SHA=$lock
    return 0
  fi
  # shellcheck disable=SC2016 # variables of jq
  ask "repos/$FORK/git/commits/$old" \
    --jq '(.committer.date | fromdateiso8601) as $t | "\(now - $t | floor)|\($t | strftime("%Y-%m-%d %H:%M UTC"))"' ||
    die "could not read the lock of ready in $FORK." "$WHY"
  IFS='|' read -r age since <<<"$GOT"
  longest=$((FIRST_CHECK_SECONDS + LIMIT_MINUTES * 60 + LATE_SECONDS + 10 * LOOK_SECONDS))
  if [ "$LIMIT_MINUTES" != 0 ] && [ "$age" -gt "$longest" ] && update_ref "$LOCK_BRANCH" "$old" "$lock"; then
    LOCK_SHA=$lock
    return 0
  fi
  die "another run of ready goes on for $REPO since $since." \
    "When no run goes on, delete its lock: git push origin --delete $LOCK_BRANCH"
}

# free_lock: gives the lock back, only when it is still the one of this run.
free_lock() {
  if [ -n "${LOCK_SHA:-}" ] && ! update_ref "$LOCK_BRANCH" "$LOCK_SHA" "$NO_SHA"; then
    say "  NOTE: could not give back the lock of ready. If no run goes on: git push origin --delete $LOCK_BRANCH" >&2
  fi
  LOCK_SHA=''
}

# expected_checks: the names of the checks that ran on the head of the last merged pull request, which
# the new commit is expected to have too. Sets EXPECTED (a name a line) and EXPECTED_PR.
expected_checks() {
  local head
  EXPECTED='' EXPECTED_PR=''
  ask "repos/$REPO/pulls?state=closed&base=$DEFAULT&sort=updated&direction=desc&per_page=100" \
    --jq '[.[] | select(.merged_at != null)] | max_by(.merged_at) // empty | "\(.number) \(.head.sha)"' ||
    die "could not read the pull requests of $REPO." "$WHY"
  [ -n "$GOT" ] || return 0
  read -r EXPECTED_PR head <<<"$GOT"
  ask --paginate "repos/$REPO/commits/$head/check-runs?per_page=100" --jq '.check_runs[].name | split("\n") | join(" ")' ||
    die "could not read the checks of #$EXPECTED_PR." "$WHY"
  EXPECTED=$GOT
  ask --paginate "repos/$REPO/commits/$head/status?per_page=100" --jq '.statuses[].context | split("\n") | join(" ")' ||
    die "could not read the checks of #$EXPECTED_PR." "$WHY"
  EXPECTED=$(printf '%s\n%s\n' "$EXPECTED" "$GOT" | sed '/^$/d' | LC_ALL=C sort -u)
}

# move_branch: puts the branch of the pull request at SHA. What the pull request had before is read first,
# so a failure to read changes nothing. Sets MOVED, and OLD_TITLE and OLD_TEXT: what this command makes
# for the old commits.
move_branch() {
  local before
  MOVED=0 OLD_TITLE='' OLD_TEXT=''
  ask "repos/$FORK/git/matching-refs/heads/$PR_BRANCH" \
    --jq ".[] | select(.ref == \"refs/heads/$PR_BRANCH\") | .object.sha" ||
    die "could not read the branch $PR_BRANCH of $FORK." "$WHY"
  before=$GOT
  # A commit that someone put on the branch by hand, and that SHA lacks, would leave the branch. This holds
  # for a merge too: "Update branch" of GitHub, or a conflict solved on its page, can carry changes.
  if [ -n "$NUMBER" ] && [ -n "$before" ] && [ "$before" != "$SHA" ]; then
    ask --paginate "repos/$FORK/compare/$SHA...$before?per_page=100" \
      --jq '.commits[].sha[:7]' ||
      die "could not compare $PR_BRANCH of $FORK with $SHORT." "$WHY"
    [ -z "$GOT" ] || die "$PR_BRANCH of $FORK has commits that $SHORT lacks: $(tr '\n' ' ' <<<"$GOT" | sed 's/ $//')." \
      "Take them into $WORK_BRANCH first: git fetch origin $PR_BRANCH && git merge origin/$PR_BRANCH" \
      "If they are old versions of commits that $WORK_BRANCH has now, close #$NUMBER and run this again."
  fi
  if [ -n "$NUMBER" ] && [ -n "$before" ] && [ "$before" != "$SHA" ]; then
    if read_commits "$before"; then
      # Without commits there is no title: nothing was made here.
      if grep -q '^c ' <<<"$GOT"; then
        make_texts "$GOT"
        OLD_TITLE=$TITLE OLD_TEXT=$TEXT
      fi
    else
      not_there || die "could not read the commits of #$NUMBER." "$WHY"
    fi
  fi
  # The owner must not see as ready a commit whose checks did not run.
  if [ "$DRAFT" = false ]; then
    make_draft || die "could not make #$NUMBER a draft, so it was not changed." "$WHY" "Run this again: $URL"
  fi
  [ "$before" != "$SHA" ] || return 0
  # GitHub moves the branch only when it is still where it was read: no push is lost.
  update_ref "$PR_BRANCH" "${before:-$NO_SHA}" "$SHA" ||
    die "$PR_BRANCH of $FORK moved just now, or GitHub refused to move it." "Run this again."
  MOVED=1
}

# open_pull: opens the pull request, as a draft when the plan has them.
open_pull() {
  local args=(-X POST "repos/$REPO/pulls" -f "title=$TITLE" -f "head=$ME:$PR_BRANCH" -f "base=$DEFAULT"
    -f "body=$TEXT" --jq '"\(.number) \(.draft) \(.node_id) \(.html_url)"')
  if ! ask "${args[@]}" -F draft=true; then
    no_drafts || die "could not open the pull request in $REPO." "$WHY" "Run this again."
    NO_DRAFTS=1
    say "  NOTE: this plan of GitHub has no drafts, so the pull request opens ready."
    ask "${args[@]}" || die "could not open the pull request in $REPO." "$WHY" "Run this again."
  fi
  read -r NUMBER DRAFT NODE URL <<<"$GOT"
}

# follow_pull: the branch of an open pull request moved. Its title and its text each follow, only when
# this command made them. They do not change what is accepted, so a refusal is only a note.
follow_pull() {
  local title text args=()
  ask "repos/$REPO/pulls/$NUMBER" --jq '"\(.draft)", (.title // "" | split("\n") | join(" ")), (.body // "")' ||
    die "could not read #$NUMBER." "$WHY" "Run this again."
  # Someone may have marked it ready since it was read.
  DRAFT=$(sed -n 1p <<<"$GOT")
  title=$(sed -n 2p <<<"$GOT" | tr -d '\r')
  text=$(tail -n +3 <<<"$GOT" | tr -d '\r')
  if [ "$DRAFT$NO_DRAFTS" = false0 ]; then
    make_draft || die "could not make #$NUMBER a draft." "$WHY" "Run this again: $URL"
  fi
  if [ -n "$OLD_TITLE" ] && [ "$title" = "$OLD_TITLE" ] && [ "$title" != "$TITLE" ]; then
    args+=(-f "title=$TITLE")
  fi
  if [ -n "$OLD_TEXT" ] && [ "$text" = "$OLD_TEXT" ] && [ "$text" != "$TEXT" ]; then
    args+=(-f "body=$TEXT")
  fi
  [ ${#args[@]} -gt 0 ] || return 0
  ask -X PATCH "repos/$REPO/pulls/$NUMBER" "${args[@]}" --silent ||
    say "  NOTE: could not change the title and the text of #$NUMBER. Read them: $URL"
}

# stays: the last line of a stop that leaves the pull request open.
stays() {
  if [ "$DRAFT" = true ]; then
    printf '%s' "The pull request stays a draft: $URL"
  else
    printf '%s' "This plan of GitHub has no drafts, so the pull request stays open: $URL"
  fi
}

# take_back LINE...: the checks did not pass, so a pull request that is ready becomes a draft. It is read
# first: someone, or another run, may have marked it ready during the wait. When GitHub refuses, it stops
# with the lines, which say what happened, and the refusal.
take_back() {
  local state head
  ask "repos/$REPO/pulls/$NUMBER" --jq '"\(.state) \(.draft) \(.head.sha)"' ||
    die "$@" "could not read #$NUMBER, so look if it is still ready: $URL" "$WHY"
  read -r state DRAFT head <<<"$GOT"
  [ "$state" = open ] || changed
  [ "$DRAFT$NO_DRAFTS" = false0 ] || return 0
  # With another commit, it is the pull request of another run by now.
  [ "$head" = "$SHA" ] || changed
  make_draft ||
    die "$@" "GitHub refused to make the pull request a draft, so it still looks ready: $URL" "$WHY"
}

# wait_checks: waits until the checks of SHA have ended, and stops when one did not pass. A job that needs
# another one, or a check of another app, shows up only some time after the others ended. So the same list,
# all ended, must be there in two looks, and for LATE_SECONDS.
wait_checks() {
  local now start='' rows seen='' ended=0 state result name running failed missing
  [ -n "${EXPECTED_READ:-}" ] || { expected_checks; EXPECTED_READ=1; }
  while :; do
    ask --paginate "repos/$REPO/commits/$SHA/check-runs?per_page=100" \
      --jq '"= \(now | floor)", (.check_runs[]
        | "\(.status) \(.conclusion // "none") \(.name | split("\n") | join(" "))")' ||
      die "could not read the checks of $SHORT." "$WHY" "Run the same command again: $URL"
    now=$(sed -n '1s/^= //p' <<<"$GOT")
    start=${start:-$now}
    rows=$(sed '/^= /d' <<<"$GOT")
    ask --paginate "repos/$REPO/commits/$SHA/status?per_page=100" \
      --jq '.statuses[] | (if .state == "pending" then "pending none" else "completed \(.state)" end)
        + " " + (.context | split("\n") | join(" "))' ||
      die "could not read the checks of $SHORT." "$WHY" "Run the same command again: $URL"
    rows="$rows
$GOT"
    running=0 failed=()
    while read -r state result name; do
      case "$state $result" in
        ' ' | 'completed success' | 'completed neutral' | 'completed skipped') ;;
        completed\ *) failed+=("a check did not pass: $(one_line "$name ($result)")") ;;
        *) running=1 ;;
      esac
    done <<<"$rows"
    if [ -z "${rows//[[:space:]]/}" ]; then
      if [ $((now - start)) -ge "$FIRST_CHECK_SECONDS" ]; then
        if [ "$NEEDS_CHECKS" != true ]; then
          # With no checks of its own, a check of the last merged pull request is still waited for.
          if [ -n "$EXPECTED" ] && ! checks_time_over "$now" "$start"; then
            sleep "${BOT_FLOW_WAIT:-$LOOK_SECONDS}"
            continue
          fi
          while IFS= read -r name; do
            [ -z "$name" ] || say "  NOTE: $(one_line "$name") ran on #$EXPECTED_PR and not on $SHORT."
          done <<<"$EXPECTED"
          return 0
        fi
        take_back "no check ran on $SHORT."
        die "no check ran on $SHORT." "$(stays)" \
          "A project with no checks says so in .github/bot-flow.toml: needs_checks = false"
      fi
    elif [ "$running" = 1 ]; then
      if [ "$LIMIT_MINUTES" != 0 ] && [ $((now - start)) -ge $((LIMIT_MINUTES * 60)) ]; then
        failed=("the checks still run after $LIMIT_MINUTES minutes.")
        take_back "${failed[@]}"
        [ "$DRAFT" = true ] || failed+=("$(stays)")
        die "${failed[@]}" "Run the same command again: $URL"
      fi
    elif [ ${#failed[@]} -gt 0 ]; then
      take_back "${failed[@]}"
      die "${failed[@]}" "$(stays)"
    elif [ "$rows" != "$seen" ]; then
      ended=$now
    else
      # A check that ran on the last merged pull request is waited for, within the time of the checks.
      missing=$(cut -d' ' -f3- <<<"$rows" | LC_ALL=C sort -u | LC_ALL=C comm -13 - <(printf '%s\n' "$EXPECTED" | sed '/^$/d'))
      if [ -n "$missing" ] && ! checks_time_over "$now" "$start"; then
        :
      elif [ $((now - ended)) -ge "$LATE_SECONDS" ]; then
        while IFS= read -r name; do
          [ -z "$name" ] || say "  NOTE: $(one_line "$name") ran on #$EXPECTED_PR and not on $SHORT."
        done <<<"$missing"
        return 0
      fi
    fi
    seen=$rows
    sleep "${BOT_FLOW_WAIT:-$LOOK_SECONDS}"
  done
}

# checks_time_over NOW START: the time for the checks is over; with no limit, the time for a first check.
checks_time_over() {
  if [ "$LIMIT_MINUTES" != 0 ]; then [ $(($1 - $2)) -ge $((LIMIT_MINUTES * 60)) ]; else [ $(($1 - $2)) -ge "$FIRST_CHECK_SECONDS" ]; fi
}

# look_again: after the wait, all that was true before must still be true.
look_again() {
  local try state head mergeable
  # Right after a push, GitHub can show the old head for some seconds.
  for try in 1 2 3 4; do
    ask "repos/$REPO/pulls/$NUMBER" --jq '"\(.state) \(.draft) \(.head.sha) \(.mergeable)"' ||
      die "could not read #$NUMBER." "$WHY" "Run this again."
    read -r state DRAFT head mergeable <<<"$GOT"
    [ "$state" = open ] || changed
    [ "$head" != "$SHA" ] || break
    [ "$try" != 4 ] || changed
    sleep "${BOT_FLOW_WAIT:-$LOOK_SECONDS}"
  done
  ask "repos/$REPO/compare/$DEFAULT...$ME:$SHA?per_page=1" --jq .behind_by ||
    die "could not compare $SHORT with $DEFAULT of $REPO." "$WHY" "Run this again."
  [ "$GOT" = 0 ] || lacks "$GOT"
  # GitHub says null while it has not looked for a conflict yet.
  [ "$mergeable" != false ] || die "the pull request has a conflict with $DEFAULT."
}

# undo_ready: the pull request is ready with a commit that was not checked. It becomes a draft again, and
# the command ends.
undo_ready() {
  local try
  for try in 1 2 3; do
    if make_draft; then changed; fi
    [ "$try" = 3 ] || sleep "${BOT_FLOW_WAIT:-$LOOK_SECONDS}"
  done
  die "#$NUMBER changed just now, and GitHub refused to make it a draft again." "$WHY" \
    "Make it a draft there, then run this again: $URL"
}

# mark_ready: marks the pull request ready, then reads it once more: the owner must not get a commit that
# came in between. GOT then has the head, and who is asked already.
mark_ready() {
  if [ "$DRAFT" = true ]; then
    # shellcheck disable=SC2016 # a variable of GraphQL
    ask graphql -f 'query=mutation($id:ID!){markPullRequestReadyForReview(input:{pullRequestId:$id}){clientMutationId}}' \
      -f "id=$NODE" --silent || die "could not mark #$NUMBER as ready." "$WHY" "Run this again: $URL"
  fi
  if ask "repos/$REPO/pulls/$NUMBER" --jq '"= \(.head.sha)",
      (.requested_reviewers[]? | "review \(.login)"), (.assignees[]? | "assign \(.login)")' &&
    [ "$(sed -n 1p <<<"$GOT")" = "= $SHA" ]; then
    return 0
  fi
  undo_ready
}

# ready_already: the pull request is ready with SHA, from an earlier run that may have stopped half way. Its
# checks must have passed, and someone must be asked for the review.
ready_already() {
  local state draft head asked
  wait_checks
  ask "repos/$REPO/pulls/$NUMBER" --jq '"\(.state) \(.draft) \(.head.sha) \((.assignees // []) + (.requested_reviewers // [])
      + (.requested_teams // []) | length)"' || die "could not read #$NUMBER." "$WHY" "Run this again."
  read -r state draft head asked <<<"$GOT"
  [ "$state $draft" = "open false" ] || changed
  [ "$head" = "$SHA" ] || undo_ready
  if [ "$asked" = 0 ]; then
    # A review that was given takes its person out of those who are asked.
    ask "repos/$REPO/pulls/$NUMBER/reviews?per_page=1" --jq length ||
      die "could not read the reviews of #$NUMBER." "$WHY" "Run this again."
    if [ "$GOT" = 0 ]; then
      GOT=''
      ask_review
    fi
  fi
  say "It is ready already: $URL"
}

# ask_review: asks the last person who merged for the review, and then assigns the pull request: when it is
# stopped in between, the review is asked. GOT has the lines of mark_ready on who is asked already. The
# pull request is ready by now: a refusal is only a note.
ask_review() {
  local asked=$GOT merged number login type person='' refused=0
  if ! ask "repos/$REPO/pulls?state=closed&sort=updated&direction=desc&per_page=100" \
    --jq '[.[] | select(.merged_at != null)] | sort_by(.merged_at) | reverse | .[:20][].number'; then
    say "  NOTE: could not read who merged last, so no one is asked for a review."
    return 0
  fi
  merged=$GOT
  # Only the answer for one pull request says who merged it.
  for number in $merged; do
    if ! ask "repos/$REPO/pulls/$number" --jq '.merged_by // empty | "\(.login) \(.type)"'; then
      say "  NOTE: could not read who merged last, so no one is asked for a review."
      return 0
    fi
    read -r login type <<<"$GOT"
    case "$login $type" in ' ' | "$ME "* | *' Bot' | *'[bot] '*) continue ;; esac
    person=$login
    break
  done
  if [ -z "$person" ]; then
    say "  NOTE: no one to ask for a review yet."
    return 0
  fi
  grep -Fxq -- "review $person" <<<"$asked" ||
    ask -X POST "repos/$REPO/pulls/$NUMBER/requested_reviewers" -f "reviewers[]=$person" --silent || refused=1
  grep -Fxq -- "assign $person" <<<"$asked" ||
    ask -X POST "repos/$REPO/issues/$NUMBER/assignees" -f "assignees[]=$person" --silent || refused=1
  [ "$refused" = 0 ] || say "  NOTE: could not ask $person for a review."
}

ready() {
  local commit parent behind ahead commits
  pace_args ready "$@"
  commit=${WORDS[0]:-}
  # shellcheck disable=SC2016 # the text shows the command
  [ -n "$commit" ] || die "tell which commit was checked." 'For example: gh bot-flow ready $(git rev-parse HEAD)'
  [ ${#WORDS[@]} = 1 ] || die "only one commit at a time."
  # A commit goes through bot-flow-pr; a hotfix branch is the head of its own pull request.
  PR_BRANCH=bot-flow-pr WORK_BRANCH=dev
  case $commit in
    hotfix/*)
      [[ $commit =~ ^hotfix/[A-Za-z0-9_][A-Za-z0-9._-]*$ && $commit != *..* ]] ||
        die "$(one_line "$commit") is not a commit, nor a branch hotfix/NAME." \
          "NAME has letters, digits, dots, dashes and underscores."
      PR_BRANCH=bot-flow-$commit WORK_BRANCH=$commit
      ;;
    *)
      [[ $(lower "$commit") =~ ^[0-9a-f]{7,40}$ ]] ||
        die "$(one_line "$commit") is not a commit, nor a branch hotfix/NAME." \
          "Give 7 to 40 characters of the sha of the commit."
      ;;
  esac
  NO_DRAFTS=0
  pace_start ready

  FORK=$ME/${REPO#*/}
  if ! ask "repos/$FORK" --jq '"\(.parent.full_name // "-") \(.node_id)"'; then
    not_there || die "could not read $FORK." "$WHY"
    GOT='- -'
  fi
  read -r parent FORK_ID <<<"$GOT"
  [ "$parent" = "$REPO" ] || die "$ME has no fork of $REPO."

  if [ "$WORK_BRANCH" != dev ]; then
    ask "repos/$FORK/git/matching-refs/heads/$WORK_BRANCH" \
      --jq ".[] | select(.ref == \"refs/heads/$WORK_BRANCH\") | .object.sha" ||
      die "could not read the branch $WORK_BRANCH of $FORK." "$WHY"
    [ -n "$GOT" ] || die "$FORK has no branch $WORK_BRANCH." "Push it first: git push origin $WORK_BRANCH"
    commit=$GOT
  elif ! ask "repos/$FORK/commits/$(lower "$commit")" --jq .sha; then
    # For the name of a commit that does not exist, GitHub answers 422 with this text, not 404.
    case "$GOT $WHY" in
      *"HTTP 404"* | *"No commit found"*) GOT='' ;;
      *) die "could not read the commit $commit of $FORK." "$WHY" ;;
    esac
  fi
  SHA=$GOT SHORT=${GOT:0:7}
  # A branch can have a name that looks like a commit.
  [[ -n $SHA && $SHA == "$(lower "$commit")"* ]] ||
    die "$FORK does not have the commit $commit." "Push it first: git push origin dev"
  limits
  # From here on, this run holds the lock of ready in the fork, and gives it back at the end.
  trap 'free_lock; rm -rf "$TEMP"' EXIT
  take_lock

  read_commits "$SHA" || die "could not compare $SHORT with $DEFAULT of $REPO." "$WHY"
  commits=$GOT
  read -r _ behind ahead <<<"$commits"
  [ "$behind" = 0 ] || lacks "$behind"
  [ "$ahead" != 0 ] || die "$SHORT has nothing that $DEFAULT lacks."
  find_pulls
  if [ "$DRAFT" = false ]; then
    if [ "$OLD_HEAD" = "$SHA" ]; then
      ready_already
      return 0
    fi
  fi

  # From here on, it changes things.
  move_branch
  make_texts "$commits"
  if [ -z "$NUMBER" ]; then
    open_pull
  elif [ "$MOVED" = 1 ]; then
    follow_pull
  fi
  if [ "$DRAFT" = true ]; then ok "#$NUMBER is open as a draft"; else ok "#$NUMBER is open"; fi
  wait_checks
  look_again
  mark_ready
  # New work in a pull request that waits asks nobody again, when someone is asked or assigned already.
  [ -n "$(sed 1d <<<"$GOT")" ] || ask_review
  ok "the pull request is ready"
  say "  $URL"
}

# ---------- release ----------

# higher TAG OTHER: true when the version TAG is higher than OTHER. The numbers have no zero in front, so
# the longer one is the higher one, and no number is too big.
higher() {
  local a b i
  IFS=. read -r -a a <<<"${1#v}"
  IFS=. read -r -a b <<<"${2#v}"
  for i in 0 1 2; do
    [ "${a[$i]}" != "${b[$i]}" ] || continue
    if [ ${#a[$i]} != ${#b[$i]} ]; then [ ${#a[$i]} -gt ${#b[$i]} ]; else [[ ${a[$i]} > ${b[$i]} ]]; fi
    return
  done
  return 1
}

# same_version: the project publishes with mirror.yml. The list of the files that the mirror leaves out is
# that of the version it calls, so this extension must be of that version. A mirror.yml that calls no
# version of mirror-tree (the copy of the action in gh-bot-flow itself) uses the list of this tree.
same_version() {
  local mine pinned
  if ! ask "repos/$REPO/contents/.github/workflows/mirror.yml?ref=$DEFAULT" -H 'Accept: application/vnd.github.raw'; then
    not_there || die "could not read .github/workflows/mirror.yml of $REPO." "$WHY"
    die "$REPO has no mirror." "To set it up: gh bot-flow mirror $REPO"
  fi
  pinned=$(sed -n '/^[[:space:]]*#/d; s#.*rolfsimoes/gh-bot-flow/mirror-tree@\(v[0-9][0-9.]*\).*#\1#p' <<<"$GOT" | head -n 1)
  mine=v$(cat "$HERE/VERSION") || die "the file VERSION is missing next to gh-bot-flow."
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
  pace_args release "$@"
  tag=${WORDS[0]:-}
  [ -n "$tag" ] || die "tell which version." "For example: gh bot-flow release v1.2.0"
  [ ${#WORDS[@]} -le 2 ] || die "only one version and one folder at a time."
  [[ $tag =~ $VERSION_FORM ]] || die "$(clean <<<"$tag") is not of the form vMAJOR.MINOR.PATCH."
  pace_start release

  ask --paginate "repos/$REPO/git/matching-refs/tags/v?per_page=100" --jq '.[].ref | ltrimstr("refs/tags/")' ||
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
  if [ -e "$place" ] || [ -L "$place" ]; then die "$(one_line "$folder") exists already."; fi
  # git must work in the temporary repository, also when a hook of another one runs this.
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
  WORK=$TEMP/repo
  git init -q "$WORK" || die "could not make a temporary repository."
  quiet_git fetch -q --no-tags --depth=1 "https://github.com/$REPO.git" "+refs/heads/$DEFAULT:refs/project" ||
    die "could not download $REPO."
  # The script removes the folder when it fails half way.
  (cd "$WORK" && bash "$HERE/mirror-tree/public-files.sh" refs/project "$TEMP/dropped" "$place") >/dev/null ||
    die "could not write the public files in $(one_line "$folder")."

  ok "the public files of $tag are in $(one_line "$folder")"
  say "Run there what .github/workflows/check.yml runs, with the tag $tag. When all of it passes, give the owner these commands:"
  say "  git switch $DEFAULT && git pull --ff-only && git tag $tag && git push origin $tag"
}
