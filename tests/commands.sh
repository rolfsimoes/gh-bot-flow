#!/usr/bin/env bash
# Tests of gh bot-flow deliver and release, against the stand-in
# tests/fake-commands/gh: a model of GitHub in files (its head lists the
# knobs). No request reaches GitHub. Time is a knob of the stand-in.
# Each test has its own world in a temporary folder. COMMANDS_JOBS tests
# run at the same time (default 4).
# A && B || C ends the command in both cases; jq texts; shared names.
# shellcheck disable=SC2001,SC2015,SC2016,SC2034
set -uo pipefail
unset CDPATH
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export PATH="$ROOT/tests/fake-commands:$PATH"
export BOT_FLOW_WAIT=0
JOBS=${COMMANDS_JOBS:-4}
TO=()
if command -v timeout >/dev/null 2>&1; then TO=(timeout 90); fi
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_ALLOW_PROTOCOL=file
export GIT_AUTHOR_NAME=Ana GIT_AUTHOR_EMAIL=ana@example.org
export GIT_COMMITTER_NAME=Ana GIT_COMMITTER_EMAIL=ana@example.org
export GIT_AUTHOR_DATE='2026-12-20T10:00:00Z'
export GIT_COMMITTER_DATE='2026-12-20T10:00:00Z'
ZERO=0000000000000000000000000000000000000000
START=1797854400 # 2026-12-21T12:00:00Z, the time of every new world
GREEN='[{"name":"check","status":"completed","conclusion":"success"}]'
RED='[{"name":"unit","status":"completed","conclusion":"failure"}]'
BUSY='[{"name":"unit","status":"in_progress","conclusion":null}]'

# ---------- the world ----------

