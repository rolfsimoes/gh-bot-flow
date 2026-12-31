# shellcheck shell=bash
# shellcheck disable=SC2034,SC2140 # names cross files; strings join lines
# Helpers and constants shared by the commands deliver and release.
# gh-bot-flow loads this file first. The commands run as the account in
# gh, ask no question and can run again after a stop. They need bash 3.2
# and gh, and no jq program: gh --jq gives the time and the dates.

# Seconds between two looks at a pull request. BOT_FLOW_WAIT changes it.
LOOK_SECONDS=10

NO_SHA=0000000000000000000000000000000000000000
VERSION_FORM='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'

# one_line TEXT: outside text in one line, without control characters.
one_line() { printf '%s' "$1" | tr '\n\r\t' '   ' | clean; }

# cmd_args COMMAND [ARG...]: reads the arguments.
# Sets WORDS (those that are no flag) and REPO_ARG.
cmd_args() {
  local command=$1
  shift
  WORDS=() REPO_ARG='' TO_ARG='' COMMIT_ARG='' EVENT_ARG='' DRY_RUN=0
  while [ $# -gt 0 ]; do
    case $1 in
      -h | --help) "${command}_usage"; exit 0 ;;
      --dry-run)
        [ "$command" = deliver ] ||
          die "unknown flag $1." "See: gh bot-flow $command --help"
        DRY_RUN=1
        ;;
      --to | --commit | --event)
        [ "$command" = deliver ] ||
          die "unknown flag $1." "See: gh bot-flow $command --help"
        [ $# -gt 1 ] ||
          die "$1 needs a value." "See: gh bot-flow deliver --help"
        case $1 in
          --to) TO_ARG=$2 ;;
          --commit) COMMIT_ARG=$2 ;;
          *) EVENT_ARG=$2 ;;
        esac
        shift
        ;;
      -R | --repo)
        [ $# -gt 1 ] ||
          die "$1 needs the project." "For example: -R my-org/my-app"
        cmd_repo "$2"
        shift
        ;;
      --repo=*) cmd_repo "${1#--repo=}" ;;
      -*) die "unknown flag $(one_line "$1")." \
        "See: gh bot-flow $command --help" ;;
      *) WORDS+=("$1") ;;
    esac
    shift
  done
}

cmd_repo() {
  [ -z "$REPO_ARG" ] || die "only one repository at a time."
  [[ $1 =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*/[A-Za-z0-9._-]+$ ]] ||
    die "$(one_line "$1") is not the name of a repository." \
      "For example: -R my-org/my-app"
  REPO_ARG=$1
}

# cmd_start COMMAND: finds the project, as check does, and makes the
# temporary folder TEMP. Sets REPO, ME and DEFAULT.
cmd_start() {
  if [ -z "$REPO_ARG" ]; then
    REPO_ARG=$(gh repo view --json nameWithOwner \
      --jq .nameWithOwner 2>/dev/null) ||
      die "this folder is not a GitHub repository." \
        "Give its name with -R: gh bot-flow $1 ... -R OWNER/REPO"
  fi
  # As check: no administrator is needed, and a fork stands for its project.
  read_project check "bot-flow works only in an organization." "$REPO_ARG"
  # The name goes in addresses and in the commands for the owner.
  [[ $DEFAULT =~ ^[A-Za-z0-9_][A-Za-z0-9._/-]*$ ]] ||
    die "the name of the main branch of $REPO has characters"\
" that this command does not take."
  TEMP=$(mktemp -d)
  trap 'rm -rf "$TEMP"' EXIT
}

# ask ARG...: gh api. The answer goes to GOT.
# On failure WHY is what gh says, in one line.
ask() {
  WHY=''
  if GOT=$(gh api "$@" 2>"$TEMP/error"); then return 0; fi
  WHY=$(one_line "$(cat "$TEMP/error")")
  return 1
}

