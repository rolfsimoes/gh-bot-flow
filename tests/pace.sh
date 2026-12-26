#!/usr/bin/env bash
# The tests of gh bot-flow ready and gh bot-flow release, against the stand-in tests/fake-pace/gh: a
# small model of GitHub in files (read the head of that file for its knobs). No request reaches GitHub.
# The time is a knob of the stand-in, so a test can be one minute before or after a limit. Each test
# has its own world in a temporary folder; BOT_FLOW_WAIT=0, so that the suite is fast. PACE_JOBS tests
# run at the same time (default 4).
# shellcheck disable=SC2001,SC2015,SC2016,SC2034 # A && B || C ends the command in both cases; jq texts; shared names
set -uo pipefail
unset CDPATH
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export PATH="$ROOT/tests/fake-pace:$PATH"
export BOT_FLOW_WAIT=0
JOBS=${PACE_JOBS:-4}
TO=()
if command -v timeout >/dev/null 2>&1; then TO=(timeout 90); fi
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_ALLOW_PROTOCOL=file
export GIT_AUTHOR_NAME=Ana GIT_AUTHOR_EMAIL=ana@example.org GIT_COMMITTER_NAME=Ana GIT_COMMITTER_EMAIL=ana@example.org
export GIT_AUTHOR_DATE='2026-12-20T10:00:00Z' GIT_COMMITTER_DATE='2026-12-20T10:00:00Z'
ZERO=0000000000000000000000000000000000000000
START=1797854400 # 2026-12-21T12:00:00Z, the time of every new world
GREEN='[{"name":"check","status":"completed","conclusion":"success"}]'
RED='[{"name":"unit","status":"completed","conclusion":"failure"}]'
BUSY='[{"name":"unit","status":"in_progress","conclusion":null}]'

# ---------- the world ----------