G() { git --git-dir="$FAKE/org.git" --work-tree="$FAKE" "$@"; }
# mk MESSAGE PARENTS ENTRY...: a commit; PARENTS is a comma list, or -.
# An ENTRY is PATH=TEXT, x:PATH=TEXT (an executable file) or rm:PATH.
# Prints the sha.
mk() {
  local msg=$1 parents=$2 idx e mode path blob tree p
  local args=()
  shift 2
  idx=$FAKE/index.$$.$RANDOM
  rm -f "$idx"
  if [ "$parents" != - ]; then
    GIT_INDEX_FILE=$idx G read-tree "${parents%%,*}"
  fi
  for e in "$@"; do
    case $e in
      rm:*) GIT_INDEX_FILE=$idx G update-index --force-remove -- "${e#rm:}"
      continue ;;
    esac
    mode=100644
    case $e in x:*) mode=100755 e=${e#x:} ;; esac
    path=${e%%=*}
    blob=$(printf '%s\n' "${e#*=}" | G hash-object -w --stdin)
    GIT_INDEX_FILE=$idx G update-index --add --cacheinfo "$mode,$blob,$path"
  done
  tree=$(GIT_INDEX_FILE=$idx G write-tree)
  rm -f "$idx"
  if [ "$parents" != - ]; then
    for p in ${parents//,/ }; do args+=(-p "$p"); done
  fi
  G commit-tree "$tree" ${args[@]+"${args[@]}"} -m "$msg"
}
# many N PARENT PREFIX PAD: N commits in a line, subjects "PREFIX i PAD".
# Prints the tip.
many() {
  local i
  {
    for ((i = 1; i <= $1; i++)); do
      printf 'commit refs/tmp/many\n'
      printf 'committer T <t@example.org> 1700000000 +0000\n'
      printf 'data %d\n' $((${#3} + ${#4} + ${#i} + 2))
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
chk() { printf '%s\n' "$@" >"$FAKE/checks.seq"; rm -f "$FAKE/checks.reads"; }
# lots N BAD-INDEX BAD-CONCLUSION LAST-STATUS: N check runs, one differs.
lots() {
  jq -nc --argjson n "$1" --argjson b "$2" --arg c "$3" --arg s "$4" \
    '[range(0; $n) | {
      name: "job\(.)",
      status: (if . == $n - 1 then $s else "completed" end),
      conclusion: (
        if . == $b then $c
        elif . == $n - 1 and $s != "completed" then null
        else "success" end)
    }]'
}
prf() {
  jq -r --argjson n "$1" ".[] | select(.number == \$n) | $2" "$FAKE/pulls.json"
}
fb() { G rev-parse -q --verify "refs/fork/$1" || echo none; }
nlog() { grep -c "^$1" "$FAKE/log" || true; }
comments_of() {
  jq -r --argjson n "$1" '.[] | select(.n == $n) | .body' \
    "$FAKE/comments.json" 2>/dev/null
}
# tag_it NAME...: tags of the project, in the stand-in and in git.
tag_it() {
  local t
  for t in "$@"; do
    echo "$t" >>"$FAKE/tags"
    G update-ref "refs/tags/$t" "$BASE"
  done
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
  REL=$(mk "Files of a release" "$BASE" README.md=readme \
    "x:src/run.sh=#!/bin/sh" "docs/a b.md=spaced" \
    AGENTS.md=a CLAUDE.md=c llms.txt=l docs/AGENTS.md=da sub/llms.txt=sl \
    NOTAGENTS.md=n \
    .github/workflows/check.yml=check .github/workflows/other.yml=other \
    .github/workflows/sync-fork.yml=s .github/workflows/upstream-pr.yml=u \
    .github/workflows/mirror.yml=m .github/workflows/prumo.yml=p \
    .github/dependabot.yml=d .github/bot-flow.toml=t \
    .prumo/check=pc .prumo/tests/test_x.sh=pt .prumo.toml=toml \
    prumo/x.txt=px .gitignore=ignored.txt ignored.txt=i dir/file.txt=f)
  printf '%s %s %s %s\n' "$BASE" "$D1" "$D2" "$REL" >"$TPL/shas"
}

setup() {
  FAKE=$(mktemp -d)
  export FAKE
  cp -a "$TPL/." "$FAKE/"
  mkdir "$FAKE/cwd"
  read -r BASE D1 D2 REL <"$FAKE/shas"
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$FAKE/org.git.insteadOf"
  export GIT_CONFIG_VALUE_0=https://github.com/org/app.git
  MARK=0
}

# ---------- running and looking ----------

run() {
  OUT=$(cd "$FAKE/cwd" &&
    "${TO[@]+"${TO[@]}"}" "$ROOT/gh-bot-flow" "$@" 2>&1 </dev/null)
  CODE=$?
}
rls() { run release "$@" -R org/app; }
has() {
  grep -Fq -- "$1" <<<"$OUT" ||
      { echo "# missing: $1"; sed 's/^/#   /' <<<"$OUT"; return 1; }
}
hasnt() {
  ! grep -Fq -- "$1" <<<"$OUT" ||
      { echo "# not expected: $1"; sed 's/^/#   /' <<<"$OUT"; return 1; }
}
# code N: the exit code; also no "unknown command" and no call that the
# stand-in does not know.
code() {
  if [ -s "$FAKE/unknown" ] ||
      grep -Fq -e 'unknown command' -e 'fake gh:' <<<"$OUT" ||
      [ "$CODE" != "$1" ]; then
    [ ! -s "$FAKE/unknown" ] ||
        sed 's/^/# the stand-in does not know: /' "$FAKE/unknown"
    echo "# exit $CODE, not $1"
    sed 's/^/#   /' <<<"$OUT"
    return 1
  fi
}
# said TEXT...: each text is in the output.
said() { local t; for t in "$@"; do has "$t" || return 1; done; }
# log_words: the first words of the log lines, a run of one word once;
# assign and lock lines are left out.
log_words() {
  awk '$1 != "assign" && $1 != "lock" && $1 != prev {
    printf "%s ", $1; prev = $1 }' | sed 's/ $//'
}
is_log() {
  [ "$(log_words <"$FAKE/log")" = "$1" ] ||
      { echo "# log: $(tr '\n' ';' <"$FAKE/log")"; return 1; }
}
mark() { MARK=$(wc -l <"$FAKE/log"); }
# since_is WORDS: the lines of the log after mark.
since_is() {
  [ "$(tail -n +$((MARK + 1)) "$FAKE/log" | log_words)" = "$1" ] || {
    echo "# log since the mark: $(tail -n +$((MARK + 1)) "$FAKE/log" |
      tr '\n' ';')"
    return 1
  }
}
eq() {
  [ "$1" = "$2" ] || { echo "# got:      $1"; echo "# expected: $2"; return 1; }
}
URL=https://github.com/org/app/pull
# is_draft N: the pull request N is open, and a draft.
is_draft() { eq "$(prf "$1" '[.state, .draft] | join(" ")')" "open true"; }

# ---------- the stand-in itself: these pass without the commands ----------

fg() { (cd "$FAKE/cwd" && gh "$@"); }
QUERY='mutation($id:ID!,$name:GitRefname!,$before:GitObjectID!,'
QUERY+='$after:GitObjectID!){updateRefs(input:{repositoryId:$id,'
QUERY+='refUpdates:[{name:$name,beforeOid:$before,afterOid:$after,'
QUERY+='force:true}]}){clientMutationId}}'
move() {
  fg api graphql -f "query=$QUERY" -f id=R_fork \
    -f name=refs/heads/deliver/dev -f "before=$1" -f "after=$2" \
    --silent 2>/dev/null
}
t_stand_in_moves_a_ref_only_from_where_it_was_read() {
  move "$D1" "$D2" && return 1
  [ "$(fb deliver/dev)" = none ] || return 1
  move "$ZERO" "$D1" || return 1
  move "$ZERO" "$D2" && return 1
  move "$D2" "$D1" && return 1
  move "$D1" "$D2" || return 1
  eq "$(fb deliver/dev)" "$D2" && eq "$(nlog updateRefs)" 2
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
  eq "$(fg api --paginate "$u" --jq '.commits[].sha' | wc -l | tr -d ' ')" 70 ||
      return 1
  eq "$(fg api "$u?per_page=100" --jq '.ahead_by')" 70
}
t_stand_in_runs_an_event_once() {
  echo "push deliver/dev $D1" >"$FAKE/ev-after-branch-read"
  fg api repos/bob/app/git/ref/heads/deliver/dev >/dev/null 2>&1
  eq "$(fb deliver/dev)" "$D1" || return 1
  fm push deliver/dev "$D2"
  fg api repos/bob/app/git/ref/heads/deliver/dev >/dev/null 2>&1
  eq "$(fb deliver/dev)" "$D2"
}

# ---------- the commands: help, flags, the project ----------

t_help_lists_deliver_and_release_and_not_ready() {
  run --help
  code 0 &&
      said "deliver" "release" \
        "Show the public files of a version before its tag" &&
      hasnt "gh bot-flow ready"
}
t_release_help() {
  run release --help
  code 0 && said "vX.Y.Z" "FOLDER" "-R" "mirror.yml" && hasnt "--exception" &&
      hasnt "too recent" &&
    hasnt "bot-flow.toml" && is_log ""
}
t_release_refuses_an_unknown_flag() {
  rls v1.2.3 --nope
  code 1 && has "unknown flag --nope." && is_log ""
}
t_deliver_takes_the_project_from_the_current_folder() {
  echo org/app >"$FAKE/folder"; run deliver dev --commit "$D2"
  code 0 && is_draft 2 && is_log "updateRefs pr-open"
}
t_deliver_takes_a_fork_in_the_current_folder_for_its_parent() {
  echo bob/app >"$FAKE/folder"; run deliver dev --commit "$D2"
  code 0 && is_draft 2
}
t_deliver_takes_the_project_before_or_after_the_branch() {
  run deliver -R org/app dev --commit "$D2"
  code 0 && is_draft 2
}
t_deliver_outside_a_repository_asks_for_the_name() {
  run deliver dev
  code 1 && has "this folder is not a GitHub repository." && is_log ""
}
t_deliver_needs_the_name_after_the_flag() {
  run deliver dev -R
  code 1 && is_log ""
}
t_release_takes_the_project_from_the_current_folder() {
  rel_world; echo org/app >"$FAKE/folder"; run release v1.2.3
  code 0 && has "  ok  the public files of v1.2.3 are in app-v1.2.3" &&
      [ -d "$FAKE/cwd/app-v1.2.3" ] && is_log ""
}
t_release_takes_a_fork_for_its_parent() {
  rel_world; run release v1.2.3 -R bob/app
  code 0 && has "app-v1.2.3" && is_log ""
}
t_release_outside_a_repository_asks_for_the_name() {
  rel_world
  run release v1.2.3
  code 1 && has "this folder is not a GitHub repository." && is_log ""
}

# ---------- deliver: the title and the text of the pull request ----------

# dv SHA: dev of the fork is at SHA, and deliver runs.
dv() { fm push dev "$1"; dlv dev; }
t_the_pull_request_of_one_commit_has_its_subject_as_title_and_text() {
  dv "$D1"
  code 0 && eq "$(prf 2 .title)" "Add one" && eq "$(prf 2 .body)" "- Add one"
}
t_the_title_counts_all_the_other_commits() {
  local tip
  tip=$(many 5 "$BASE" Work x); dv "$tip"
  code 0 && eq "$(prf 2 .title)" "Work 5 x (+4 more)" &&
    eq "$(prf 2 .body | sed -n '1p;5p')" $'- Work 1 x\n- Work 5 x'
}
t_a_merge_commit_is_not_in_the_title_or_the_text() {
  local x w mg e
  x=$(mk "Main moves" "$BASE" m.txt=m); fm main "$x"; fm push main "$x"
  w=$(mk "Work" "$BASE" w.txt=w)
  mg=$(mk "Merge branch main into dev" "$w,$x" w2.txt=w2)
  e=$(mk "After the merge" "$mg" e.txt=e); dv "$e"
  code 0 && eq "$(prf 2 .title)" "After the merge (+1 more)" &&
    eq "$(prf 2 .body)" $'- Work\n- After the merge'
}
t_a_merge_commit_at_the_end_is_not_the_title() {
  local x w mg
  x=$(mk "Main moves" "$BASE" m.txt=m); fm main "$x"; fm push main "$x"
  w=$(mk "Work" "$BASE" w.txt=w)
  mg=$(mk "Merge branch main into dev" "$w,$x" w2.txt=w2); dv "$mg"
  code 0 && eq "$(prf 2 .title)" "Work" && eq "$(prf 2 .body)" "- Work"
}
t_the_title_and_the_text_keep_odd_characters() {
  local s='Fix "quotes", $HOME, `ticks`, 100% & <b> ü \ {x} * end'
  local x
  x=$(mk "$s" "$BASE" o.txt=o); dv "$x"
  code 0 && eq "$(prf 2 .title)" "$s" && eq "$(prf 2 .body)" "- $s"
}
t_a_title_above_the_limit_is_cut_with_dots() {
  local s x
  s=$(printf 'a%.0s' $(seq 1 300))
  x=$(mk "$s" "$BASE" o.txt=o); dv "$x"
  code 0 && eq "$(prf 2 '.title | length')" 256 &&
      eq "$(prf 2 '.title | .[253:]')" "..." &&
    eq "$(prf 2 '.title | .[:253]')" "${s:0:253}"
}
t_a_title_above_the_limit_keeps_the_count_of_the_other_commits() {
  local s x
  s=$(printf 'b%.0s' $(seq 1 300))
  x=$(mk "$s" "$D1" o.txt=o); dv "$x"
  code 0 && eq "$(prf 2 '.title | length')" 256 &&
      eq "$(prf 2 '.title | .[-10:]')" " (+1 more)" &&
    eq "$(prf 2 '.title | .[243:246]')" "..."
}
t_a_text_above_the_limit_is_cut_and_the_title_has_all_the_commits() {
  local tip pad
  pad=$(printf 'p%.0s' $(seq 1 90))
  tip=$(many 700 "$BASE" Commit "$pad"); dv "$tip"
  code 0 && eq "$(prf 2 '.title | endswith(" (+699 more)")')" true &&
    eq "$(prf 2 '.title | startswith("Commit 700 ")')" true &&
    eq "$(prf 2 '.body | length | . >= 59000 and . <= 60010')" true &&
    eq "$(prf 2 '[.body | split("\n")[] | select(length > 0)] | last')" \
      "- ..." &&
    eq "$(prf 2 '.body | split("\n") | first | startswith("- Commit 1 ")')" true
}
t_the_commits_come_from_all_the_pages() {
  local tip
  tip=$(many 120 "$BASE" Work x); dv "$tip"
  code 0 && eq "$(prf 2 .title)" "Work 120 x (+119 more)" &&
      eq "$(prf 2 '[.body | split("\n")[] | select(length > 0)] | length')" 120
}
t_the_title_and_the_text_follow_the_branch_when_they_were_made_here() {
  dv "$D1"; code 0 || return 1
  mark; dv "$D2"
  code 0 && eq "$(prf 2 .title)" "Add two (+1 more)" &&
    eq "$(prf 2 .body)" $'- Add one\n- Add two' &&
    since_is "updateRefs pr-edit"
}
t_a_text_that_someone_wrote_stays_when_the_branch_moves() {
  dv "$D1"; fm pr-set 2 '.body = "my own words"'
  dv "$D2"
  code 0 && eq "$(prf 2 .body)" "my own words" &&
      eq "$(prf 2 .title)" "Add two (+1 more)"
}
t_a_title_and_a_text_that_someone_wrote_stay_when_the_branch_moves() {
  dv "$D1"; fm pr-set 2 '.title = "My own title" | .body = "my own words"'
  mark; dv "$D2"
  code 0 && since_is "updateRefs" && eq "$(prf 2 .title)" "My own title" &&
      eq "$(prf 2 .body)" "my own words"
}
t_a_plan_without_drafts_has_one_pull_request_after_two_runs() {
  : >"$FAKE/no-drafts"; dlv dev; code 0 || return 1
  grep -qx "pr-open 2 draft=false" "$FAKE/log" || return 1
  mark; dlv dev; code 0 && since_is "" && eq "$(nlog pr-open)" 1
}

# ---------- release ----------

# rel_world: a mirror, two old releases and the files of a release.
rel_world() {
  : >"$FAKE/mirror-yml"
  tag_it v1.0.0 v1.1.0
  jq -nc '[
    {head_branch: "v1.0.0", event: "push", status: "completed",
      conclusion: "success", created_at: "2026-11-20T10:00:00Z"},
    {head_branch: "v1.1.0", event: "push", status: "completed",
      conclusion: "success", created_at: "2026-12-10T10:00:00Z"}
  ]' >"$FAKE/runs.json"
  fm main "$REL"
}
# mt VERSION...: a mirror.yml with one mirror-tree line per VERSION.
mt() {
  local v
  for v in "$@"; do
    printf '      - uses: rolfsimoes/gh-bot-flow/mirror-tree@%s\n' "$v"
  done >"$FAKE/mirror-yml"
}
t_release_takes_a_mirror_tree_of_its_own_version() {
  rel_world; mt "v$(cat "$ROOT/VERSION")"; rls v1.2.3
  code 0
}
t_release_refuses_a_mirror_tree_of_an_older_version() {
  rel_world; mt v0.1.0; rls v1.2.3
  code 1 && has "org/app publishes with bot-flow v0.1.0" && is_log ""
}
# Two versions of mirror-tree: no single version to compare with.
t_release_refuses_a_mirror_yml_with_two_versions_of_mirror_tree() {
  rel_world; mt "v$(cat "$ROOT/VERSION")" v0.1.0; rls v1.2.3
  code 1 && has "calls mirror-tree at more than one version" &&
    has "v0.1.0" && is_log ""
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
GONE='AGENTS.md CLAUDE.md llms.txt docs/AGENTS.md sub/llms.txt
.github/workflows/sync-fork.yml .github/workflows/upstream-pr.yml
.github/workflows/mirror.yml .github/workflows/prumo.yml
.github/dependabot.yml .github/bot-flow.toml .prumo/check
.prumo/tests/test_x.sh'
t_release_does_every_step() {
  rel_world; rls v1.2.3
  local want="  ok  the public files of v1.2.3 are in app-v1.2.3"$'\n'
  want+="Run there what .github/workflows/check.yml runs, with the tag "
  want+="v1.2.3. When all of it passes, give the owner these commands:"$'\n'
  want+="  git switch main && git pull --ff-only && git tag v1.2.3 && "
  want+="git push origin v1.2.3"
  code 0 && eq "$(tail -n 3 <<<"$OUT")" "$want" && is_log ""
}
t_release_writes_the_public_files_as_a_work_tree() {
  rel_world; rls v1.2.3; code 0 || return 1
  local f=$FAKE/cwd/app-v1.2.3 e
  eq "$(git -C "$f" ls-files -z | tr '\0' '\n' | LC_ALL=C sort)" \
    "$(LC_ALL=C sort <<<"$KEPT")" || return 1
  for e in $GONE; do
    [ ! -e "$f/$e" ] || { echo "# left in the folder: $e"; return 1; }
  done
  eq "$(cat "$f/docs/a b.md")" spaced && eq "$(cat "$f/ignored.txt")" i &&
    eq "$(git -C "$f" ls-files -s src/run.sh | cut -c1-6)" 100755 &&
        [ -x "$f/src/run.sh" ] &&
    eq "$(git -C "$f" ls-files -s README.md | cut -c1-6)" 100644 &&
        [ ! -x "$f/README.md" ] &&
    ! git -C "$f" rev-parse -q --verify HEAD >/dev/null
}
t_release_keeps_the_index_equal_to_the_files() {
  rel_world; rls v1.2.3; code 0 || return 1
  local f=$FAKE/cwd/app-v1.2.3
  eq "$(git -C "$f" diff --name-only | wc -l | tr -d ' ')" 0 &&
      eq "$(git -C "$f" ls-files --others | wc -l | tr -d ' ')" 0
}
t_release_changes_nothing_in_the_project() {
  rel_world; local before; before=$(G for-each-ref | sort | tr '\n' ' ')
  rls v1.2.3
  code 0 && is_log "" && eq "$(G for-each-ref | sort | tr '\n' ' ')" "$before"
}
t_release_takes_a_folder() {
  rel_world
  rls v1.2.3 out
  code 0 && has "are in out" && [ -d "$FAKE/cwd/out/.git" ] &&
      [ ! -e "$FAKE/cwd/app-v1.2.3" ]
}
t_release_takes_a_folder_with_a_space() {
  rel_world
  rls v1.2.3 "my folder"
  code 0 && has "are in my folder" && [ -f "$FAKE/cwd/my folder/README.md" ]
}
t_release_takes_the_folder_before_the_project() {
  rel_world; run release v1.2.3 out -R org/app; code 0 && [ -d "$FAKE/cwd/out" ]
}
t_release_refuses_a_folder_that_exists() {
  rel_world
  mkdir "$FAKE/cwd/out"
  rls v1.2.3 out
  code 1 && has "out exists already." && is_log ""
}
t_release_refuses_the_default_folder_when_it_exists() {
  rel_world
  mkdir "$FAKE/cwd/app-v1.2.3"
  rls v1.2.3
  code 1 && has "app-v1.2.3 exists already." && is_log "" &&
    [ -z "$(ls -A "$FAKE/cwd/app-v1.2.3")" ]
}
t_release_refuses_two_folders() {
  rel_world
  rls v1.2.3 a b
  code 1 && [ ! -e "$FAKE/cwd/a" ] && is_log ""
}
t_release_needs_a_tag() {
  rel_world
  run release -R org/app
  code 1 && is_log "" && [ -z "$(ls -A "$FAKE/cwd")" ]
}
t_release_refuses_a_tag_that_is_not_of_the_form() {
  rel_world
  local t
  for t in 1.2.3 v1.2 v1.2.3-rc1 v01.2.3 v1.2.3.4 V1.2.3 v1.2.x latest \
    'v1.2.3 ' v-1.2.3 v1.2.3+b; do
    rls "$t"
    code 1 && has "$t is not of the form vMAJOR.MINOR.PATCH." && is_log "" ||
        { echo "# for '$t'"; return 1; }
  done
}
t_release_takes_the_tags_of_the_form() {
  rel_world; tag_it v9.0.0
  local t
  for t in v10.20.30 v9.0.1; do
    rls "$t" "f-$t"
    code 0 && has "are in f-$t" || { echo "# for $t"; return 1; }
  done
}
t_release_takes_the_first_tag() {
  rel_world
  : >"$FAKE/tags"
  rm -f "$FAKE/runs.json"
  G update-ref -d refs/tags/v1.0.0
  G update-ref -d refs/tags/v1.1.0
  rls v0.0.0; code 0 && has "are in app-v0.0.0"
}
t_release_refuses_a_tag_that_exists() {
  rel_world
  rls v1.1.0
  code 1 && has "the tag v1.1.0 exists already in org/app." && is_log ""
}
t_release_refuses_a_tag_lower_than_the_last_release() {
  rel_world
  tag_it v1.3.0
  rls v1.2.5
  code 1 && has "v1.2.5 is lower than the last release, v1.3.0." && is_log ""
}
t_release_compares_the_numbers_not_the_letters() {
  rel_world
  tag_it v1.9.0 v1.10.0
  rls v1.9.5
  code 1 && has "v1.9.5 is lower than the last release, v1.10.0." || return 1
  rls v1.10.1; code 0
}
t_release_does_not_count_the_tags_of_other_forms() {
  rel_world
  tag_it v9.9.9-rc1 nightly v2.0 v1.1.0.1
  rls v1.1.1
  code 0 && has "are in app-v1.1.1"
}
t_release_refuses_a_project_without_a_mirror() {
  rel_world; rm "$FAKE/mirror-yml"; rls v1.2.3
  code 1 &&
      said "org/app has no mirror." \
        "To set it up: gh bot-flow mirror org/app" &&
      is_log ""
}
t_release_looks_at_the_form_before_the_mirror() {
  rel_world
  rm "$FAKE/mirror-yml"
  rls 1.2.3
  code 1 && has "1.2.3 is not of the form vMAJOR.MINOR.PATCH."
}
t_release_looks_at_the_tag_before_the_mirror() {
  rel_world
  rm "$FAKE/mirror-yml"
  rls v1.1.0
  code 1 && has "the tag v1.1.0 exists already in org/app."
}

# ---------- deliver ----------

# dlv BRANCH [FLAG...]: the step that the action runs after the checks.
# It gives --commit, the head that the run checked, unless the test gives
# one or the branch is not in the fork.
dlv() {
  local a=("$@")
  if [ $# -gt 0 ] && [[ " $* " != *" --commit "* ]] &&
      [ "$(fb "$1")" != none ]; then a+=(--commit "$(fb "$1")"); fi
  run deliver "${a[@]}" -R org/app
}
# hand BRANCH [FLAG...]: a person or an agent runs deliver by hand.
hand() { run deliver "$@" -R org/app; }
# dopen BRANCH: the number of open pull requests from deliver/BRANCH.
dopen() {
  jq -r --arg b "deliver/$1" \
    '[.[] | select(.state == "open" and .head.ref == $b)] | length' \
    "$FAKE/pulls.json"
}
# delivered N BRANCH: ended well; pull request N is an open draft from
# deliver/BRANCH.
delivered() {
  code 0 && is_draft "$1" && eq "$(prf "$1" .head.ref)" "deliver/$2" &&
      eq "$(prf "$1" .base.ref)" main
}

t_help_lists_deliver() {
  local dp="as a draft pull request"
  run --help
  code 0 &&
      said "deliver" \
        "Hand the checked work of a branch to the project, $dp"
}
t_deliver_help() {
  run deliver --help
  code 0 &&
      said "BRANCH" "--to BASE" "--commit SHA" "--dry-run" "--event NAME" \
        "deliver/" "10" "bot-flow-deliver.yml" &&
      is_log ""
}
t_deliver_needs_a_branch() {
  dlv
  code 1 && has "tell which branch to deliver." && is_log ""
}
t_deliver_takes_one_branch() {
  dlv dev hotfix/x
  code 1 && has "only one branch at a time." && is_log ""
}
t_deliver_refuses_an_unknown_flag() {
  dlv dev --nope
  code 1 && has "unknown flag --nope." && is_log ""
}
t_deliver_flags_belong_to_deliver() {
  rls v1.2.3 --commit "$D2"; code 1 && has "unknown flag --commit." || return 1
  rls v1.2.3 --to main; code 1 && has "unknown flag --to." || return 1
  rls v1.2.3 --event push; code 1 && has "unknown flag --event."
}

t_deliver_opens_a_draft_from_the_delivery_branch() {
  dlv dev
  delivered 2 dev && eq "$(fb deliver/dev)" "$D2" && eq "$(fb dev)" "$D2" &&
    eq "$(prf 2 .title)" "Add two (+1 more)" &&
        eq "$(prf 2 .body)" $'- Add one\n- Add two' &&
    has "#2 is open as a draft" && has "$URL/2" && is_log "updateRefs pr-open"
}
t_deliver_asks_no_review_and_marks_nothing_ready() {
  dlv dev
  delivered 2 dev && ! grep -Eq '^(review|assign|ready) ' "$FAKE/log" &&
    eq "$(prf 2 '.requested_reviewers | length')" 0 && hasnt "ready for review"
}
t_deliver_does_not_wait_for_checks() {
  chk "$BUSY"
  dlv dev
  delivered 2 dev && eq "$(cat "$FAKE/checks.reads" 2>/dev/null || echo 0)" 0
}
# --dry-run: the question that the workflow asks before its checks.
# 0: something to deliver; 10: nothing, with the reason. Changes nothing.
dry() { dlv "$@" --dry-run; }
t_deliver_dry_run_says_there_is_something_to_deliver_and_changes_nothing() {
  dry dev
  code 0 && has "dev has something to deliver" && is_log "" &&
      eq "$(fb deliver/dev)" none
}
t_deliver_dry_run_says_nothing_for_a_branch_that_is_gone() {
  dry nope
  code 10 && has "bob/app has no branch nope" && is_log ""
}
t_deliver_dry_run_says_nothing_for_the_push_of_the_return() {
  fm mark dev "$D2"
  dry dev
  local nd="nothing to deliver."
  code 10 &&
      has "the return of bot-flow wrote dev at ${D2:0:7}, so there is $nd" &&
      is_log ""
}
t_deliver_dry_run_goes_on_when_the_agent_pushed_after_the_return() {
  local d3
  fm mark dev "$D2"
  d3=$(mk "Add three" "$D2" three.txt=three); fm push dev "$d3"
  dry dev
  code 0 && has "dev has something to deliver"
}
t_deliver_dry_run_says_nothing_when_main_has_it_all() {
  fm push dev "$BASE"
  dry dev
  code 10 && has "dev has nothing that main lacks" && is_log ""
}
t_deliver_dry_run_says_nothing_for_a_commit_that_is_not_the_head_any_more() {
  dry dev --commit "$D1"
  code 10 && has "dev is at ${D2:0:7} now" && is_log ""
}
t_deliver_dry_run_belongs_to_deliver() {
  rls v1.2.3 --dry-run
  code 1 && has "unknown flag --dry-run."
}
# A run asked for (workflow_dispatch) delivers the commits that the return
# left, after the checks.
t_deliver_dry_run_of_a_run_someone_asked_for_goes_past_the_mark() {
  fm mark dev "$D2"
  dry dev --event workflow_dispatch
  code 0 && has "dev has something to deliver" && is_log ""
}
t_deliver_dry_run_of_a_push_stops_at_the_mark() {
  fm mark dev "$D2"
  dry dev --event push
  code 10 && has "the return of bot-flow wrote dev" && is_log ""
}
t_deliver_refuses_an_odd_event() {
  dry dev --event 'x y'
  code 1 && has "is not the name of an event" && is_log ""
}
# The step after the checks of such a run delivers the head, mark or not.
t_deliver_step_delivers_the_commit_that_the_return_wrote() {
  fm mark dev "$D2"
  dlv dev
  delivered 2 dev
}
# By hand, deliver starts the workflow of the fork: checks first, then
# delivery. Any branch can go this way, also one off the list.
t_deliver_by_hand_starts_the_workflow_of_the_fork() {
  hand dev
  code 0 && is_log "dispatch" &&
      grep -Fqx "dispatch bot-flow-deliver.yml dev bob/app" "$FAKE/log" &&
    eq "$(fb deliver/dev)" none && eq "$(dopen dev)" 0 &&
    has "https://github.com/bob/app/actions/workflows/bot-flow-deliver.yml"
}
t_deliver_by_hand_takes_any_branch() {
  fm push spike/idea "$D1"
  hand spike/idea
  code 0 &&
      grep -Fqx "dispatch bot-flow-deliver.yml spike/idea bob/app" \
        "$FAKE/log" &&
      eq "$(fb deliver/spike/idea)" none
}
t_deliver_by_hand_after_the_return_starts_the_workflow_too() {
  fm mark dev "$D2"
  hand dev
  code 0 && grep -Fqx "dispatch bot-flow-deliver.yml dev bob/app" "$FAKE/log" &&
      eq "$(fb deliver/dev)" none
}
t_deliver_by_hand_says_when_the_workflow_cannot_start() {
  echo 1 >"$FAKE/workflow-fail"
  hand dev
  code 1 &&
    has "could not start the workflow bot-flow-deliver.yml of bob/app" &&
    is_log ""
}
t_deliver_dry_run_by_hand_only_answers() {
  run deliver dev --dry-run -R org/app
  code 0 && has "dev has something to deliver" && is_log ""
}
t_deliver_by_hand_needs_the_branch_in_the_fork() {
  hand nope
  code 1 && has "bob/app has no branch nope" && is_log ""
}
t_deliver_by_hand_refuses_a_target() {
  hand dev --to main
  code 1 && has "--to goes only with --commit" && is_log "" &&
      eq "$(fb deliver/dev)" none
}
t_deliver_takes_a_fork_for_its_parent() {
  run deliver dev -R bob/app --commit "$D2"
  delivered 2 dev
}
t_deliver_takes_a_hotfix_branch() {
  fm push hotfix/login "$D1"
  dlv hotfix/login
  delivered 2 hotfix/login && eq "$(fb deliver/hotfix/login)" "$D1" &&
      eq "$(prf 2 .title)" "Add one"
}
t_deliver_puts_a_hotfix_beside_the_work_that_waits() {
  dlv dev; delivered 2 dev || return 1
  fm push hotfix/login "$D1"
  dlv hotfix/login
  delivered 3 hotfix/login && is_draft 2 && eq "$(dopen dev)" 1 &&
      eq "$(dopen hotfix/login)" 1
}
t_deliver_updates_the_pull_that_waits_and_makes_it_a_draft_again() {
  local d3
  dlv dev; delivered 2 dev || return 1
  fm pr-set 2 '.draft = false'
  d3=$(mk "Add three" "$D2" three.txt=three)
  fm push dev "$d3"
  mark
  dlv dev
  code 0 && is_draft 2 && eq "$(fb deliver/dev)" "$d3" && eq "$(dopen dev)" 1 &&
    since_is "convert-to-draft updateRefs pr-edit" &&
        eq "$(prf 2 .title)" "Add three (+2 more)"
}
t_deliver_draft_comes_before_the_move() {
  local d3
  dlv dev; fm pr-set 2 '.draft = false'
  d3=$(mk "Add three" "$D2" three.txt=three)
  fm push dev "$d3"
  echo 1 >"$FAKE/draft-fails"
  dlv dev
  code 1 && eq "$(fb deliver/dev)" "$D2" && eq "$(prf 2 .draft)" false
}
t_deliver_keeps_a_title_that_a_person_wrote() {
  local d3
  dlv dev
  fm pr-set 2 '.title = "My own title"'
  d3=$(mk "Add three" "$D2" three.txt=three)
  fm push dev "$d3"
  dlv dev
  code 0 && eq "$(prf 2 .title)" "My own title"
}
t_deliver_the_same_commit_again_changes_nothing() {
  dlv dev; mark
  dlv dev
  code 0 && is_draft 2 && since_is ""
}
t_deliver_the_same_commit_again_leaves_a_ready_pull_ready() {
  dlv dev; fm pr-set 2 '.draft = false'; mark
  dlv dev
  code 0 && eq "$(prf 2 .draft)" false && since_is "" && has "#2 is open"
}
t_deliver_a_conflict_on_a_ready_pull_says_it_stays_ready() {
  dlv dev; fm pr-set 2 '.draft = false'
  fm mergeable false
  dlv dev
  code 1 && has "#2 has a conflict with main." &&
      has "The pull request stays ready: $URL/2" && hasnt "no drafts"
}
t_deliver_refuses_a_pull_of_the_branch_into_another_base() {
  dlv dev; fm pr-set 2 '.base.ref = "other"'; mark
  dlv dev
  code 1 &&
    has "#2 comes from deliver/dev and goes into other, not into main." &&
    hasnt "--to" && since_is ""
}
t_deliver_does_not_need_all_of_main() {
  local m
  m=$(mk "Other work" "$BASE" other.txt=o)
  fm main "$m"
  dlv dev
  delivered 2 dev && hasnt "lacks"
}
t_deliver_stops_on_a_conflict_and_leaves_a_draft() {
  fm mergeable false
  dlv dev
  code 1 && has "#2 has a conflict with main." && is_draft 2 &&
      eq "$(fb deliver/dev)" "$D2"
}
t_deliver_does_not_take_an_unknown_answer_for_a_conflict() {
  fm mergeable null
  dlv dev
  delivered 2 dev && has "GitHub has not looked for a conflict yet"
}
t_deliver_with_nothing_new_ends_well() {
  fm push dev "$BASE"
  dlv dev
  code 0 && has "dev has nothing that main lacks" && is_log ""
}
t_deliver_skips_a_commit_that_is_not_the_head_any_more() {
  dlv dev --commit "$D1"
  code 0 && has "dev is at ${D2:0:7} now" && eq "$(fb deliver/dev)" none &&
      is_log ""
}
t_deliver_delivers_the_given_commit_when_it_is_the_head() {
  dlv dev --commit "$D2"
  delivered 2 dev
}
t_deliver_refuses_an_odd_commit() {
  dlv dev --commit 'x y'
  code 1 && has "is not a commit" && is_log ""
}
t_deliver_to_the_main_branch_by_name() {
  dlv dev --to main
  delivered 2 dev
}
t_deliver_refuses_a_delivery_branch() {
  fm push deliver/dev "$D2"
  dlv deliver/dev
  code 1 && has "deliver/dev is a delivery branch." && is_log ""
}
t_deliver_refuses_the_main_branch() {
  dlv main
  code 1 && has "main is the main branch of org/app." && is_log ""
}
t_deliver_refuses_a_base_that_is_a_delivery_branch() {
  dlv dev --to deliver/x
  code 1 && has "deliver/x is a delivery branch." && is_log ""
}
t_deliver_refuses_an_odd_branch_name() {
  local b
  for b in 'a..b' 'a b' 'a/' '/a' 'a//b' 'a.lock' "a$(printf '\t')b"; do
    dlv "$b"
    code 1 && has "is not a name of a branch that this command takes." ||
        { echo "# $b"; return 1; }
  done
  is_log ""
}
t_deliver_refuses_a_missing_branch() {
  dlv nope
  code 1 && has "bob/app has no branch nope." && is_log ""
}
t_deliver_refuses_while_the_fork_has_a_branch_named_deliver() {
  fm push deliver "$D1"
  dlv dev
  code 1 && has "bob/app has a branch named deliver" && is_log ""
}
t_deliver_refuses_without_a_fork() {
  rm "$FAKE/fork"
  dlv dev
  code 1 && has "bob has no fork of org/app." && is_log ""
}
t_deliver_keeps_a_commit_put_on_the_delivery_branch() {
  local x d3
  dlv dev
  x=$(mk "By hand" "$D2" hand.txt=h)
  fm push deliver/dev "$x"
  d3=$(mk "Add three" "$D2" three.txt=three)
  fm push dev "$d3"
  mark
  dlv dev
  code 1 && has "deliver/dev of bob/app has commits that" &&
      eq "$(fb deliver/dev)" "$x" && since_is ""
}
# Only the pull request of deliver/BRANCH counts. Other branches are not
# a concern of deliver.
t_deliver_looks_only_at_the_pull_request_of_its_delivery_branch() {
  fm open-pr dev "$D2" false Old "" >/dev/null
  fm push bot-flow-pr "$D2"
  fm open-pr bot-flow-pr "$D2" false Old "" >/dev/null
  dlv dev
  delivered 4 dev
}
t_deliver_on_a_plan_without_drafts_opens_it_ready() {
  touch "$FAKE/no-drafts"
  dlv dev
  code 0 && has "has no drafts" &&
      eq "$(prf 2 '[.state, .draft] | join(" ")')" "open false"
}
t_deliver_moves_the_branch_only_from_where_it_read_it() {
  echo "push deliver/dev $D1" >"$FAKE/ev-after-branch-read"
  dlv dev
  code 1 && has "deliver/dev of bob/app moved just now" &&
      eq "$(fb deliver/dev)" "$D1"
}

# ---------- follow and clean: the return (dry runs are in test_flow) ----------

t_help_lists_follow_and_clean() {
  run --help
  code 0 &&
      said "follow" "Make the fork follow the project" "clean" \
        "Clean the work branches of the fork after a pull request was accepted"
}
t_follow_help() {
  run follow --help
  code 0 && said "--sha SHA" "--main NAME" "--branch NAME" "-R" &&
      hasnt "--keep" && is_log ""
}
t_clean_help() {
  run clean --help
  code 0 &&
      said "--sha SHA" "--main NAME" "--keep" "deliver/" \
        "keeps only the commits that are not accepted" &&
    hasnt "--branch" && is_log ""
}
t_follow_refuses_keep_and_clean_refuses_branch() {
  run follow --keep dev -R org/app
  code 1 && has "unknown flag --keep." || return 1
  run clean --branch main -R org/app; code 1 && has "unknown flag --branch."
}
t_follow_and_clean_refuse_an_odd_sha() {
  run follow --sha nope -R org/app
  code 1 && has "nope is not the sha of a commit." || return 1
  run clean --sha nope -R org/app
  code 1 && has "nope is not the sha of a commit."
}
t_clean_refuses_an_odd_kept_branch() {
  run clean --keep 'a..b' -R org/app --main main --sha "$D2"
  code 1 && has "is not a name of a branch that this command takes." || return 1
  run clean --keep 'deliver/x' -R org/app --main main --sha "$D2"
  code 1 && has "deliver/x is a delivery branch."
}
t_follow_outside_a_repository_asks_for_the_name() {
  run follow
  code 1 && has "this folder is not a GitHub repository." && is_log ""
}

# ---------- the run ----------

TPL=$(mktemp -d)
RES=$(mktemp -d)
trap 'rm -rf "$TPL" "$RES"' EXIT
build_template
names=()
# COMMANDS_ONLY=TEXT runs only the tests that have TEXT in their names.
for t in $(declare -F | awk '$3 ~ /^t_/ { print $3 }'); do
  case $t in *"${COMMANDS_ONLY:-}"*) names+=("$t") ;; esac
done
count=${#names[@]} failed=0 n=0 running=0
for t in "${names[@]}"; do
  n=$((n + 1))
  (
    setup
    if "$t" >"$RES/$n.out" 2>&1; then
      echo ok >"$RES/$n.r"
    else
      echo fail >"$RES/$n.r"
    fi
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