# not_there: the failed call got a 404. Other failures are not "nothing".
not_there() { case $WHY in *"HTTP 404"*) return 0 ;; esac; return 1; }

# no_drafts: the failed call says that the plan has no drafts.
# The answer may hold the mutation name, which has the word too.
no_drafts() {
  local answer
  answer=$(lower "$GOT $WHY")
  answer=${answer//convertpullrequesttodraft/}
  case $answer in *"already exists"*) return 1 ;; *draft*) return 0 ;; esac
  return 1
}

# read_commits SHA: puts in GOT a line "= BEHIND AHEAD" for each page,
# and a line "c PARENTS SUBJECT" for each commit that main lacks,
# oldest first.
read_commits() {
  ask --paginate "repos/$REPO/compare/$DEFAULT...$ME:$1?per_page=100" \
    --jq '"= \(.behind_by) \(.ahead_by)",
      (.commits[] |
        "c \(.parents | length) \(.commit.message | split("\n")[0] // "")")'
}

# make_texts LIST: sets TITLE and TEXT from the commits of read_commits.
# A merge commit (main taken into dev) is no work of dev, so it is left
# out, unless there is nothing else. GitHub takes 256 characters for a
# title and 65536 for a text. In LC_ALL=C awk reads bytes: a character
# starts at each byte that does not continue one.
make_texts() {
  local form subjects='' count more=''
  for form in '[01]' '[0-9]*'; do
    [ -n "$subjects" ] || subjects=$(LC_ALL=C sed -n "s/^c $form //p" <<<"$1" |
      LC_ALL=C tr -d '\000-\011\013-\037\177' |
      LC_ALL=C sed 's/^ *$/(no message)/')
  done
  count=$(grep -c '' <<<"$subjects")
  [ "$count" = 1 ] || more=" (+$((count - 1)) more)"
  TITLE=$(tail -n 1 <<<"$subjects" |
    LC_ALL=C awk -v max=$((256 - ${#more})) '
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

# make_draft: the pull request becomes a draft. Fails when GitHub
# refuses. On a plan without drafts it stays as it is: no failure.
make_draft() {
  # shellcheck disable=SC2016 # a variable of GraphQL
  if ask graphql -f 'query=mutation($id:ID!){convertPullRequestToDraft('\
'input:{pullRequestId:$id}){clientMutationId}}' \
    -f "id=$NODE" --silent; then
    DRAFT=true
    return 0
  fi
  no_drafts || return 1
  NO_DRAFTS=1
}

# update_ref NAME BEFORE AFTER: moves the branch NAME of the fork from
# BEFORE to AFTER (40 zeros: no branch). GitHub does it only when the
# branch is still at BEFORE, so nothing that came meanwhile is lost.
update_ref() {
  local query
  # shellcheck disable=SC2016 # variables of GraphQL
  query='mutation($id:ID!,$name:GitRefname!,$before:GitObjectID!,'
  # shellcheck disable=SC2016 # variables of GraphQL
  query=$query'$after:GitObjectID!){updateRefs(input:{repositoryId:$id,'
  # shellcheck disable=SC2016 # variables of GraphQL
  query=$query'refUpdates:[{name:$name,beforeOid:$before,afterOid:$after,'
  query=$query'force:true}]}){clientMutationId}}'
  ask graphql -f "query=$query" \
    -f "id=$FORK_ID" -f "name=refs/heads/$1" -f "before=$2" -f "after=$3" \
    --silent
}

# move_branch: puts the branch of the pull request at SHA. What the pull
# request had is read first, so a failure to read changes nothing.
# Sets MOVED, and OLD_TITLE and OLD_TEXT: what this command made for the
# old commits.
move_branch() {
  local before
  MOVED=0 OLD_TITLE='' OLD_TEXT=''
  ask "repos/$FORK/git/matching-refs/heads/$PR_BRANCH" \
    --jq ".[] | select(.ref == \"refs/heads/$PR_BRANCH\") | .object.sha" ||
    die "could not read the branch $PR_BRANCH of $FORK." "$WHY"
  before=$GOT
  # A commit put on the branch by hand, that SHA lacks, would leave it.
  # A merge too: "Update branch" or a conflict solved on GitHub can
  # carry changes.
  if [ -n "$NUMBER" ] && [ -n "$before" ] && [ "$before" != "$SHA" ]; then
    ask --paginate "repos/$FORK/compare/$SHA...$before?per_page=100" \
      --jq '.commits[].sha[:7]' ||
      die "could not compare $PR_BRANCH of $FORK with $SHORT." "$WHY"
    [ -z "$GOT" ] || die "$PR_BRANCH of $FORK has commits that $SHORT"\
" lacks: $(tr '\n' ' ' <<<"$GOT" | sed 's/ $//')." \
      "Take them into $WORK_BRANCH first:"\
" git fetch origin $PR_BRANCH && git merge origin/$PR_BRANCH" \
      "If they are old versions of commits that $WORK_BRANCH has now,"\
" close #$NUMBER and run this again."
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
    make_draft || die "could not make #$NUMBER a draft,"\
" so it was not changed." "$WHY" "Run this again: $URL"
  fi
  [ "$before" != "$SHA" ] || return 0
  # GitHub moves the branch only when it is still where it was read.
  update_ref "$PR_BRANCH" "${before:-$NO_SHA}" "$SHA" ||
    die "$PR_BRANCH of $FORK moved just now, or GitHub refused to move it." \
      "Run this again."
  MOVED=1
}

# open_pull: opens the pull request, as a draft when the plan has them.
open_pull() {
  local args=(-X POST "repos/$REPO/pulls" -f "title=$TITLE"
    -f "head=$ME:$PR_BRANCH" -f "base=$DEFAULT" -f "body=$TEXT"
    --jq '"\(.number) \(.draft) \(.node_id) \(.html_url)"')
  if ! ask "${args[@]}" -F draft=true; then
    no_drafts ||
      die "could not open the pull request in $REPO." "$WHY" "Run this again."
    NO_DRAFTS=1
    say "  NOTE: this plan of GitHub has no drafts," \
      "so the pull request opens ready."
    ask "${args[@]}" ||
      die "could not open the pull request in $REPO." "$WHY" "Run this again."
  fi
  read -r NUMBER DRAFT NODE URL <<<"$GOT"
}

# follow_pull: the branch of an open pull request moved. Its title and
# its text follow, each only when this command made it. They do not
# change what is accepted, so a refusal is only a note.
follow_pull() {
  local title text args=()
  ask "repos/$REPO/pulls/$NUMBER" --jq '"\(.draft)",
    (.title // "" | split("\n") | join(" ")), (.body // "")' ||
    die "could not read #$NUMBER." "$WHY" "Run this again."
  # Someone may have marked it ready since it was read.
  DRAFT=$(sed -n 1p <<<"$GOT")
  title=$(sed -n 2p <<<"$GOT" | tr -d '\r')
  text=$(tail -n +3 <<<"$GOT" | tr -d '\r')
  if [ "$DRAFT$NO_DRAFTS" = false0 ]; then
    make_draft ||
      die "could not make #$NUMBER a draft." "$WHY" "Run this again: $URL"
  fi
  if [ -n "$OLD_TITLE" ] && [ "$title" = "$OLD_TITLE" ] &&
    [ "$title" != "$TITLE" ]; then
    args+=(-f "title=$TITLE")
  fi
  if [ -n "$OLD_TEXT" ] && [ "$text" = "$OLD_TEXT" ] &&
    [ "$text" != "$TEXT" ]; then
    args+=(-f "body=$TEXT")
  fi
  [ ${#args[@]} -gt 0 ] || return 0
  ask -X PATCH "repos/$REPO/pulls/$NUMBER" "${args[@]}" --silent ||
    say "  NOTE: could not change the title and the text of #$NUMBER." \
      "Read them: $URL"
}