G() { git --git-dir="$FAKE/org.git" --work-tree="$FAKE" "$@"; }
# mk MESSAGE PARENTS ENTRY...: a commit in the repository; PARENTS is a comma list, or -; an ENTRY is
# PATH=TEXT, x:PATH=TEXT (an executable file) or rm:PATH. Prints the sha.
mk() {
  local msg=$1 parents=$2 idx e mode path blob tree p
  local args=()
  shift 2
  idx=$FAKE/index.$$.$RANDOM
  rm -f "$idx"
  if [ "$parents" != - ]; then GIT_INDEX_FILE=$idx G read-tree "${parents%%,*}"; fi
  for e in "$@"; do
    case $e in
      rm:*) GIT_INDEX_FILE=$idx G update-index --force-remove -- "${e#rm:}"; continue ;;
    esac
    mode=100644
    case $e in x:*) mode=100755 e=${e#x:} ;; esac
    path=${e%%=*}
    blob=$(printf '%s\n' "${e#*=}" | G hash-object -w --stdin)
    GIT_INDEX_FILE=$idx G update-index --add --cacheinfo "$mode,$blob,$path"
  done
  tree=$(GIT_INDEX_FILE=$idx G write-tree)
  rm -f "$idx"
  if [ "$parents" != - ]; then for p in ${parents//,/ }; do args+=(-p "$p"); done; fi
  G commit-tree "$tree" ${args[@]+"${args[@]}"} -m "$msg"
}
# many N PARENT PREFIX PAD: N commits one on the other, with the subjects "PREFIX i PAD"; prints the tip.
many() {
  local i
  {
    for ((i = 1; i <= $1; i++)); do
      printf 'commit refs/tmp/many\ncommitter T <t@example.org> 1700000000 +0000\ndata %d\n' $((${#3} + ${#4} + ${#i} + 2))
      printf '%s %s %s\n' "$3" "$i" "$4"
      if [ "$i" = 1 ]; then printf 'from %s\n' "$2"; fi
      printf '\n'
    done
  } | G fast-import --quiet
  G rev-parse refs/tmp/many
  G update-ref -d refs/tmp/many
}
fm() { gh --fake "$@"; }
epoch() { jq -rn --arg t "$1" '$t | fromdateiso8601'; }
at() { epoch "$1" >"$FAKE/now"; }
spent() { echo $(($(cat "$FAKE/now") - START)); }
setting() { printf '%s\n' "$@" >"$FAKE/settings"; }
chk() { printf '%s\n' "$@" >"$FAKE/checks.seq"; rm -f "$FAKE/checks.reads"; }
status_seq() { printf '%s\n' "$@" >"$FAKE/status.seq"; rm -f "$FAKE/status.reads"; }
# lots N BAD-INDEX BAD-CONCLUSION LAST-STATUS: N check runs, one of them with another end.
lots() {
  jq -nc --argjson n "$1" --argjson b "$2" --arg c "$3" --arg s "$4" \
    '[range(0; $n) | { name: "job\(.)", status: (if . == $n - 1 then $s else "completed" end),
      conclusion: (if . == $b then $c elif . == $n - 1 and $s != "completed" then null else "success" end) }]'
}
prf() { jq -r --argjson n "$1" ".[] | select(.number == \$n) | $2" "$FAKE/pulls.json"; }
fb() { G rev-parse -q --verify "refs/fork/$1" || echo none; }
nlog() { grep -c "^$1" "$FAKE/log" || true; }
comments_of() { jq -r --argjson n "$1" '.[] | select(.n == $n) | .body' "$FAKE/comments.json" 2>/dev/null; }
# tag_it NAME...: tags of the project, as the stand-in tells them and as git has them.
tag_it() {
  local t
  for t in "$@"; do echo "$t" >>"$FAKE/tags"; G update-ref "refs/tags/$t" "$BASE"; done
}

BASE_FILES=(README.md=start "x:bin/run=#!/bin/sh")
build_template() {
  FAKE=$TPL
  export FAKE
  git init -q --bare -b main "$TPL/org.git"
  git --git-dir="$TPL/org.git" config uploadpack.hideRefs refs/fork
  BASE=$(mk "Start" - "${BASE_FILES[@]}")
  D1=$(mk "Add one" "$BASE" one.txt=one)
  D2=$(mk "Add two" "$D1" two.txt=two)
  G update-ref refs/heads/main "$BASE"
  G update-ref refs/fork/main "$BASE"
  G update-ref refs/fork/dev "$D2"
  echo "$START" >"$TPL/now"
  echo org/app >"$TPL/fork"
  echo '[]' >"$TPL/pulls.json"
  printf '%s\n' "$GREEN" >"$TPL/checks.seq"
  : >"$TPL/log"
  fm merge 2026-12-16T09:00:00Z rolf bob
  REL=$(mk "Files of a release" "$BASE" README.md=readme "x:src/run.sh=#!/bin/sh" "docs/a b.md=spaced" \
    AGENTS.md=a CLAUDE.md=c llms.txt=l docs/AGENTS.md=da sub/llms.txt=sl NOTAGENTS.md=n \
    .github/workflows/check.yml=check .github/workflows/other.yml=other \
    .github/workflows/sync-fork.yml=s .github/workflows/upstream-pr.yml=u .github/workflows/mirror.yml=m \
    .github/workflows/prumo.yml=p .github/dependabot.yml=d .github/bot-flow.toml=t \
    .prumo/check=pc .prumo/tests/test_x.sh=pt .prumo.toml=toml prumo/x.txt=px .gitignore=ignored.txt ignored.txt=i dir/file.txt=f)
  printf '%s %s %s %s\n' "$BASE" "$D1" "$D2" "$REL" >"$TPL/shas"
}

setup() {
  FAKE=$(mktemp -d)
  export FAKE
  cp -a "$TPL/." "$FAKE/"
  mkdir "$FAKE/cwd"
  read -r BASE D1 D2 REL <"$FAKE/shas"
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$FAKE/org.git.insteadOf" GIT_CONFIG_VALUE_0=https://github.com/org/app.git
  MARK=0
}

# ---------- running and looking ----------

run() { OUT=$(cd "$FAKE/cwd" && "${TO[@]+"${TO[@]}"}" "$ROOT/gh-bot-flow" "$@" 2>&1 </dev/null); CODE=$?; }
rdy() { run ready "$@" -R org/app; }
rls() { run release "$@" -R org/app; }
has() { grep -Fq -- "$1" <<<"$OUT" || { echo "# missing: $1"; sed 's/^/#   /' <<<"$OUT"; return 1; }; }
hasnt() { ! grep -Fq -- "$1" <<<"$OUT" || { echo "# not expected: $1"; sed 's/^/#   /' <<<"$OUT"; return 1; }; }
# code N: the exit code; also no "unknown command" and no call that the stand-in does not know.
code() {
  if [ -s "$FAKE/unknown" ] || grep -Fq -e 'unknown command' -e 'fake gh:' <<<"$OUT" || [ "$CODE" != "$1" ]; then
    [ ! -s "$FAKE/unknown" ] || sed 's/^/# the stand-in does not know: /' "$FAKE/unknown"
    echo "# exit $CODE, not $1"
    sed 's/^/#   /' <<<"$OUT"
    return 1
  fi
}
# said TEXT...: each text is in the output.
said() { local t; for t in "$@"; do has "$t" || return 1; done; }
is_log() { [ "$(awk '$1 != "assign" && $1 != "lock" && $1 != prev { printf "%s ", $1; prev = $1 }' "$FAKE/log" | sed 's/ $//')" = "$1" ] || { echo "# log: $(tr '\n' ';' <"$FAKE/log")"; return 1; }; }
mark() { MARK=$(wc -l <"$FAKE/log"); }
# since_is WORDS: the lines of the log after mark.
since_is() {
  [ "$(tail -n +$((MARK + 1)) "$FAKE/log" | awk '$1 != "assign" && $1 != "lock" && $1 != prev { printf "%s ", $1; prev = $1 }' | sed 's/ $//')" = "$1" ] ||
    { echo "# log since the mark: $(tail -n +$((MARK + 1)) "$FAKE/log" | tr '\n' ';')"; return 1; }
}
eq() { [ "$1" = "$2" ] || { echo "# got:      $1"; echo "# expected: $2"; return 1; }; }
URL=https://github.com/org/app/pull
# ready_ok N: ended well, the pull request N is ready, and its link is the last line.
ready_ok() {
  code 0 && has "  ok  the pull request is ready" && eq "$(tail -n 1 <<<"$OUT")" "  $URL/$1" &&
    eq "$(prf "$1" .draft)" false
}
# is_draft N: the pull request N is open, and a draft.
is_draft() { eq "$(prf "$1" '[.state, .draft] | join(" ")')" "open true"; }
no_ready() { ! grep -q '^ready' "$FAKE/log"; }
open_count() { jq -r '[.[] | select(.state == "open" and .head.ref == "bot-flow-pr")] | length' "$FAKE/pulls.json"; }

# ---------- the stand-in itself: these pass without the commands ----------

fg() { (cd "$FAKE/cwd" && gh "$@"); }
QUERY='mutation($id:ID!,$name:GitRefname!,$before:GitObjectID!,$after:GitObjectID!){updateRefs(input:{repositoryId:$id,refUpdates:[{name:$name,beforeOid:$before,afterOid:$after,force:true}]}){clientMutationId}}'
move() { fg api graphql -f "query=$QUERY" -f id=R_fork -f name=refs/heads/bot-flow-pr -f "before=$1" -f "after=$2" --silent 2>/dev/null; }
t_stand_in_moves_a_ref_only_from_where_it_was_read() {
  move "$D1" "$D2" && return 1
  [ "$(fb bot-flow-pr)" = none ] || return 1
  move "$ZERO" "$D1" || return 1
  move "$ZERO" "$D2" && return 1
  move "$D2" "$D1" && return 1
  move "$D1" "$D2" || return 1
  eq "$(fb bot-flow-pr)" "$D2" && eq "$(nlog updateRefs)" 2
}
t_stand_in_gives_the_time_of_the_knob() {
  eq "$(fg api user --jq now)" "$START" || return 1
  at 2026-12-21T12:07:00Z
  eq "$(fg api rate_limit --jq 'now | todate')" 2026-12-21T12:07:00Z
}
t_stand_in_refuses_a_call_it_does_not_know() {
  fg api repos/org/app/nothing >/dev/null 2>&1
  [ $? = 99 ] || return 1
  fg pr merge 4 >/dev/null 2>&1
  [ $? = 99 ] || return 1
  GH_TOKEN=secret fg api user >/dev/null 2>&1
  [ $? = 98 ] || return 1
  fg api graphql -f 'query=mutation{deleteRepository}' >/dev/null 2>&1
  [ $? = 99 ]
}
t_stand_in_changes_the_checks_and_the_time_from_call_to_call() {
  chk "$BUSY" "$GREEN"
  echo 45 >"$FAKE/tick"
  local u=repos/org/app/commits/$D2/check-runs
  eq "$(fg api "$u" --jq '.check_runs[0].status')" in_progress || return 1
  eq "$(fg api "$u" --jq '.check_runs[0].conclusion')" success || return 1
  eq "$(fg api "$u" --jq '.check_runs[0].conclusion')" success || return 1
  eq "$(spent)" 135
}
t_stand_in_gives_a_long_list_in_pages() {
  local tip
  tip=$(many 70 "$BASE" Work x)
  fm push dev "$tip"
  local u="repos/org/app/compare/main...bob:$tip"
  eq "$(fg api "$u" --jq '.commits | length')" 30 || return 1
  eq "$(fg api --paginate "$u" --jq '.commits[].sha' | wc -l | tr -d ' ')" 70 || return 1
  eq "$(fg api "$u?per_page=100" --jq '.ahead_by')" 70
}
t_stand_in_runs_an_event_once() {
  echo "push bot-flow-pr $D1" >"$FAKE/ev-after-branch-read"
  fg api repos/bob/app/git/ref/heads/bot-flow-pr >/dev/null 2>&1
  eq "$(fb bot-flow-pr)" "$D1" || return 1
  fm push bot-flow-pr "$D2"
  fg api repos/bob/app/git/ref/heads/bot-flow-pr >/dev/null 2>&1
  eq "$(fb bot-flow-pr)" "$D2"
}

# ---------- both commands: help, flags, the project ----------

t_help_lists_ready_and_release() {
  run --help
  code 0 && said "ready" "Hand a checked commit to the owner, as a pull request" \
    "release" "Show the public files of a version before its tag"
}
t_ready_help() { run ready --help; code 0 && said "COMMIT" "hotfix/NAME" "-R" && hasnt "--exception" && hasnt "--replace" && is_log ""; }
t_release_help() {
  run release --help; code 0 && said "vX.Y.Z" "FOLDER" "-R" "mirror.yml" && hasnt "--exception" && hasnt "too recent" &&
    hasnt "bot-flow.toml" && is_log ""
}
t_ready_short_help() { run ready -h; code 0 && said "COMMIT"; }
t_ready_refuses_an_unknown_flag() { rdy "$D2" --nope; code 1 && has "unknown flag --nope." && is_log ""; }
t_release_refuses_an_unknown_flag() { rls v1.2.3 --nope; code 1 && has "unknown flag --nope." && is_log ""; }
t_ready_takes_the_project_from_the_current_folder() {
  echo org/app >"$FAKE/folder"; run ready "$D2"
  ready_ok 2 && is_log "updateRefs pr-open ready review"
}
t_ready_takes_a_fork_for_its_parent() {
  run ready "$D2" -R bob/app
  ready_ok 2 && has "org/app" && is_log "updateRefs pr-open ready review"
}
t_ready_takes_a_fork_in_the_current_folder_for_its_parent() {
  echo bob/app >"$FAKE/folder"; run ready "$D2"
  ready_ok 2 && is_log "updateRefs pr-open ready review"
}
t_ready_takes_the_project_before_or_after_the_commit() {
  run ready -R org/app "$D2"; ready_ok 2
}
t_ready_outside_a_repository_asks_for_the_name() {
  run ready "$D2"; code 1 && has "this folder is not a GitHub repository." && is_log ""
}
t_ready_needs_the_name_after_the_flag() { run ready "$D2" -R; code 1 && is_log ""; }
t_release_takes_the_project_from_the_current_folder() {
  rel_world; echo org/app >"$FAKE/folder"; run release v1.2.3
  code 0 && has "  ok  the public files of v1.2.3 are in app-v1.2.3" && [ -d "$FAKE/cwd/app-v1.2.3" ] && is_log ""
}
t_release_takes_a_fork_for_its_parent() {
  rel_world; run release v1.2.3 -R bob/app
  code 0 && has "app-v1.2.3" && is_log ""
}
t_release_outside_a_repository_asks_for_the_name() {
  rel_world; run release v1.2.3; code 1 && has "this folder is not a GitHub repository." && is_log ""
}

# ---------- ready: step 1, the arguments ----------

t_ready_needs_a_commit() {
  run ready -R org/app
  code 1 && said "tell which commit was checked." 'For example: gh bot-flow ready $(git rev-parse HEAD)' && is_log ""
}
t_ready_refuses_what_is_not_a_commit_name() {
  local c
  for c in xyz abcdef g123456 0123456789abcdef0123456789abcdef012345678 'abc 1234' '--1234567'; do
    rdy "$c"; code 1 && is_log "" || { echo "# for $c"; return 1; }
  done
}
t_ready_takes_a_short_and_a_long_name_of_the_commit() {
  rdy "${D2:0:7}"; ready_ok 2 && eq "$(fb bot-flow-pr)" "$D2" || return 1
}
t_ready_takes_the_full_name_of_the_commit() { rdy "$D2"; ready_ok 2 && eq "$(fb bot-flow-pr)" "$D2"; }
t_ready_refuses_two_commits() { run ready "$D1" "$D2" -R org/app; code 1 && is_log ""; }

# ---------- ready: step 2, the fork ----------

t_ready_needs_a_fork() { rm "$FAKE/fork"; rdy "$D2"; code 1 && has "bob has no fork of org/app." && is_log ""; }
t_ready_refuses_a_fork_of_another_project() {
  echo other/app >"$FAKE/fork"; rdy "$D2"; code 1 && has "bob has no fork of org/app." && is_log ""
}
t_ready_refuses_a_repository_that_is_not_a_fork() {
  echo - >"$FAKE/fork"; rdy "$D2"; code 1 && has "bob has no fork of org/app." && is_log ""
}
t_ready_names_the_account_that_has_no_fork() {
  echo eva >"$FAKE/me"; rm "$FAKE/fork"; rdy "$D2"; code 1 && has "eva has no fork of org/app." && is_log ""
}

# ---------- ready: steps 3 and 4, the commit ----------

t_ready_needs_the_commit_in_the_fork() {
  local x
  x=$(mk "Stray" "$BASE" stray.txt=s)
  rdy "$x"; code 1 && said "bob/app does not have the commit $x." "Push it first: git push origin dev" && is_log "" || return 1
  rdy "${x:0:7}"; code 1 && said "bob/app does not have the commit ${x:0:7}." && is_log ""
}
t_ready_refuses_a_commit_that_does_not_exist() {
  rdy 0123456789abcdef0123456789abcdef01234567
  code 1 && has "bob/app does not have the commit 0123456789abcdef0123456789abcdef01234567." && is_log ""
}
t_ready_refuses_a_commit_that_lacks_one_of_the_main_branch() {
  local x
  x=$(mk "Main moves" "$BASE" m.txt=m); fm main "$x"
  rdy "$D2"
  code 1 && said "${D2:0:7} lacks 1 commit of main." \
    "Take them, and have the result checked again: git pull --no-rebase --no-edit https://github.com/org/app.git main && git push origin dev" && is_log ""
}
t_ready_counts_the_commits_that_it_lacks() {
  local x
  x=$(many 3 "$BASE" Main y); fm main "$x"
  rdy "$D2"; code 1 && has "${D2:0:7} lacks 3 commits of main." && is_log ""
}
t_ready_tells_what_it_lacks_before_it_says_nothing_is_new() {
  local x
  x=$(mk "Main moves" "$BASE" m.txt=m); fm main "$x"
  rdy "$BASE"; code 1 && has "${BASE:0:7} lacks 1 commit of main." && is_log ""
}
t_ready_refuses_a_commit_with_nothing_new() {
  rdy "$BASE"; code 1 && has "${BASE:0:7} has nothing that main lacks." && is_log ""
}
t_ready_refuses_a_commit_that_the_main_branch_has() {
  fm main "$D1"; fm push main "$D1"
  rdy "$D1"; code 1 && has "${D1:0:7} has nothing that main lacks." && is_log ""
}

# ---------- ready: step 5, the pull requests ----------

t_ready_does_every_step() {
  rdy "$D2"
  ready_ok 2 && said "  ok  #2 is open as a draft" && is_log "updateRefs pr-open ready review" &&
    grep -qx "updateRefs bot-flow-pr $ZERO $D2" "$FAKE/log" && grep -qx "pr-open 2 draft=true" "$FAKE/log" &&
    grep -qx "review 2 rolf" "$FAKE/log" && grep -qx "assign 2 rolf" "$FAKE/log" &&
    eq "$(fb bot-flow-pr)" "$D2" && eq "$(prf 2 .head.label)" bob:bot-flow-pr && eq "$(prf 2 .base.ref)" main
}
t_ready_ends_with_the_ok_line_and_the_link() {
  rdy "$D2"; code 0 && eq "$(tail -n 2 <<<"$OUT")" "  ok  the pull request is ready
  $URL/2"
}
t_ready_refuses_when_a_pull_request_comes_from_dev() {
  local n
  n=$(fm open-pr dev "$D2" false "Mine" "text")
  rdy "$D2"
  code 1 && said "the pull request #$n comes from dev, as in versions before 0.27.0." \
    "It has to be accepted or closed first: $URL/$n" && is_log ""
}
t_ready_refuses_a_draft_from_dev_too() {
  local n
  n=$(fm open-pr dev "$D1" true "Mine" "text")
  rdy "$D2"; code 1 && has "the pull request #$n comes from dev" && is_log ""
}
t_ready_does_not_mind_a_closed_pull_request_from_dev() {
  local n
  n=$(fm open-pr dev "$D2" false "Mine" "text"); fm close "$n"
  rdy "$D2"; ready_ok 3
}
t_ready_says_when_it_is_ready_already() {
  rdy "$D2"; ready_ok 2 || return 1
  mark; rdy "$D2"
  code 0 && has "It is ready already: $URL/2" && since_is "" && eq "$(nlog ready)" 1 && eq "$(nlog review)" 1
}
# ready_once: the pull request 2 is ready, with its review asked.
ready_once() { rdy "$D2"; ready_ok 2; }
t_ready_already_with_green_checks_changes_nothing() {
  ready_once || return 1
  chk "$GREEN"; mark; rdy "$D2"
  code 0 && eq "$(tail -n 1 <<<"$OUT")" "It is ready already: $URL/2" && since_is "" && eq "$(prf 2 .draft)" false
}
t_ready_already_asks_the_review_when_nobody_was_asked() {
  ready_once || return 1
  fm pr-set 2 '.requested_reviewers = [] | .assignees = []'
  chk "$GREEN"; mark; rdy "$D2"
  code 0 && since_is "review" && grep -qx "review 2 rolf" "$FAKE/log" && grep -qx "assign 2 rolf" "$FAKE/log" &&
    eq "$(tail -n 1 <<<"$OUT")" "It is ready already: $URL/2"
}
t_ready_already_asks_nobody_when_a_person_is_assigned() {
  ready_once || return 1
  fm pr-set 2 '.requested_reviewers = [] | .assignees = [{login: "eva"}]'
  chk "$GREEN"; mark; rdy "$D2"
  code 0 && since_is "" && has "It is ready already: $URL/2"
}
t_ready_already_asks_nobody_when_a_person_is_asked() {
  ready_once || return 1
  fm pr-set 2 '.requested_reviewers = [{login: "eva"}] | .assignees = []'
  chk "$GREEN"; mark; rdy "$D2"
  code 0 && since_is "" && has "It is ready already: $URL/2"
}
t_ready_already_asks_nobody_when_a_review_was_given() {
  ready_once || return 1
  fm pr-set 2 '.requested_reviewers = [] | .assignees = []'
  echo '[{"number":2,"user":{"login":"rolf"},"state":"COMMENTED"}]' >"$FAKE/reviews.json"
  chk "$GREEN"; mark; rdy "$D2"
  code 0 && since_is "" && has "It is ready already: $URL/2"
}
t_ready_already_with_a_red_check_makes_a_draft() {
  ready_once || return 1
  chk "$RED"; mark; rdy "$D2"
  code 1 && said "a check did not pass: unit (failure)" "The pull request stays a draft: $URL/2" && is_draft 2 &&
    since_is "convert-to-draft" && hasnt "It is ready already"
}
t_ready_already_with_a_red_check_goes_on_after_the_check_is_green() {
  ready_once || return 1
  chk "$RED"; rdy "$D2"; code 1 || return 1
  chk "$GREEN"; mark; rdy "$D2"
  ready_ok 2 && since_is "ready" && eq "$(nlog review)" 1
}
t_ready_already_on_a_plan_without_drafts_stays_open_while_a_check_is_red() {
  : >"$FAKE/no-drafts"; ready_once || return 1
  chk "$RED"; mark; rdy "$D2"
  code 1 && said "a check did not pass: unit (failure)" "This plan of GitHub has no drafts, so the pull request stays open: $URL/2" &&
    eq "$(prf 2 '[.state, .draft] | join(" ")')" "open false" && since_is "" || return 1
  chk "$RED"; rdy "$D2"
  code 1 && has "a check did not pass: unit (failure)" && hasnt "It is ready already" && since_is "" || return 1
  chk "$GREEN"; rdy "$D2"
  code 0 && has "It is ready already: $URL/2" && since_is ""
}
t_ready_already_waits_for_a_check_that_still_runs() {
  ready_once || return 1
  chk "$BUSY" "$BUSY" "$GREEN"; mark; rdy "$D2"
  code 0 && has "It is ready already: $URL/2" && since_is "" && [ "$(cat "$FAKE/checks.reads")" -ge 3 ]
}
t_ready_already_with_a_check_that_runs_too_long_makes_a_draft() {
  ready_once || return 1
  chk "$BUSY"; echo 60 >"$FAKE/tick"; mark; rdy "$D2"
  code 1 && said "the checks still run after 20 minutes." "Run the same command again: $URL/2" && is_draft 2 && since_is "convert-to-draft"
}
t_ready_already_without_a_check_goes_on_when_the_project_has_none() {
  setting "needs_checks = false"; ready_once || return 1
  chk '[]'; echo 60 >"$FAKE/tick"; local s0; s0=$(spent); mark; rdy "$D2"
  code 0 && has "It is ready already: $URL/2" && since_is "" && [ $(($(spent) - s0)) -ge 120 ]
}
t_ready_already_without_a_check_makes_a_draft_when_the_project_needs_checks() {
  ready_once || return 1
  chk '[]'; echo 60 >"$FAKE/tick"; mark; rdy "$D2"
  code 1 && said "no check ran on ${D2:0:7}." "The pull request stays a draft: $URL/2" && is_draft 2 && since_is "convert-to-draft"
}
t_ready_already_does_not_look_at_the_pace_but_looks_at_the_checks() {
  ready_once || return 1
  fm merge 2026-12-21T11:59:00Z rolf; chk "$RED"; mark; rdy "$D2"
  code 1 && has "a check did not pass: unit (failure)" && is_draft 2
}
t_ready_already_with_a_commit_that_came_while_it_looked_makes_a_draft() {
  rdy "$D1"; ready_ok 2 || return 1
  chk "$GREEN"; echo "push bot-flow-pr $D2" >"$FAKE/ev-checks"; mark; rdy "$D1"
  code 1 && has "#2 changed just now." && is_draft 2 && hasnt "It is ready already"
}
t_a_pull_request_marked_ready_while_it_waits_is_a_draft_again_when_a_check_fails() {
  chk "$BUSY" "$RED"; echo "pr-set 2 .draft=false" >"$FAKE/ev-checks"
  rdy "$D2"; code 1 && said "a check did not pass: unit (failure)" "The pull request stays a draft: $URL/2" && is_draft 2
}
t_a_pull_request_that_took_another_commit_while_it_waits_is_left_alone() {
  chk "$BUSY" "$RED"; printf '%s\n' "push bot-flow-pr $D2" "pr-set 2 .draft=false" >"$FAKE/ev-checks"
  rdy "$D1"; code 1 && has "#2 changed just now." && eq "$(prf 2 .draft)" false && [ "$(nlog convert-to-draft)" = 0 ]
}
t_a_pull_request_closed_while_it_waits_is_not_called_a_draft() {
  chk "$BUSY" "$RED"; echo "close 2" >"$FAKE/ev-checks"
  rdy "$D2"; code 1 && has "#2 changed just now." && hasnt "stays a draft"
}
t_a_pull_request_from_the_same_branch_name_of_another_account_is_not_mine() {
  local n
  n=$(fm open-pr bot-flow-pr "$D1" false "Theirs" "text" eve)
  fm pr-set "$n" '.head.label = "eve:bot-flow-pr" | .head.repo.full_name = "eve/app"'
  rdy "$D2"; code 0 && eq "$(prf "$n" '[.state, .title, .draft] | join(" ")')" "open Theirs false" && has "  $URL/$((n + 1))"
}
t_a_job_that_shows_up_after_the_others_ended_is_waited_for() {
  local late='[{"name":"check","status":"completed","conclusion":"success"},{"name":"deploy","status":"queued","conclusion":null}]'
  chk "$GREEN" "$late" "${late/\"queued\",\"conclusion\":null/\"completed\",\"conclusion\":\"failure\"}"
  rdy "$D2"; code 1 && has "a check did not pass: deploy (failure)" && is_draft 2 && no_ready
}
t_an_old_status_on_the_second_page_counts() {
  status_seq "$(jq -nc '[range(0; 150) | {context: "s\(.)", state: (if . == 140 then "failure" else "success" end)}]')"
  rdy "$D2"; code 1 && has "a check did not pass: s140 (failure)" && no_ready
}
t_the_name_of_a_check_has_no_control_characters() {
  chk "$(jq -nc '[{name: "bad\u001b[31m\u0007name", status: "completed", conclusion: "failure"}]')"
  rdy "$D2"; code 1 && has "a check did not pass: bad[31mname (failure)"
}
t_the_review_is_asked_before_the_assignment() {
  rdy "$D2"; ready_ok 2 && eq "$(grep -E '^(review|assign) ' "$FAKE/log" | cut -d' ' -f1 | tr '\n' ' ')" "review assign "
}
# ---------- ready: a commit on bot-flow-pr that the new commit lacks (#50) ----------

t_ready_does_not_drop_a_commit_made_only_on_bot_flow_pr() {
  chk "$RED"; rdy "$D1"; code 1 && is_draft 2 || return 1
  local h
  h=$(mk "Fix by hand" "$D1" h.txt=h); fm push bot-flow-pr "$h"
  chk "$GREEN"; mark; rdy "$D2"
  code 1 && said "bot-flow-pr of bob/app has commits that ${D2:0:7} lacks: ${h:0:7}" \
    "Take them into dev first: git fetch origin bot-flow-pr && git merge origin/bot-flow-pr" \
    "If they are old versions of commits that dev has now, close #2 and run this again." &&
    since_is "" && eq "$(fb bot-flow-pr)" "$h" && is_draft 2
}
t_ready_does_not_replace_a_ready_pull_request_that_has_a_commit_made_by_hand() {
  rdy "$D1"; ready_ok 2 || return 1
  local h
  h=$(mk "Fix by hand" "$D1" h.txt=h); fm push bot-flow-pr "$h"
  mark; rdy "$D2"
  code 1 && has "bot-flow-pr of bob/app has commits that ${D2:0:7} lacks" && since_is "" && eq "$(prf 2 .draft)" false
}
t_ready_takes_a_commit_that_holds_the_one_made_by_hand() {
  chk "$RED"; rdy "$D1"; code 1 || return 1
  local h e
  h=$(mk "Fix by hand" "$D1" h.txt=h); fm push bot-flow-pr "$h"
  e=$(mk "Merge the fix" "$D2,$h" h.txt=h); fm push dev "$e"
  chk "$GREEN"; rdy "$e"; ready_ok 2 && eq "$(fb bot-flow-pr)" "$e"
}
t_ready_opens_a_new_pull_request_after_the_agent_closed_the_old_one() {
  chk "$RED"; rdy "$D1"; code 1 || return 1
  local h
  h=$(mk "Old version" "$D1" h.txt=h); fm push bot-flow-pr "$h"
  fm close 2; chk "$GREEN"; rdy "$D2"; ready_ok 3 && grep -qx "updateRefs bot-flow-pr $h $D2" "$FAKE/log"
}
# "Update branch" of GitHub, or a resolution of a conflict on its page, puts a merge on the branch. A
# merge can hold changes of its own, so it is taken into dev like any other commit.
t_ready_does_not_drop_a_merge_on_bot_flow_pr() {
  chk "$RED"; rdy "$D1"; code 1 || return 1
  local x m e
  x=$(mk "Main moves" "$BASE" m.txt=m); fm main "$x"
  m=$(mk "Merge main" "$D1,$x" m.txt=m fix.txt=by-hand); fm push bot-flow-pr "$m"
  e=$(mk "Merge main into dev" "$D2,$x" m.txt=m); fm push dev "$e"
  chk "$GREEN"; mark; rdy "$e"; code 1 && has "commits that ${e:0:7} lacks: ${m:0:7}" && since_is "" || return 1
  e=$(mk "Merge the branch" "$e,$m" m.txt=m fix.txt=by-hand); fm push dev "$e"
  rdy "$e"; ready_ok 2 && eq "$(fb bot-flow-pr)" "$e"
}
t_a_failed_compare_of_the_branch_stops_before_any_change() {
  chk "$RED"; rdy "$D1"; code 1 || return 1
  : >"$FAKE/compare-fail"; chk "$GREEN"; mark; rdy "$D2"
  code 1 && has "could not compare bot-flow-pr of bob/app with ${D2:0:7}." && since_is "" && eq "$(fb bot-flow-pr)" "$D1"
}

# ---------- ready: a check that shows up late (#51) ----------

LATE='[{"name":"check","status":"completed","conclusion":"success"},{"name":"late","status":"completed","conclusion":"failure"}]'
t_a_check_that_shows_up_a_while_after_the_others_ended_is_seen() {
  chk "$GREEN" "$GREEN" "$LATE"
  rdy "$D2"; code 1 && has "a check did not pass: late (failure)" && is_draft 2 && no_ready
}
t_the_late_wait_starts_when_the_checks_end() {
  chk "$BUSY" "$BUSY" "$BUSY" "$GREEN" "$GREEN" "$LATE"
  rdy "$D2"; code 1 && has "a check did not pass: late (failure)" && no_ready
}
t_no_wait_for_late_checks_when_the_setting_is_0() {
  setting "seconds_for_late_checks = 0"; chk "$GREEN" "$GREEN" "$LATE"
  rdy "$D2"; ready_ok 2
}
t_the_wait_for_late_checks_has_the_seconds_of_the_settings() {
  setting "seconds_for_late_checks = 120"; chk "$GREEN" "$GREEN" "$GREEN" "$GREEN" "$LATE"
  rdy "$D2"; code 1 && has "a check did not pass: late (failure)"
}

# ---------- ready: guards (#55) ----------

t_ready_finds_its_pull_request_on_a_later_page() {
  chk "$RED"; rdy "$D2"; code 1 || return 1
  at 2026-12-21T13:00:00Z
  jq --arg t 2026-12-21T13:00:00Z '. + [range(3; 123) as $n | .[0] | .number = $n | .state = "open"
    | .draft = false | .head.ref = "topic-\($n)" | .head.label = "org:topic-\($n)" | .head.repo.full_name = "org/app"
    | .html_url = "https://github.com/org/app/pull/\($n)" | .node_id = "PR_\($n)" | .updated_at = $t]' \
    "$FAKE/pulls.json" >"$FAKE/p.tmp" && mv "$FAKE/p.tmp" "$FAKE/pulls.json"
  chk "$GREEN"; rdy "$D2"; ready_ok 2 && eq "$(nlog pr-open)" 1
}
t_ready_refuses_a_branch_whose_name_looks_like_the_commit() {
  fm push abcdef1 "$D2"
  rdy abcdef1; code 1 && has "bob/app does not have the commit abcdef1." && is_log ""
}
t_a_draft_marked_ready_before_the_move_is_a_draft_again() {
  chk "$RED"; rdy "$D1"; code 1 || return 1
  echo "pr-set 2 .draft=false" >"$FAKE/ev-after-branch-read"
  chk "$GREEN"; mark; rdy "$D2"
  ready_ok 2 && [ "$(tail -n +$((MARK + 1)) "$FAKE/log" | grep -c '^convert-to-draft')" = 1 ]
}
t_a_refused_draft_that_is_not_about_the_plan_stops_before_the_move() {
  rdy "$D1"; ready_ok 2 || return 1
  : >"$FAKE/draft-fails"; mark; rdy "$D2"
  code 1 && has "could not make #2 a draft" && eq "$(fb bot-flow-pr)" "$D1" && since_is "" && eq "$(prf 2 .draft)" false
}
# The folder of the last checks has the files that the mirror publishes only when the project publishes
# with the version of the installed extension (#53).
pin_mirror() { printf '      - uses: rolfsimoes/gh-bot-flow/mirror-tree@%s\n' "$1" >"$FAKE/mirror-yml"; }
t_release_goes_on_when_the_mirror_has_the_installed_version() {
  rel_world; pin_mirror "v$(cat "$ROOT/VERSION")"; rls v1.2.3
  code 0 && has "  ok  the public files of v1.2.3 are in app-v1.2.3"
}
t_release_refuses_a_mirror_of_an_older_version() {
  rel_world; pin_mirror v0.1.0; rls v1.2.3
  code 1 && said "org/app publishes with bot-flow v0.1.0, and this extension is v$(cat "$ROOT/VERSION")." \
    "The project takes v$(cat "$ROOT/VERSION") first, in a pull request." && [ -z "$(ls -A "$FAKE/cwd")" ] && is_log ""
}
t_release_refuses_a_mirror_of_a_newer_version() {
  rel_world; pin_mirror v99.0.0; rls v1.2.3
  code 1 && said "org/app publishes with bot-flow v99.0.0, and this extension is v$(cat "$ROOT/VERSION")." \
    "Update the extension: gh extension upgrade bot-flow" && [ -z "$(ls -A "$FAKE/cwd")" ]
}

t_release_stops_when_mirror_yml_cannot_be_read() {
  rel_world; echo 500 >"$FAKE/mirror-fail"; rls v1.2.3
  code 1 && has "could not read .github/workflows/mirror.yml of org/app." && hasnt "has no mirror" && is_log ""
}
t_release_takes_the_pin_of_the_line_in_use_not_of_a_comment() {
  rel_world
  printf '%s\n' "      # - uses: rolfsimoes/gh-bot-flow/mirror-tree@v0.1.0" \
    "      - uses: rolfsimoes/gh-bot-flow/mirror-tree@v$(cat "$ROOT/VERSION")" >"$FAKE/mirror-yml"
  rls v1.2.3; code 0
}
t_release_does_not_read_the_settings() {
  rel_world; setting "oops"; echo 500 >"$FAKE/settings-fail"; rls v1.2.3; code 0
}
t_release_works_when_git_dir_points_elsewhere() {
  rel_world; GIT_DIR=$FAKE/org.git rls v1.2.3
  code 0 && has "  ok  the public files of v1.2.3 are in app-v1.2.3"
}

# ---------- ready: a hotfix branch ----------

hotfix() { HF=$(mk "Fix the bug" "$BASE" fix.txt=f); fm push hotfix/bug "$HF"; }
t_ready_opens_a_pull_request_from_a_hotfix_branch() {
  hotfix; rdy hotfix/bug
  ready_ok 2 && is_log "updateRefs pr-open ready review" && eq "$(prf 2 .head.label)" "bob:bot-flow-hotfix/bug" &&
    eq "$(fb bot-flow-hotfix/bug)" "$HF" && eq "$(fb bot-flow-pr)" none && eq "$(prf 2 .title)" "Fix the bug"
}
t_a_hotfix_goes_beside_the_pull_request_that_waits() {
  rdy "$D2"; ready_ok 2 || return 1
  hotfix; mark; rdy hotfix/bug
  ready_ok 3 && since_is "updateRefs pr-open ready review" && eq "$(prf 2 '[.state, .draft, .head.sha] | join(" ")')" "open false $D2"
}
t_a_hotfix_must_hold_the_main_branch() {
  local x
  x=$(mk "Main moves" "$BASE" m.txt=m); fm main "$x"; hotfix
  rdy hotfix/bug; code 1 && has "${HF:0:7} lacks 1 commit of main." &&
    has "git pull --no-rebase --no-edit https://github.com/org/app.git main && git push origin hotfix/bug" && is_log ""
}
# The agent's branch is read once; ready never writes to it.
t_a_hotfix_branch_that_moves_while_it_runs_is_left_as_it_is() {
  hotfix
  local h2
  h2=$(mk "Fix the bug better" "$HF" fix.txt=g)
  echo "push hotfix/bug $h2" >"$FAKE/ev-after-hotfix-read"
  rdy hotfix/bug; ready_ok 2 && eq "$(fb hotfix/bug)" "$h2" && eq "$(fb bot-flow-hotfix/bug)" "$HF" &&
    eq "$(prf 2 .head.sha)" "$HF"
}
t_a_hotfix_name_is_the_whole_name_of_the_branch() {
  hotfix; rdy hotfix/bu; code 1 && has "bob/app has no branch hotfix/bu." && is_log ""
}
t_new_work_does_not_ask_again_when_someone_is_assigned() {
  rdy "$D1"; ready_ok 2 || return 1
  fm pr-set 2 '.requested_reviewers = [] | .assignees = [{login: "rolf"}]'
  mark; rdy "$D2"; ready_ok 2 && ! tail -n +$((MARK + 1)) "$FAKE/log" | grep -q '^review'
}
t_a_hotfix_branch_that_does_not_exist_is_refused() {
  rdy hotfix/nope; code 1 && said "bob/app has no branch hotfix/nope." "Push it first: git push origin hotfix/nope" && is_log ""
}
t_a_hotfix_name_that_is_no_branch_name_is_refused() {
  local n
  for n in "hotfix/" "hotfix/a b" "hotfix/../x" "hotfix/-x"; do
    rdy "$n"; code 1 && has "is not a commit, nor a branch hotfix/NAME" && is_log "" || { echo "# for $n"; return 1; }
  done
}
t_a_hotfix_run_again_is_ready_already() {
  hotfix; rdy hotfix/bug; ready_ok 2 || return 1
  mark; rdy hotfix/bug; code 0 && has "It is ready already: $URL/2" && since_is ""
}
t_a_hotfix_takes_a_new_commit_of_its_branch() {
  hotfix; rdy hotfix/bug; ready_ok 2 || return 1
  local h2
  h2=$(mk "Fix the bug better" "$HF" fix.txt=g); fm push hotfix/bug "$h2"
  # A push to the agent's branch does not reach the pull request that waits (#61).
  eq "$(prf 2 '[.draft, .head.sha] | join(" ")')" "false $HF" || return 1
  chk "$RED"; mark; rdy hotfix/bug
  code 1 && has "a check did not pass: unit (failure)" && is_draft 2 && since_is "convert-to-draft updateRefs pr-edit" &&
    eq "$(fb bot-flow-hotfix/bug)" "$h2" || return 1
  chk "$GREEN"; rdy hotfix/bug; ready_ok 2
}
t_a_hotfix_does_not_touch_dev_or_bot_flow_pr() {
  fm push bot-flow-pr "$D1"; hotfix; rdy hotfix/bug
  ready_ok 2 && eq "$(fb bot-flow-pr)" "$D1" && eq "$(fb dev)" "$D2" && eq "$(fb hotfix/bug)" "$HF"
}
t_a_hand_commit_on_the_copy_of_a_hotfix_is_not_dropped() {
  chk "$RED"; hotfix; rdy hotfix/bug; code 1 || return 1
  local h
  h=$(mk "By hand" "$HF" hand.txt=h); fm push bot-flow-hotfix/bug "$h"
  chk "$GREEN"; mark; rdy hotfix/bug
  code 1 && has "bot-flow-hotfix/bug of bob/app has commits that ${HF:0:7} lacks: ${h:0:7}" &&
    has "Take them into hotfix/bug first" && since_is ""
}

# ---------- ready: one run at a time (#52) ----------

# lock_at TIME: a lock of another run of ready, made at TIME.
lock_at() {
  local c
  c=$(GIT_COMMITTER_DATE="$1" G commit-tree "$BASE^{tree}" -m "bot-flow ready lock")
  G update-ref refs/objects/lock "$c"
  fm push bot-flow-lock "$c"
  LOCK=$c
}
t_ready_stops_while_another_run_holds_the_lock() {
  lock_at 2026-12-21T11:59:00Z; rdy "$D2"
  code 1 && said "another run of ready goes on for org/app since 2026-12-21 11:59 UTC." \
    "When no run goes on, delete its lock: git push origin --delete bot-flow-lock" &&
    is_log "" && eq "$(fb bot-flow-lock)" "$LOCK"
}
t_ready_takes_over_a_lock_that_is_older_than_a_run_can_be() {
  lock_at 2026-12-21T11:00:00Z; rdy "$D2"
  ready_ok 2 && eq "$(fb bot-flow-lock)" none
}
# The longest a run can take by the defaults: 120 s for a first check, 20 minutes, 60 s, 10 looks of 10 s.
t_a_lock_of_exactly_the_longest_run_is_not_taken_over() {
  lock_at 2026-12-21T11:35:20Z; rdy "$D2"; code 1 && has "another run of ready goes on" && eq "$(fb bot-flow-lock)" "$LOCK"
}
t_a_lock_one_second_older_than_the_longest_run_is_taken_over() {
  lock_at 2026-12-21T11:35:19Z; rdy "$D2"; ready_ok 2 && eq "$(fb bot-flow-lock)" none
}
t_ready_takes_its_own_lock_when_the_answer_was_lost() {
  # The lock is made, but GitHub's answer is lost: the run finds its own commit there and goes on.
  : >"$FAKE/lock-answer-lost"; rdy "$D2"; ready_ok 2 && eq "$(fb bot-flow-lock)" none
}
t_ready_waits_for_an_expected_check_with_spaces_in_its_name() {
  setting "seconds_for_late_checks = 0"
  echo '[{"name":"test (ubuntu, 3.12)","status":"completed","conclusion":"success"}]' >"$FAKE/checks-of-$BASE"
  chk "$GREEN" "$GREEN" '[{"name":"check","status":"completed","conclusion":"success"},{"name":"test (ubuntu, 3.12)","status":"completed","conclusion":"failure"}]'
  rdy "$D2"; code 1 && has "a check did not pass: test (ubuntu, 3.12) (failure)"
}
t_an_expected_check_with_spaces_that_passes_gives_no_note() {
  setting "seconds_for_late_checks = 0"
  echo '[{"name":"test (ubuntu, 3.12)","status":"completed","conclusion":"success"}]' >"$FAKE/checks-of-$BASE"
  chk '[{"name":"check","status":"completed","conclusion":"success"},{"name":"test (ubuntu, 3.12)","status":"completed","conclusion":"success"}]'
  rdy "$D2"; ready_ok 2 && hasnt "NOTE" && [ "$(spent)" -lt 120 ]
}
t_a_project_with_no_checks_still_waits_for_an_expected_one() {
  setting "needs_checks = false" "seconds_for_late_checks = 0"
  echo '[{"name":"deploy","status":"completed","conclusion":"success"}]' >"$FAKE/checks-of-$BASE"
  chk '[]' '[]' '[]' '[]' '[]' "$DEPLOY_RED"
  rdy "$D2"; code 1 && has "a check did not pass: deploy (failure)"
}
t_ready_does_not_take_over_a_lock_when_the_checks_have_no_limit() {
  setting "minutes_for_checks = 0"; lock_at 2026-12-20T11:00:00Z; rdy "$D2"
  code 1 && has "git push origin --delete bot-flow-lock" && is_log "" && eq "$(fb bot-flow-lock)" "$LOCK"
}
t_ready_frees_its_lock_at_the_end() {
  rdy "$D2"; ready_ok 2 && eq "$(fb bot-flow-lock)" none && [ "$(grep -c '^lock ' "$FAKE/log")" = 2 ]
}
t_ready_frees_its_lock_after_a_stop() {
  chk "$RED"; rdy "$D2"; code 1 && eq "$(fb bot-flow-lock)" none || return 1
  local x
  x=$(mk "Main moves" "$BASE" m.txt=m); fm main "$x"
  rdy "$D2"; code 1 && has "lacks 1 commit" && eq "$(fb bot-flow-lock)" none
}
t_a_hotfix_takes_the_same_lock() {
  lock_at 2026-12-21T11:59:00Z; hotfix; rdy hotfix/bug
  code 1 && has "another run of ready goes on" && is_log ""
}

# ---------- ready: the checks of the last merged pull request (#60) ----------

DEPLOY_OK='[{"name":"check","status":"completed","conclusion":"success"},{"name":"deploy","status":"completed","conclusion":"success"}]'
DEPLOY_RED='[{"name":"check","status":"completed","conclusion":"success"},{"name":"deploy","status":"completed","conclusion":"failure"}]'
t_ready_waits_for_a_check_that_ran_on_the_last_merged_pull_request() {
  setting "seconds_for_late_checks = 0"
  echo '[{"name":"deploy","status":"completed","conclusion":"success"}]' >"$FAKE/checks-of-$BASE"
  chk "$GREEN" "$GREEN" "$GREEN" "$DEPLOY_RED"
  rdy "$D2"; code 1 && has "a check did not pass: deploy (failure)" && is_draft 2 && no_ready
}
t_ready_goes_on_when_the_expected_check_passes() {
  setting "seconds_for_late_checks = 0"
  echo '[{"name":"deploy","status":"completed","conclusion":"success"}]' >"$FAKE/checks-of-$BASE"
  chk "$GREEN" "$GREEN" "$DEPLOY_OK"
  rdy "$D2"; ready_ok 2
}
t_a_check_that_does_not_come_gives_a_note_after_the_minutes_of_the_checks() {
  setting "seconds_for_late_checks = 0" "minutes_for_checks = 2"
  echo '[{"name":"deploy","status":"completed","conclusion":"success"}]' >"$FAKE/checks-of-$BASE"
  chk "$GREEN"
  rdy "$D2"; ready_ok 2 && has "  NOTE: deploy ran on #1 and not on ${D2:0:7}." && [ "$(spent)" -ge 120 ]
}

t_ready_adds_new_work_to_the_pull_request_that_waits() {
  rdy "$D1"; ready_ok 2 || return 1
  mark; chk "$GREEN"; rdy "$D2"
  ready_ok 2 && since_is "convert-to-draft updateRefs pr-edit ready" &&
    grep -qx "updateRefs bot-flow-pr $D1 $D2" "$FAKE/log" && eq "$(fb bot-flow-pr)" "$D2" &&
    eq "$(nlog review)" 1 && eq "$(open_count)" 1
}
t_a_pull_request_with_new_work_stays_a_draft_when_a_check_fails() {
  rdy "$D1"; ready_ok 2 || return 1
  chk "$RED"; rdy "$D2"
  code 1 && has "a check did not pass: unit (failure)" && is_draft 2 && eq "$(fb bot-flow-pr)" "$D2"
}
t_ready_goes_on_with_a_draft_that_waits() {
  chk "$RED"; rdy "$D2"; code 1 && is_draft 2 || return 1
  chk "$GREEN"; mark; rdy "$D2"
  ready_ok 2 && since_is "ready review" && eq "$(nlog pr-open)" 1 && eq "$(open_count)" 1
}
t_ready_goes_on_with_a_draft_that_has_another_commit() {
  chk "$RED"; rdy "$D1"; code 1 && is_draft 2 || return 1
  chk "$GREEN"; mark; rdy "$D2"
  ready_ok 2 && since_is "updateRefs pr-edit ready review" && eq "$(fb bot-flow-pr)" "$D2" && eq "$(open_count)" 1
}
t_ready_opens_a_new_pull_request_after_the_owner_accepted_the_old_one() {
  rdy "$D1"; ready_ok 2 || return 1
  local m d3
  fm pr-set 2 '.state = "closed" | .merged_at = "2026-12-20T08:00:00Z" | .merged_by = {login: "rolf", type: "User"}'
  m=$(mk "Squash of one" "$BASE" one.txt=one); fm main "$m"; fm push main "$m"
  d3=$(mk "Add three" "$m" three.txt=three); fm push dev "$d3"
  mark; rdy "$d3"
  ready_ok 3 && since_is "updateRefs pr-open ready review" && grep -qx "updateRefs bot-flow-pr $D1 $d3" "$FAKE/log"
}


# ---------- ready: the settings file ----------

bad_setting() {
  setting "$@"; rdy "$D2"
}
# refused_line N TEXT: the file is wrong at line N, which reads TEXT.
refused_line() {
  code 1 && has ".github/bot-flow.toml of org/app, line $1: $2" && is_log ""
}
t_a_settings_file_with_a_key_that_does_not_exist_stops_it() {
  bad_setting "# the limits" "" "speed = 3"; refused_line 3 "speed = 3"
}
t_a_settings_file_with_a_text_for_a_number_stops_it() {
  bad_setting 'minutes_for_checks = "24"'; refused_line 1 'minutes_for_checks = "24"'
}
t_a_settings_file_with_a_decimal_stops_it() { bad_setting 'minutes_for_checks = 2.5'; refused_line 1 'minutes_for_checks = 2.5'; }
t_a_settings_file_with_a_negative_number_stops_it() {
  bad_setting 'seconds_for_late_checks = -1'; refused_line 1 'seconds_for_late_checks = -1'
}
t_a_settings_file_with_a_number_of_six_digits_stops_it() {
  bad_setting 'minutes_for_checks = 100000'; refused_line 1 'minutes_for_checks = 100000'
}
t_a_settings_file_with_a_number_for_a_yes_or_no_stops_it() { bad_setting 'needs_checks = 1'; refused_line 1 'needs_checks = 1'; }
t_a_settings_file_with_a_word_for_a_yes_or_no_stops_it() { bad_setting 'needs_checks = yes'; refused_line 1 'needs_checks = yes'; }
t_a_settings_file_with_a_text_for_a_yes_or_no_stops_it() { bad_setting 'needs_checks = "true"'; refused_line 1 'needs_checks = "true"'; }
t_a_settings_file_with_a_capital_yes_or_no_stops_it() { bad_setting 'needs_checks = True'; refused_line 1 'needs_checks = True'; }
t_a_settings_file_with_a_yes_or_no_for_a_number_stops_it() { bad_setting 'minutes_for_checks = true'; refused_line 1 'minutes_for_checks = true'; }
t_a_settings_file_with_no_value_stops_it() { bad_setting 'seconds_for_late_checks ='; refused_line 1 'seconds_for_late_checks ='; }
t_a_settings_file_with_no_equal_sign_stops_it() { bad_setting 'minutes_for_checks 24'; refused_line 1 'minutes_for_checks 24'; }
t_a_settings_file_with_a_section_stops_it() { bad_setting '[checks]'; refused_line 1 '[checks]'; }
t_a_settings_file_with_a_loose_word_stops_it() { bad_setting 'hello'; refused_line 1 hello; }
t_a_settings_file_with_a_loose_number_stops_it() { bad_setting '24'; refused_line 1 24; }
t_a_settings_file_gives_the_line_without_control_characters() {
  bad_setting "# one" "speed$(printf '\a')$(printf '\033')[31m = 3"; refused_line 2 'speed[31m = 3'
}
t_a_settings_file_counts_the_lines_that_are_comments_or_empty() {
  bad_setting "# a" "" "needs_checks = true" "# b" "" "oops"; refused_line 6 oops
}
t_a_settings_file_that_is_right_is_taken() {
  setting "# The limits of this project." "" "minutes_for_checks = 1 # short" "needs_checks = true # always" \
    "seconds_for_late_checks = 0"
  chk "$BUSY"; echo 60 >"$FAKE/tick"
  rdy "$D2"; code 1 && has "the checks still run after 1 minutes."
}
t_a_settings_file_takes_the_end_of_the_numbers() {
  setting "minutes_for_checks = 0" "needs_checks = false" "seconds_for_late_checks = 99999"
  chk '[]'; rdy "$D2"; code 0 || return 1
}
t_a_failure_to_read_the_settings_stops_it() {
  local c
  for c in 500 403; do
    echo "$c" >"$FAKE/settings-fail"; rdy "$D2"
    code 1 && has "could not read .github/bot-flow.toml of org/app." && is_log "" || { echo "# for $c"; return 1; }
  done
}

# ---------- ready: step 7, the branch ----------

t_ready_makes_the_branch_when_it_does_not_exist() {
  rdy "$D2"; ready_ok 2 && grep -qx "updateRefs bot-flow-pr $ZERO $D2" "$FAKE/log"
}
t_ready_leaves_the_branch_that_is_at_the_commit() {
  fm push bot-flow-pr "$D2"; rdy "$D2"
  ready_ok 2 && is_log "pr-open ready review" && eq "$(fb bot-flow-pr)" "$D2"
}
t_ready_moves_the_branch_that_is_elsewhere() {
  fm push bot-flow-pr "$D1"; rdy "$D2"
  ready_ok 2 && grep -qx "updateRefs bot-flow-pr $D1 $D2" "$FAKE/log" && eq "$(fb bot-flow-pr)" "$D2"
}
t_ready_does_not_touch_dev_or_the_main_branch_of_the_fork() {
  rdy "$D2"; ready_ok 2 && eq "$(fb dev)" "$D2" && eq "$(fb main)" "$BASE"
}
t_a_push_before_the_move_is_not_lost() {
  echo "push bot-flow-pr $D1" >"$FAKE/ev-after-branch-read"
  rdy "$D2"
  code 1 && said "bot-flow-pr of bob/app moved just now, or GitHub refused to move it." "Run this again." &&
    is_log "" && eq "$(fb bot-flow-pr)" "$D1" || return 1
  rdy "$D2"; ready_ok 2 && grep -qx "updateRefs bot-flow-pr $D1 $D2" "$FAKE/log"
}
t_a_push_before_the_move_of_a_branch_that_exists_is_not_lost() {
  fm push bot-flow-pr "$D1"
  local d3
  d3=$(mk "Other work" "$D1" other.txt=o)
  echo "push bot-flow-pr $d3" >"$FAKE/ev-after-branch-read"
  rdy "$D2"
  code 1 && has "moved just now, or GitHub refused to move it." && is_log "" && eq "$(fb bot-flow-pr)" "$d3" || return 1
  rdy "$D2"; ready_ok 2 && eq "$(fb bot-flow-pr)" "$D2"
}
t_a_push_before_the_move_of_a_ready_pull_request_leaves_it_a_draft() {
  rdy "$D1"; ready_ok 2 || return 1
  local d3
  d3=$(mk "Other work" "$D1" other.txt=o)
  echo "push bot-flow-pr $d3" >"$FAKE/ev-after-branch-read"
  mark; rdy "$D2"
  code 1 && has "moved just now, or GitHub refused to move it." && since_is "convert-to-draft" && is_draft 2 &&
    eq "$(fb bot-flow-pr)" "$d3" || return 1
  # The commit that came in is not dropped: it is taken into dev first.
  mark; rdy "$D2"; code 1 && has "commits that ${D2:0:7} lacks: ${d3:0:7}" && since_is "" || return 1
  local e
  e=$(mk "Merge other work" "$D2,$d3" other.txt=o); fm push dev "$e"
  rdy "$e"; ready_ok 2 && eq "$(fb bot-flow-pr)" "$e" && eq "$(nlog ready)" 2 && eq "$(open_count)" 1
}
t_a_push_while_it_waits_for_the_checks_is_not_lost() {
  local d3
  d3=$(mk "Other work" "$D1" other.txt=o)
  echo "push bot-flow-pr $d3" >"$FAKE/ev-checks"
  rdy "$D2"
  code 1 && said "#2 changed just now." "Run this again." && is_draft 2 && no_ready && eq "$(fb bot-flow-pr)" "$d3" || return 1
  rdy "$D2"; code 1 && has "commits that ${D2:0:7} lacks: ${d3:0:7}" || return 1
  local e
  e=$(mk "Merge other work" "$D2,$d3" other.txt=o); fm push dev "$e"
  rdy "$e"; ready_ok 2 && eq "$(fb bot-flow-pr)" "$e" && eq "$(open_count)" 1
}
t_a_push_after_the_pull_request_was_marked_ready_makes_it_a_draft_again() {
  local d3
  d3=$(mk "Other work" "$D1" other.txt=o)
  echo "push bot-flow-pr $d3" >"$FAKE/ev-after-ready"
  rdy "$D2"
  code 1 && said "#2 changed just now." "Run this again." && is_draft 2 && eq "$(nlog ready)" 1 &&
    eq "$(nlog convert-to-draft)" 1 && eq "$(nlog review)" 0 || return 1
  fm push dev "$d3"; rdy "$d3"
  ready_ok 2 && eq "$(nlog review)" 1 && eq "$(open_count)" 1
}
t_the_pull_request_that_is_closed_while_it_waits_is_not_marked_ready() {
  echo "close 2" >"$FAKE/ev-checks"
  rdy "$D2"; code 1 && has "#2 changed just now." && no_ready
}

# ---------- ready: step 8, the pull request ----------

t_the_pull_request_of_one_commit_has_its_subject_as_title_and_text() {
  fm push dev "$D1"; rdy "$D1"
  ready_ok 2 && eq "$(prf 2 .title)" "Add one" && eq "$(prf 2 .body)" "- Add one"
}
t_the_pull_request_of_several_commits_has_the_last_subject_and_a_line_for_each() {
  rdy "$D2"
  ready_ok 2 && eq "$(prf 2 .title)" "Add two (+1 more)" && eq "$(prf 2 .body)" "- Add one
- Add two"
}
t_the_title_counts_all_the_other_commits() {
  local tip
  tip=$(many 5 "$BASE" Work x); fm push dev "$tip"; rdy "$tip"
  ready_ok 2 && eq "$(prf 2 .title)" "Work 5 x (+4 more)" && eq "$(prf 2 .body | sed -n '1p;5p')" "- Work 1 x
- Work 5 x"
}
t_a_merge_commit_is_not_in_the_title_or_the_text() {
  local x w mg e
  x=$(mk "Main moves" "$BASE" m.txt=m); fm main "$x"; fm push main "$x"
  w=$(mk "Work" "$BASE" w.txt=w)
  mg=$(mk "Merge branch main into dev" "$w,$x" w2.txt=w2)
  e=$(mk "After the merge" "$mg" e.txt=e); fm push dev "$e"
  rdy "$e"
  ready_ok 2 && eq "$(prf 2 .title)" "After the merge (+1 more)" && eq "$(prf 2 .body)" "- Work
- After the merge"
}
t_a_merge_commit_at_the_end_is_not_the_title() {
  local x w mg
  x=$(mk "Main moves" "$BASE" m.txt=m); fm main "$x"; fm push main "$x"
  w=$(mk "Work" "$BASE" w.txt=w)
  mg=$(mk "Merge branch main into dev" "$w,$x" w2.txt=w2); fm push dev "$mg"
  rdy "$mg"; ready_ok 2 && eq "$(prf 2 .title)" "Work" && eq "$(prf 2 .body)" "- Work"
}
t_the_title_and_the_text_keep_odd_characters() {
  local s='Fix "quotes", $HOME, `ticks`, 100% & <b> ü \ {x} * end'
  local x
  x=$(mk "$s" "$BASE" o.txt=o); fm push dev "$x"; rdy "$x"
  ready_ok 2 && eq "$(prf 2 .title)" "$s" && eq "$(prf 2 .body)" "- $s"
}
t_a_title_above_the_limit_is_cut_with_dots() {
  local s x
  s=$(printf 'a%.0s' $(seq 1 300))
  x=$(mk "$s" "$BASE" o.txt=o); fm push dev "$x"; rdy "$x"
  ready_ok 2 && eq "$(prf 2 '.title | length')" 256 && eq "$(prf 2 '.title | .[253:]')" "..." &&
    eq "$(prf 2 '.title | .[:253]')" "${s:0:253}"
}
t_a_title_above_the_limit_keeps_the_count_of_the_other_commits() {
  local s x
  s=$(printf 'b%.0s' $(seq 1 300))
  x=$(mk "$s" "$D1" o.txt=o); fm push dev "$x"; rdy "$x"
  ready_ok 2 && eq "$(prf 2 '.title | length')" 256 && eq "$(prf 2 '.title | .[-10:]')" " (+1 more)" &&
    eq "$(prf 2 '.title | .[243:246]')" "..."
}
t_a_text_above_the_limit_is_cut_and_the_title_has_all_the_commits() {
  local tip pad
  pad=$(printf 'p%.0s' $(seq 1 90))
  tip=$(many 700 "$BASE" Commit "$pad"); fm push dev "$tip"; rdy "$tip"
  ready_ok 2 && eq "$(prf 2 '.title | endswith(" (+699 more)")')" true &&
    eq "$(prf 2 '.title | startswith("Commit 700 ")')" true &&
    eq "$(prf 2 '.body | length | . >= 59000 and . <= 60010')" true && eq "$(prf 2 '[.body | split("\n")[] | select(length > 0)] | last')" "- ..." &&
    eq "$(prf 2 '.body | split("\n") | first | startswith("- Commit 1 ")')" true
}
t_the_commits_come_from_all_the_pages() {
  local tip
  tip=$(many 120 "$BASE" Work x); fm push dev "$tip"; rdy "$tip"
  ready_ok 2 && eq "$(prf 2 .title)" "Work 120 x (+119 more)" && eq "$(prf 2 '[.body | split("\n")[] | select(length > 0)] | length')" 120
}
t_the_title_and_the_text_follow_the_branch_when_they_were_made_here() {
  chk "$RED"; rdy "$D1"; code 1 || return 1
  chk "$GREEN"; mark; rdy "$D2"
  ready_ok 2 && eq "$(prf 2 .title)" "Add two (+1 more)" && eq "$(prf 2 .body)" "- Add one
- Add two" && since_is "updateRefs pr-edit ready review"
}
t_a_title_that_someone_wrote_stays_when_the_branch_moves() {
  chk "$RED"; rdy "$D1"; code 1 || return 1
  fm pr-set 2 '.title = "My own title"'
  chk "$GREEN"; rdy "$D2"
  ready_ok 2 && eq "$(prf 2 .title)" "My own title" && eq "$(prf 2 .body)" "- Add one
- Add two"
}
t_a_text_that_someone_wrote_stays_when_the_branch_moves() {
  chk "$RED"; rdy "$D1"; code 1 || return 1
  fm pr-set 2 '.body = "my own words"'
  chk "$GREEN"; rdy "$D2"
  ready_ok 2 && eq "$(prf 2 .body)" "my own words" && eq "$(prf 2 .title)" "Add two (+1 more)"
}
t_a_title_and_a_text_that_someone_wrote_stay_when_the_branch_moves() {
  chk "$RED"; rdy "$D1"; code 1 || return 1
  fm pr-set 2 '.title = "My own title" | .body = "my own words"'
  chk "$GREEN"; mark; rdy "$D2"
  ready_ok 2 && since_is "updateRefs ready review" && eq "$(prf 2 .title)" "My own title" && eq "$(prf 2 .body)" "my own words"
}
t_a_pull_request_that_someone_wrote_stays_when_new_work_comes() {
  rdy "$D1"; ready_ok 2 || return 1
  fm pr-set 2 '.title = "My own title" | .body = "my own words"'
  chk "$GREEN"; rdy "$D2"
  ready_ok 2 && eq "$(prf 2 .title)" "My own title" && eq "$(prf 2 .body)" "my own words"
}
t_a_plan_without_drafts_opens_the_pull_request_ready() {
  : >"$FAKE/no-drafts"; rdy "$D2"
  code 0 && has "  NOTE: this plan of GitHub has no drafts, so the pull request opens ready." &&
    grep -qx "pr-open 2 draft=false" "$FAKE/log" && eq "$(prf 2 .draft)" false && eq "$(nlog pr-open)" 1 && has "  ok  the pull request is ready"
}
t_a_plan_with_drafts_gives_no_note() { rdy "$D2"; ready_ok 2 && hasnt "has no drafts"; }
t_a_plan_without_drafts_has_one_pull_request_after_two_runs() {
  : >"$FAKE/no-drafts"; rdy "$D2"; code 0 || return 1
  mark; rdy "$D2"; code 0 && has "It is ready already: $URL/2" && since_is ""
}

# ---------- ready: steps 10 and 11, the checks ----------

t_ready_waits_until_every_check_has_ended() {
  chk "$(jq -nc '[{name:"a",status:"completed",conclusion:"success"},{name:"b",status:"in_progress",conclusion:null}]')" \
    "$(jq -nc '[{name:"a",status:"completed",conclusion:"success"},{name:"b",status:"queued",conclusion:null}]')" \
    "$(jq -nc '[{name:"a",status:"completed",conclusion:"success"},{name:"b",status:"completed",conclusion:"success"}]')"
  rdy "$D2"; ready_ok 2 && [ "$(cat "$FAKE/checks.reads")" -ge 3 ]
}
t_ready_does_not_mark_ready_while_a_check_runs() {
  chk "$BUSY" "$BUSY" "$RED"
  rdy "$D2"; code 1 && has "a check did not pass: unit (failure)" && no_ready
}
t_ready_goes_on_when_the_checks_are_green() { chk "$GREEN"; rdy "$D2"; ready_ok 2; }
t_a_check_that_did_not_pass_leaves_a_draft() {
  chk "$RED"; rdy "$D2"
  code 1 && said "a check did not pass: unit (failure)" "The pull request stays a draft: $URL/2" && is_draft 2 &&
    no_ready && eq "$(nlog review)" 0
}
t_two_checks_that_did_not_pass_have_a_line_each() {
  chk "$(jq -nc '[{name:"unit",status:"completed",conclusion:"failure"},{name:"lint",status:"completed",conclusion:"timed_out"},{name:"ok",status:"completed",conclusion:"success"}]')"
  rdy "$D2"
  code 1 && said "a check did not pass: unit (failure)" "a check did not pass: lint (timed_out)" "The pull request stays a draft: $URL/2" &&
    hasnt "a check did not pass: ok" && is_draft 2
}
t_every_end_that_is_not_a_pass_leaves_a_draft() {
  local c
  for c in failure cancelled timed_out action_required stale startup_failure; do
    chk "$(jq -nc --arg c "$c" '[{name:"unit",status:"completed",conclusion:$c}]')"
    rdy "$D2"; code 1 && has "a check did not pass: unit ($c)" && no_ready || { echo "# for $c"; return 1; }
  done
}
t_neutral_and_skipped_checks_pass() {
  chk "$(jq -nc '[{name:"a",status:"completed",conclusion:"success"},{name:"b",status:"completed",conclusion:"neutral"},{name:"c",status:"completed",conclusion:"skipped"}]')"
  rdy "$D2"; ready_ok 2
}
t_a_check_that_comes_late_is_waited_for() {
  chk '[]' '[]' "$GREEN"; rdy "$D2"; ready_ok 2
}
t_no_check_after_two_minutes_stops_it_when_the_project_needs_checks() {
  chk '[]'; echo 60 >"$FAKE/tick"; rdy "$D2"
  code 1 && said "no check ran on ${D2:0:7}." "The pull request stays a draft: $URL/2" \
    "A project with no checks says so in .github/bot-flow.toml: needs_checks = false" && is_draft 2 && no_ready &&
    [ "$(spent)" -ge 120 ] && [ "$(spent)" -le 240 ]
}
t_no_check_after_two_minutes_goes_on_when_the_project_has_none() {
  setting "needs_checks = false"; chk '[]'; echo 60 >"$FAKE/tick"; rdy "$D2"
  ready_ok 2 && [ "$(spent)" -ge 120 ] && [ "$(spent)" -le 240 ]
}
t_a_project_that_needs_checks_says_so_in_the_settings() {
  setting "needs_checks = true"; chk '[]'; echo 60 >"$FAKE/tick"; rdy "$D2"; code 1 && has "no check ran on ${D2:0:7}."
}
t_an_old_status_is_a_check() {
  chk '[]'; status_seq '[{"context":"ci/old","state":"success"}]'; rdy "$D2"; ready_ok 2
}
t_an_old_status_that_failed_leaves_a_draft() {
  chk '[]'; status_seq '[{"context":"ci/old","state":"failure"}]'; rdy "$D2"
  code 1 && has "a check did not pass: ci/old (failure)" && is_draft 2
}
t_an_old_status_with_an_error_leaves_a_draft() {
  chk '[]'; status_seq '[{"context":"ci/old","state":"error"}]'; rdy "$D2"
  code 1 && has "a check did not pass: ci/old (error)" && is_draft 2
}
t_an_old_status_that_waits_is_waited_for() {
  chk "$GREEN"; status_seq '[{"context":"ci/old","state":"pending"}]' '[{"context":"ci/old","state":"success"}]'
  rdy "$D2"; ready_ok 2 && [ "$(cat "$FAKE/status.reads")" -ge 2 ]
}
t_a_check_and_an_old_status_must_both_pass() {
  chk "$GREEN"; status_seq '[{"context":"ci/old","state":"failure"}]'; rdy "$D2"
  code 1 && has "a check did not pass: ci/old (failure)"
}
t_ready_stops_when_the_checks_take_too_long() {
  chk "$BUSY"; echo 60 >"$FAKE/tick"; rdy "$D2"
  code 1 && said "the checks still run after 20 minutes." "Run the same command again: $URL/2" && is_draft 2 && no_ready &&
    [ "$(spent)" -ge 1200 ] && [ "$(spent)" -le 1500 ]
}
t_ready_waits_the_minutes_of_the_settings() {
  setting "minutes_for_checks = 5"; chk "$BUSY"; echo 60 >"$FAKE/tick"; rdy "$D2"
  code 1 && has "the checks still run after 5 minutes." && [ "$(spent)" -ge 300 ] && [ "$(spent)" -le 420 ]
}
t_ready_waits_longer_when_the_settings_say_so() {
  local l i
  setting "minutes_for_checks = 60"; echo 60 >"$FAKE/tick"
  l=()
  for ((i = 0; i < 40; i++)); do l+=("$BUSY"); done
  chk "${l[@]}" "$GREEN"; rdy "$D2"; ready_ok 2
}
t_ready_with_no_limit_for_the_checks_waits_for_the_end() {
  local l i
  setting "minutes_for_checks = 0"; echo 60 >"$FAKE/tick"
  l=()
  for ((i = 0; i < 40; i++)); do l+=("$BUSY"); done
  chk "${l[@]}" "$GREEN"; rdy "$D2"; ready_ok 2
}
t_a_run_after_the_checks_took_too_long_goes_on() {
  chk "$BUSY"; echo 60 >"$FAKE/tick"; rdy "$D2"; code 1 || return 1
  chk "$GREEN"; mark; rdy "$D2"; ready_ok 2 && since_is "ready review"
}
t_ready_reads_all_the_pages_of_the_checks() {
  chk "$(lots 120 115 failure completed)"; rdy "$D2"
  code 1 && has "a check did not pass: job115 (failure)" && no_ready
}
t_ready_passes_when_all_the_checks_of_many_pages_pass() {
  chk "$(lots 120 -1 x completed)"; rdy "$D2"; ready_ok 2
}
t_ready_waits_for_a_check_on_the_last_page() {
  chk "$(lots 101 -1 x in_progress)" "$(lots 101 -1 x completed)"; rdy "$D2"
  ready_ok 2 && [ "$(cat "$FAKE/checks.reads")" -ge 2 ]
}
t_ready_stops_at_a_conflict() {
  echo false >"$FAKE/mergeable"; rdy "$D2"
  code 1 && has "the pull request has a conflict with main." && is_draft 2 && no_ready
}
t_ready_goes_on_when_github_has_not_said_yet_if_there_is_a_conflict() {
  echo null >"$FAKE/mergeable"; rdy "$D2"; ready_ok 2
}
t_ready_stops_when_the_main_branch_moves_while_it_waits() {
  local x
  x=$(mk "Main moves" "$BASE" m.txt=m)
  echo "main $x" >"$FAKE/ev-checks"
  rdy "$D2"; code 1 && has "${D2:0:7} lacks 1 commit of main." && is_draft 2 && no_ready
}
t_ready_checks_the_commit_again_after_the_checks() {
  local x
  x=$(mk "Main moves" "$BASE" m.txt=m)
  echo "main $x" >"$FAKE/ev-checks"
  rdy "$D2"; code 1 || return 1
  local e
  e=$(mk "Merge main" "$D2,$x" m.txt=m); fm push dev "$e"
  rdy "$e"; ready_ok 2 && eq "$(fb bot-flow-pr)" "$e" && eq "$(open_count)" 1
}

# ---------- ready: step 13, the review ----------

t_the_last_person_who_merged_is_asked_for_a_review() {
  fm merge 2026-12-17T10:00:00Z eva; rdy "$D2"
  ready_ok 3 && grep -qx "review 3 eva" "$FAKE/log" && grep -qx "assign 3 eva" "$FAKE/log" &&
    eq "$(prf 3 '[.requested_reviewers[].login] | join(" ")')" eva && eq "$(prf 3 '[.assignees[].login] | join(" ")')" eva
}
t_the_review_goes_to_the_newest_merge_not_the_newest_number() {
  fm merge 2026-12-18T10:00:00Z eva; fm merge 2026-12-17T10:00:00Z ana; rdy "$D2"
  ready_ok 4 && grep -qx "review 4 eva" "$FAKE/log"
}
t_the_agent_is_not_asked_for_a_review() {
  fm merge 2026-12-18T10:00:00Z bob; rdy "$D2"
  ready_ok 3 && grep -qx "review 3 rolf" "$FAKE/log" && ! grep -q "review 3 bob" "$FAKE/log"
}
t_a_bot_is_not_asked_for_a_review() {
  fm merge 2026-12-18T10:00:00Z 'github-actions[bot]'; fm merge 2026-12-19T10:00:00Z 'dependabot[bot]'; rdy "$D2"
  ready_ok 4 && grep -qx "review 4 rolf" "$FAKE/log" && ! grep -q 'bot\]' "$FAKE/log"
}
t_nobody_is_asked_when_only_the_agent_and_bots_merged() {
  echo '[]' >"$FAKE/pulls.json"; fm merge 2026-12-10T10:00:00Z bob; fm merge 2026-12-11T10:00:00Z 'dependabot[bot]'
  rdy "$D2"
  ready_ok 3 && has "  NOTE: no one to ask for a review yet." && eq "$(nlog review)" 0 && eq "$(nlog assign)" 0
}
t_a_refused_review_is_only_a_note() {
  : >"$FAKE/review-refused"; rdy "$D2"
  ready_ok 2 && has "  NOTE: could not ask rolf for a review." && eq "$(prf 2 .draft)" false
}
t_a_refused_assignment_is_only_a_note() {
  : >"$FAKE/assign-refused"; rdy "$D2"
  ready_ok 2 && has "  NOTE: could not ask rolf for a review."
}
t_a_person_who_is_asked_already_is_not_asked_again() {
  chk "$RED"; rdy "$D2"; code 1 || return 1
  fm pr-set 2 '.requested_reviewers = [{login: "rolf"}] | .assignees = [{login: "rolf"}]'
  chk "$GREEN"; mark; rdy "$D2"
  ready_ok 2 && since_is "ready" && eq "$(nlog review)" 0
}
t_the_review_is_asked_after_the_pull_request_is_ready() {
  rdy "$D2"; ready_ok 2 && eq "$(awk '$1 == "ready" || $1 == "review" { printf "%s ", $1 }' "$FAKE/log")" "ready review "
}

# ---------- ready: a run again after each stop ----------

# again NAME: a stop (the function stop_NAME makes it), then the same command again after the cause
# was removed (fix_NAME): one pull request, one review, and a third run that finds it ready.
SHA2=''
again() {
  SHA2=$D2
  "stop_$1"
  rdy "$D2"; code 1 || { echo "# the first run of $1"; return 1; }
  "fix_$1"
  rdy "$SHA2"; ready_ok 2 || { echo "# the second run of $1"; return 1; }
  eq "$(nlog pr-open)" 1 && eq "$(open_count)" 1 && eq "$(nlog review)" 1 || return 1
  mark; rdy "$SHA2"; code 0 && has "It is ready already: $URL/2" && since_is ""
}
stop_red() { chk "$RED"; }
fix_red() { chk "$GREEN"; }
stop_slow() { chk "$BUSY"; echo 60 >"$FAKE/tick"; }
fix_slow() { chk "$GREEN"; }
stop_none() { chk '[]'; echo 60 >"$FAKE/tick"; }
fix_none() { chk "$GREEN"; }
stop_conflict() { echo false >"$FAKE/mergeable"; }
fix_conflict() { echo true >"$FAKE/mergeable"; }
stop_push_before_the_move() { echo "push bot-flow-pr $D1" >"$FAKE/ev-after-branch-read"; }
fix_push_before_the_move() { :; }
stop_push_while_it_waits() { echo "push bot-flow-pr $D1" >"$FAKE/ev-checks"; }
fix_push_while_it_waits() { :; }
stop_push_after_ready() { echo "push bot-flow-pr $D1" >"$FAKE/ev-after-ready"; }
fix_push_after_ready() { :; }
stop_main_moves_while_it_waits() { X=$(mk "Main moves" "$BASE" m.txt=m); echo "main $X" >"$FAKE/ev-checks"; }
# main comes in by a merge, as the line of `ready` says.
fix_main_moves_while_it_waits() { SHA2=$(mk "Merge main" "$D2,$X" m.txt=m); fm push dev "$SHA2"; }
t_a_run_after_red_checks_goes_on() { again red; }
t_a_run_after_slow_checks_goes_on() { again slow; }
t_a_run_after_no_checks_goes_on() { again none; }
t_a_run_after_a_conflict_goes_on() { again conflict; }
t_a_run_after_a_push_before_the_move_goes_on() { again push_before_the_move; }
t_a_run_after_a_push_while_it_waits_goes_on() { again push_while_it_waits; }
t_a_run_after_a_push_after_ready_goes_on() { again push_after_ready; }
t_a_run_after_the_main_branch_moved_while_it_waits_goes_on() { again main_moves_while_it_waits; }

# ---------- release ----------

# rel_world: the project has a mirror, two releases long ago, and the files of a release.
rel_world() {
  : >"$FAKE/mirror-yml"
  tag_it v1.0.0 v1.1.0
  jq -nc '[{head_branch: "v1.0.0", event: "push", status: "completed", conclusion: "success", created_at: "2026-11-20T10:00:00Z"},
    {head_branch: "v1.1.0", event: "push", status: "completed", conclusion: "success", created_at: "2026-12-10T10:00:00Z"}]' >"$FAKE/runs.json"
  fm main "$REL"
}
KEPT='.github/workflows/check.yml
.github/workflows/other.yml
.gitignore
.prumo.toml
NOTAGENTS.md
README.md
bin/run
dir/file.txt
docs/a b.md
ignored.txt
prumo/x.txt
src/run.sh'
GONE='AGENTS.md CLAUDE.md llms.txt docs/AGENTS.md sub/llms.txt .github/workflows/sync-fork.yml .github/workflows/upstream-pr.yml
.github/workflows/mirror.yml .github/workflows/prumo.yml .github/dependabot.yml .github/bot-flow.toml .prumo/check .prumo/tests/test_x.sh'
t_release_does_every_step() {
  rel_world; rls v1.2.3
  code 0 && eq "$(tail -n 3 <<<"$OUT")" "  ok  the public files of v1.2.3 are in app-v1.2.3
Run there what .github/workflows/check.yml runs, with the tag v1.2.3. When all of it passes, give the owner these commands:
  git switch main && git pull --ff-only && git tag v1.2.3 && git push origin v1.2.3" && is_log ""
}
t_release_writes_the_public_files_as_a_work_tree() {
  rel_world; rls v1.2.3; code 0 || return 1
  local f=$FAKE/cwd/app-v1.2.3 e
  eq "$(git -C "$f" ls-files -z | tr '\0' '\n' | LC_ALL=C sort)" "$(LC_ALL=C sort <<<"$KEPT")" || return 1
  for e in $GONE; do
    [ ! -e "$f/$e" ] || { echo "# left in the folder: $e"; return 1; }
  done
  eq "$(cat "$f/docs/a b.md")" spaced && eq "$(cat "$f/ignored.txt")" i &&
    eq "$(git -C "$f" ls-files -s src/run.sh | cut -c1-6)" 100755 && [ -x "$f/src/run.sh" ] &&
    eq "$(git -C "$f" ls-files -s README.md | cut -c1-6)" 100644 && [ ! -x "$f/README.md" ] &&
    ! git -C "$f" rev-parse -q --verify HEAD >/dev/null
}
t_release_keeps_the_index_equal_to_the_files() {
  rel_world; rls v1.2.3; code 0 || return 1
  local f=$FAKE/cwd/app-v1.2.3
  eq "$(git -C "$f" diff --name-only | wc -l | tr -d ' ')" 0 && eq "$(git -C "$f" ls-files --others | wc -l | tr -d ' ')" 0
}
t_release_changes_nothing_in_the_project() {
  rel_world; local before; before=$(G for-each-ref | sort | tr '\n' ' ')
  rls v1.2.3; code 0 && is_log "" && eq "$(G for-each-ref | sort | tr '\n' ' ')" "$before" && eq "$(fb bot-flow-pr)" none
}
t_release_takes_a_folder() {
  rel_world; rls v1.2.3 out; code 0 && has "are in out" && [ -d "$FAKE/cwd/out/.git" ] && [ ! -e "$FAKE/cwd/app-v1.2.3" ]
}
t_release_takes_a_folder_with_a_space() {
  rel_world; rls v1.2.3 "my folder"; code 0 && has "are in my folder" && [ -f "$FAKE/cwd/my folder/README.md" ]
}
t_release_takes_the_folder_before_the_project() {
  rel_world; run release v1.2.3 out -R org/app; code 0 && [ -d "$FAKE/cwd/out" ]
}
t_release_refuses_a_folder_that_exists() {
  rel_world; mkdir "$FAKE/cwd/out"; rls v1.2.3 out; code 1 && has "out exists already." && is_log ""
}
t_release_refuses_the_default_folder_when_it_exists() {
  rel_world; mkdir "$FAKE/cwd/app-v1.2.3"; rls v1.2.3; code 1 && has "app-v1.2.3 exists already." && is_log "" &&
    [ -z "$(ls -A "$FAKE/cwd/app-v1.2.3")" ]
}
t_release_refuses_two_folders() { rel_world; rls v1.2.3 a b; code 1 && [ ! -e "$FAKE/cwd/a" ] && is_log ""; }
t_release_needs_a_tag() { rel_world; run release -R org/app; code 1 && is_log "" && [ -z "$(ls -A "$FAKE/cwd")" ]; }
t_release_refuses_a_tag_that_is_not_of_the_form() {
  rel_world
  local t
  for t in 1.2.3 v1.2 v1.2.3-rc1 v01.2.3 v1.2.3.4 V1.2.3 v1.2.x latest 'v1.2.3 ' v-1.2.3 v1.2.3+b; do
    rls "$t"; code 1 && has "$t is not of the form vMAJOR.MINOR.PATCH." && is_log "" || { echo "# for '$t'"; return 1; }
  done
}
t_release_takes_the_tags_of_the_form() {
  rel_world; tag_it v9.0.0
  local t
  for t in v10.20.30 v9.0.1; do
    rls "$t" "f-$t"; code 0 && has "are in f-$t" || { echo "# for $t"; return 1; }
  done
}
t_release_takes_the_first_tag() {
  rel_world; : >"$FAKE/tags"; rm -f "$FAKE/runs.json"; G update-ref -d refs/tags/v1.0.0; G update-ref -d refs/tags/v1.1.0
  rls v0.0.0; code 0 && has "are in app-v0.0.0"
}
t_release_refuses_a_tag_that_exists() {
  rel_world; rls v1.1.0; code 1 && has "the tag v1.1.0 exists already in org/app." && is_log ""
}
t_release_refuses_a_tag_lower_than_the_last_release() {
  rel_world; tag_it v1.3.0; rls v1.2.5; code 1 && has "v1.2.5 is lower than the last release, v1.3.0." && is_log ""
}
t_release_compares_the_numbers_not_the_letters() {
  rel_world; tag_it v1.9.0 v1.10.0; rls v1.9.5; code 1 && has "v1.9.5 is lower than the last release, v1.10.0." || return 1
  rls v1.10.1; code 0
}
t_release_does_not_count_the_tags_of_other_forms() {
  rel_world; tag_it v9.9.9-rc1 nightly v2.0 v1.1.0.1; rls v1.1.1; code 0 && has "are in app-v1.1.1"
}
t_release_refuses_a_project_without_a_mirror() {
  rel_world; rm "$FAKE/mirror-yml"; rls v1.2.3
  code 1 && said "org/app has no mirror." "To set it up: gh bot-flow mirror org/app" && is_log ""
}
t_release_looks_at_the_form_before_the_mirror() {
  rel_world; rm "$FAKE/mirror-yml"; rls 1.2.3; code 1 && has "1.2.3 is not of the form vMAJOR.MINOR.PATCH."
}
t_release_looks_at_the_tag_before_the_mirror() {
  rel_world; rm "$FAKE/mirror-yml"; rls v1.1.0; code 1 && has "the tag v1.1.0 exists already in org/app."
}

# ---------- the run ----------

TPL=$(mktemp -d)
RES=$(mktemp -d)
trap 'rm -rf "$TPL" "$RES"' EXIT
build_template
names=()
# PACE_ONLY=TEXT runs only the tests that have TEXT in their names.
for t in $(declare -F | awk '$3 ~ /^t_/ { print $3 }'); do
  case $t in *"${PACE_ONLY:-}"*) names+=("$t") ;; esac
done
count=${#names[@]} failed=0 n=0 running=0
for t in "${names[@]}"; do
  n=$((n + 1))
  (
    setup
    if "$t" >"$RES/$n.out" 2>&1; then echo ok >"$RES/$n.r"; else echo fail >"$RES/$n.r"; fi
    rm -rf "$FAKE"
  ) &
  running=$((running + 1))
  if [ "$running" -ge "$JOBS" ]; then wait; running=0; fi
done
wait
n=0
for t in "${names[@]}"; do
  n=$((n + 1))
  if [ "$(cat "$RES/$n.r" 2>/dev/null)" = ok ]; then
    echo "ok $n - ${t#t_}"
  else
    echo "not ok $n - ${t#t_}"
    failed=$((failed + 1))
    sed 's/^/#   /' "$RES/$n.out" | head -n 30
  fi
done
echo "1..$count"
[ "$failed" = 0 ] || { echo "# $failed failed"; exit 1; }
