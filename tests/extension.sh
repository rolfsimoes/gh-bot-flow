#!/usr/bin/env bash
# Tests of gh bot-flow against the stand-in tests/fake/gh.
# No request reaches GitHub.
# shellcheck disable=SC2001 # sed indents every line of the output
set -uo pipefail
unset CDPATH
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export PATH="$ROOT/tests/fake:$PATH"
failed=0 count=0
SEC=$ROOT/templates/agents-section.md
# sec: the section of the template. A missing one gives a text that
# no code matches.
sec() {
  if [ -f "$SEC" ]; then
    cat "$SEC"
  else
    printf '<!-- bot-flow -->\nthe template is missing\n<!-- /bot-flow -->\n'
  fi
}

setup() {
  FAKE=$(mktemp -d); export FAKE
  echo "gist, read:org, repo, workflow" >"$FAKE/scopes"
  echo ana@example.org >"$FAKE/email"
  echo "org/app Organization false true main true true" >"$FAKE/info"
  echo 409 >"$FAKE/refs"
  echo "repo, workflow" >"$FAKE/agent-scopes"
  echo none >"$FAKE/role"
  : >"$FAKE/secrets"; : >"$FAKE/log"
}
run() {
  OUT=$("$ROOT/gh-bot-flow" "$@" 2>&1 <<<"${TOKEN_IN-good-token}")
  CODE=$?
}
has() {
  grep -Fq -- "$1" <<<"$OUT" || {
    echo "# missing: $1"
    echo "$OUT" | sed 's/^/#   /'
    return 1
  }
}
code() {
  [ "$CODE" = "$1" ] || {
    echo "# exit $CODE, not $1"
    echo "$OUT" | sed 's/^/#   /'
    return 1
  }
}
# same A B: the two files are equal byte for byte.
same() {
  cmp -s "$1" "$2" || {
    echo "# $1 is not as expected:"
    diff "$2" "$1" 2>&1 | sed 's/^/#   /'
    return 1
  }
}
# added FILE: the file with the section added at its end, after an empty line.
added() {
  if [ -s "$1" ]; then cat "$1"; [ -z "$(tail -c1 "$1")" ] || echo; echo; fi
  sec
}
# fresh: the text of a new AGENTS.md.
fresh() { printf '# Agent rules\n\n'; sec; }
# llms_ok NEW OLD: NEW is OLD, an empty line, and the section
# "## For agents" with one item.
llms_ok() {
  local n; n=$(wc -c <"$2" | tr -d ' ')
  head -c "$n" "$1" | cmp -s - "$2" || {
    echo "# the old llms.txt changed"
    return 1
  }
  tail -c +$((n + 1)) "$1" >"$FAKE/rest"
  if [ -z "$(sed -n 1p "$FAKE/rest")" ] &&
    [ "$(grep -c . "$FAKE/rest")" = 2 ] &&
    [ "$(grep . "$FAKE/rest" | sed -n 1p)" = "## For agents" ] &&
    [ "$(grep . "$FAKE/rest" | sed -n 2p | cut -c1-26)" = \
      "- [AGENTS.md](AGENTS.md): " ]; then
    return 0
  fi
  echo "# bad end of llms.txt:"; sed 's/^/#   /' "$FAKE/rest"; return 1
}
# logged WORD: the log has a line that starts with WORD.
logged() { grep -q "^$1" "$FAKE/log"; }
log_is() {
  [ "$(tr '\n' ' ' <"$FAKE/log")" = "$1" ] || {
    echo "# log: $(tr '\n' ' ' <"$FAKE/log")"
    return 1
  }
}

t_a_new_mirror_does_every_step() {
  run mirror org/app --yes
  code 0 && log_is "create secret branch put mirror.yml  put check.yml  pr " &&
    has "https://github.com/org/app/pull/1" && has "target_name=ana" &&
    [ "$(cat "$FAKE/saved")" = good-token ] &&
    cmp -s "$FAKE/bot-flow-mirror-mirror.yml" \
      "$ROOT/templates/workflows/mirror.yml" &&
    cmp -s "$FAKE/bot-flow-mirror-check.yml" "$ROOT/templates/check.yml"
}
t_the_token_is_never_shown() {
  run mirror org/app --yes
  code 0 && ! grep -q good-token <<<"$OUT"
}
t_the_current_folder_gives_the_repository() {
  run mirror --yes
  code 0 && has "org/app  ->  ana/app"
}
t_a_second_run_changes_nothing_after_the_merge() {
  run mirror org/app --yes
  cp "$FAKE/bot-flow-mirror-mirror.yml" "$FAKE/main-mirror.yml"
  cp "$FAKE/bot-flow-mirror-check.yml" "$FAKE/main-check.yml"
  : >"$FAKE/log"
  run mirror org/app
  code 0 && log_is "" && has "git tag v1.0.0"
}
t_a_second_run_before_the_merge_uses_the_same_pull_request() {
  run mirror org/app --yes; : >"$FAKE/log"; run mirror org/app --yes
  code 0 &&
    log_is "put mirror.yml sha=sha-of-file put check.yml sha=sha-of-file " &&
    has "pull/1"
}
t_without_a_yes_nothing_changes() { run mirror org/app; code 1 && log_is ""; }
t_a_weak_token_is_not_saved() {
  TOKEN_IN=weak-token run mirror org/app --yes
  code 1 && has "cannot write to ana/app" && [ ! -e "$FAKE/saved" ]
}
t_a_token_of_another_account_is_not_saved() {
  TOKEN_IN=other-token run mirror org/app --yes
  code 1 && has "is of bob" && [ ! -e "$FAKE/saved" ]
}
t_a_refused_token_is_not_saved() {
  TOKEN_IN=bad run mirror org/app --yes
  code 1 && has "GitHub refused the token" && [ ! -e "$FAKE/saved" ]
}
t_an_empty_token_is_refused() {
  TOKEN_IN='' run mirror org/app --yes
  code 1 && has "no token was given"
}
t_new_token_replaces_the_saved_one() {
  echo "MIRROR_TOKEN 2026-05-01T10:00:00Z" >"$FAKE/secrets"
  echo public >"$FAKE/public"
  echo 422 >"$FAKE/refs"
  echo x >"$FAKE/main-mirror.yml"
  cp "$ROOT/templates/check.yml" "$FAKE/main-check.yml"
  run mirror org/app --yes --new-token; code 0 && log_is "secret "
}
t_a_public_repository_with_files_gets_a_note() {
  echo public >"$FAKE/public"
  touch "$FAKE/files"
  run mirror org/app
  has "NOTE: it has files"
}
t_a_private_repository_of_the_same_name_is_refused() {
  echo private >"$FAKE/public"
  run mirror org/app --yes
  code 1 && has "is private" && log_is ""
}
# A moved project: GitHub redirects the old address.
t_the_old_address_of_a_moved_project_is_not_the_public_repository() {
  echo "org/app private" >"$FAKE/moved"; run mirror org/app --yes
  code 0 && log_is "create secret branch put mirror.yml  put check.yml  pr " &&
    has "ana/app is now the old address of org/app" &&
    has "git remote -v" && has "git remote set-url origin https://github.com/org/app.git" && ! grep -q "is private" <<<"$OUT"
}
t_the_old_address_is_told_before_the_question() {
  echo "org/app private" >"$FAKE/moved"
  run mirror org/app
  code 1 && log_is "" && has "ana/app is now the old address of org/app"
}
t_the_old_address_of_a_public_project_is_not_the_public_repository() {
  echo "org/app public" >"$FAKE/moved"
  run mirror org/app
  has "create the public repository ana/app"
}
t_the_old_address_is_not_told_for_a_project_that_did_not_move() {
  run mirror org/app
  has "create the public repository ana/app" &&
    ! grep -q "old address" <<<"$OUT"
}
t_a_failed_look_at_the_public_repository_stops_the_mirror() {
  touch "$FAKE/public-403"; refused "could not read ana/app"
}
t_an_odd_answer_about_the_public_repository_stops_the_mirror() {
  local answer
  for answer in "" "null null" "org/app" "a note
org/app private"; do
    echo "$answer" >"$FAKE/moved"; refused "could not read ana/app" || return 1
  done
}
t_the_name_of_the_public_repository_is_the_same_in_other_letters() {
  echo "Ana/App public" >"$FAKE/moved"
  run mirror org/app
  has "ana/app exists and is public"
}
t_the_own_check_of_the_repository_is_kept() {
  cp "$ROOT/templates/check.yml" "$FAKE/main-check.yml"
  run mirror org/app --yes
  code 0 && log_is "create secret branch put mirror.yml  pr "
}
t_a_check_that_cannot_be_called_is_refused() {
  echo "on: push" >"$FAKE/main-check.yml"
  run mirror org/app --yes
  code 1 && has "workflow_call" && log_is ""
}
refused() { run mirror org/app --yes; code 1 && has "$1" && log_is ""; }
t_a_personal_repository_is_refused() {
  echo "org/app User false true main true true" >"$FAKE/info"
  refused "not in an organization"
}
t_a_fork_is_refused() {
  echo "org/app Organization true true main true true" >"$FAKE/info"
  refused "is a fork"
}
t_an_administrator_is_needed() {
  echo "org/app Organization false false main true true" >"$FAKE/info"
  refused "not an administrator"
}
t_a_public_email_is_needed() { echo >"$FAKE/email"; refused "no public email"; }
t_the_workflow_scope_is_needed() {
  echo "repo" >"$FAKE/scopes"
  refused "gh auth refresh -s workflow"
}
# A new public repository: the saved token does not reach it, so the
# token is asked again.
t_a_new_public_repository_asks_for_a_token_also_when_one_is_saved() {
  echo "MIRROR_TOKEN 2026-05-01T10:00:00Z" >"$FAKE/secrets"; run mirror org/app
  code 1 && has "save a token in org/app" && log_is ""
}
t_a_new_public_repository_gets_a_new_token_when_one_is_saved() {
  echo "MIRROR_TOKEN 2026-05-01T10:00:00Z" >"$FAKE/secrets"
  run mirror org/app --yes
  code 0 && log_is "create secret branch put mirror.yml  put check.yml  pr " &&
    [ "$(cat "$FAKE/saved")" = good-token ]
}
t_a_wrong_token_is_not_saved_for_a_new_public_repository_either() {
  echo "MIRROR_TOKEN 2026-05-01T10:00:00Z" >"$FAKE/secrets"
  TOKEN_IN=weak-token run mirror org/app --yes
  code 1 && has "cannot write to ana/app" && log_is "create " &&
    [ ! -e "$FAKE/saved" ]
}
t_an_existing_public_repository_does_not_ask_for_a_saved_token() {
  echo "MIRROR_TOKEN 2026-05-01T10:00:00Z" >"$FAKE/secrets"
  echo public >"$FAKE/public"
  TOKEN_IN='' run mirror org/app --yes
  code 0 && log_is "branch put mirror.yml  put check.yml  pr " &&
    ! has "Token" && has "the token is saved"
}
# The first run made the public repository, then stopped at the token.
# The saved token is older.
t_a_second_run_still_asks_for_the_token_that_the_first_one_did_not_get() {
  echo "MIRROR_TOKEN 2026-05-01T10:00:00Z" >"$FAKE/secrets"
  TOKEN_IN=weak-token run mirror org/app --yes
  code 1 || return 1
  : >"$FAKE/log"; run mirror org/app --yes
  code 0 && has "save a token in org/app" && has "older than ana/app" &&
    log_is "secret branch put mirror.yml  put check.yml  pr " &&
      [ "$(cat "$FAKE/saved")" = good-token ] || return 1
  : >"$FAKE/log"; cp "$FAKE/bot-flow-mirror-mirror.yml" "$FAKE/main-mirror.yml"
  cp "$FAKE/bot-flow-mirror-check.yml" "$FAKE/main-check.yml"
  run mirror org/app; code 0 && log_is "" && has "the token is saved"
}
# mirror_ready: the public repository and the token are in place.
mirror_ready() {
  echo public >"$FAKE/public"
  echo "MIRROR_TOKEN 2026-05-01T10:00:00Z" >"$FAKE/secrets"
}
# old_branch NAME MARK: the branch exists; its head is a merged pull
# request.
old_branch() {
  touch "$FAKE/$2"
  echo old1 >"$FAKE/head-$1"
  echo "old1 2026-12-01T10:00:00Z" >"$FAKE/closed-$1"
}
t_mirror_lists_the_old_branch_and_deletes_nothing_without_a_yes() {
  mirror_ready; old_branch bot-flow-mirror branch; run mirror org/app
  code 1 && has "  - delete the old branch bot-flow-mirror, already accepted" &&
    log_is "" && [ -e "$FAKE/branch" ]
}
t_mirror_makes_the_old_branch_again_after_the_yes() {
  mirror_ready; old_branch bot-flow-mirror branch; run mirror org/app --yes
  code 0 && log_is "delete branch put mirror.yml  put check.yml  pr " &&
    has "pull/1"
}
t_mirror_keeps_an_old_branch_that_moves_while_it_asks() {
  mirror_ready
  old_branch bot-flow-mirror branch
  echo new1 >"$FAKE/head-bot-flow-mirror.next"
  run mirror org/app --yes
  code 1 && has "changed just now" && log_is "" && [ -e "$FAKE/branch" ]
}
t_mirror_keeps_an_old_branch_that_gets_a_push_at_the_deletion() {
  mirror_ready; old_branch bot-flow-mirror branch; echo new1 >"$FAKE/late-push"
  run mirror org/app --yes
  code 1 && has "changed just now" && log_is "" &&
    [ "$(cat "$FAKE/head-bot-flow-mirror")" = new1 ]
}
t_mirror_uses_a_branch_that_was_not_merged() {
  mirror_ready
  old_branch bot-flow-mirror branch
  echo new1 >"$FAKE/head-bot-flow-mirror"
  run mirror org/app --yes
  code 0 && log_is "put mirror.yml  put check.yml  pr " &&
    ! has "delete the old branch"
}
t_mirror_uses_a_branch_whose_pull_request_was_closed_not_merged() {
  mirror_ready
  old_branch bot-flow-mirror branch
  echo "old1 " >"$FAKE/closed-bot-flow-mirror"
  run mirror org/app --yes
  code 0 && log_is "put mirror.yml  put check.yml  pr "
}
t_mirror_keeps_a_branch_with_an_open_pull_request() {
  mirror_ready; old_branch bot-flow-mirror branch; echo https://github.com/org/app/pull/1 >"$FAKE/pr"
  run mirror org/app --yes
  code 0 && log_is "put mirror.yml  put check.yml  " &&
    ! has "delete the old branch"
}
t_help_lists_deliver_and_release_and_not_ready() {
  run --help; code 0 || return 1
  ! grep -Eq -- '--exception|--replace' <<<"$OUT" || {
    echo "# old flags in the help"
    return 1
  }
  ! grep -Eq 'bot-flow ready|^  ready ' <<<"$OUT" || {
    echo "# ready is still in the help"
    return 1
  }
  re='^  deliver +Hand the checked work of a branch to the project,'
  re+=' as a draft pull request$'
  grep -Eq "$re" <<<"$OUT" || {
    echo "# no deliver:"
    echo "$OUT" | sed 's/^/#   /'
    return 1
  }
  grep -Eq '^  release +Show the public files of a version before its tag$' \
    <<<"$OUT" || {
    echo "# no release:"
    echo "$OUT" | sed 's/^/#   /'
    return 1
  }
}
t_help_and_wrong_use() {
  run --help; code 0 && has "COMMANDS" || return 1
  run mirror --help; code 0 && has "FLAGS" || return 1
  run nope; code 1 && has "unknown command" || return 1
  run mirror --nope; code 1 && has "unknown flag"
}

# ---------- init ----------

init() { TOKEN_IN=${TOKEN_IN-agent-token} run init org/app --yes "$@"; }
ALL_STEPS="triage accept fork secret-project secret-fork parents[]=abc "
ALL_STEPS+="dev=new-commit deliver=new-commit pr actions "
# The first pull request comes from deliver/dev, as every pull request of the
# flow: after its merge, the return resets dev.
t_init_opens_the_first_pull_request_from_deliver_dev() {
  init
  code 0 && [ "$(cat "$FAKE/pr-head")" = "bob:deliver/dev" ] &&
    [ "$(cat "$FAKE/deliver-dev")" = new-commit ]
}
t_init_moves_a_deliver_dev_that_is_there_to_the_head_of_dev() {
  echo old >"$FAKE/deliver-dev"
  init
  code 0 && [ "$(cat "$FAKE/deliver-dev")" = new-commit ] &&
    [ "$(cat "$FAKE/pr-head")" = "bob:deliver/dev" ]
}
t_init_stops_when_deliver_dev_has_commits_that_dev_lacks() {
  echo old >"$FAKE/deliver-dev"; touch "$FAKE/deliver-diverged"
  init
  code 1 && has "could not put deliver/dev of bob/app at the head of dev" &&
    ! grep -q "could not open the pull request" <<<"$OUT" &&
    has "If it has commits that dev lacks" &&
    has "https://github.com/bob/app/branches" && [ ! -e "$FAKE/pr-head" ]
}
t_init_does_every_step() {
  init
  code 0 && log_is "$ALL_STEPS" && has "https://github.com/org/app/pull/1" &&
    has "git clone --branch dev https://github.com/bob/app.git" &&
    [ "$(cat "$FAKE/saved-project")" = agent-token ]
}
# The token goes to the project and to the fork; the fork's workflows run.
t_init_saves_the_token_in_project_and_fork_and_turns_on_workflows() {
  init
  code 0 && logged secret-project && logged secret-fork && logged actions &&
    [ "$(cat "$FAKE/saved-fork")" = agent-token ] &&
      has "the token is saved in bob/app" &&
    has "the workflows of bob/app are on"
}
# A project with no check.yml gets the template, as mirror does.
t_init_adds_check_yml_when_the_project_has_none() {
  init
  code 0 &&
    cmp -s "$FAKE/tree-.github_workflows_check.yml" "$ROOT/templates/check.yml"
}
t_init_keeps_the_check_yml_of_the_project() {
  echo "name: Check" >"$FAKE/main-check.yml"; init
  code 0 && [ ! -e "$FAKE/tree-.github_workflows_check.yml" ]
}
# The push of init starts no delivery: the fork's workflows are turned on
# after the first pull request.
t_init_turns_on_the_workflows_of_the_fork_after_the_first_pull_request() {
  init
  code 0 && [ "$(tail -n 1 "$FAKE/log")" = actions ] && grep -n '' "$FAKE/log" |
    grep -q 'pr$'
}
t_init_writes_the_deliver_caller_next_to_sync_fork() {
  init
  code 0 &&
    cmp -s "$FAKE/tree-.github_workflows_bot-flow-deliver.yml" \
      "$ROOT/templates/workflows/bot-flow-deliver.yml" &&
    cmp -s "$FAKE/tree-.github_workflows_sync-fork.yml" \
      "$ROOT/templates/workflows/sync-fork.yml"
}
# Branches that deliver by themselves: the template's list, or the one
# of --deliver, where a name that ends with / is a prefix.
t_init_writes_the_default_list_of_branches_that_deliver() {
  init
  code 0 && grep -Fqx \
    "    branches: [dev, 'hotfix/**', 'fix/**', 'feat/**', 'perf/**']" \
    "$FAKE/tree-.github_workflows_bot-flow-deliver.yml"
}
t_init_writes_the_list_given_with_deliver() {
  init --deliver "dev feat/"
  local t=$FAKE/tree-.github_workflows_bot-flow-deliver.yml
  code 0 && grep -Fqx "    branches: ['dev', 'feat/**']" "$t" &&
    diff <(grep -v '^    branches: ' "$t") \
      <(grep -v '^    branches: ' \
        "$ROOT/templates/workflows/bot-flow-deliver.yml") >/dev/null
}
# Each name is quoted, so a branch named like a YAML word stays a name.
t_init_quotes_each_name_of_the_list() {
  init --deliver "true 1.0"
  code 0 && grep -Fqx "    branches: ['true', '1.0']" \
    "$FAKE/tree-.github_workflows_bot-flow-deliver.yml"
}
t_deliver_flag_belongs_to_init() {
  run check org/app --deliver dev
  code 1 && has "unknown flag --deliver"
}
t_init_refuses_a_bad_name_in_the_list() {
  init --deliver "dev bad..name"
  code 1 && has "bad..name is not a name of a branch" && log_is ""
}
t_init_refuses_a_delivery_branch_in_the_list() {
  init --deliver "dev deliver/"
  code 1 && has "deliver/ is a delivery branch" && log_is ""
}
t_init_refuses_an_empty_list() {
  init --deliver ""
  code 1 && has "--deliver needs at least one branch" && log_is ""
}
t_init_with_the_caller_in_place_leaves_its_list_and_says_where_it_is() {
  touch "$FAKE/main-sync-fork.yml" "$FAKE/main-bot-flow-deliver.yml"
  echo FORK_SYNC_TOKEN >"$FAKE/secrets"
  fresh >"$FAKE/main-AGENTS.md"
  TOKEN_IN='' run init org/app --deliver "dev feat/"
  code 0 && log_is "" &&
    has "the branches: line of .github/workflows/bot-flow-deliver.yml"
}
t_init_opens_the_first_pull_request_with_the_new_text() {
  init
  code 0 && [ "$(cat "$FAKE/pr-title")" = "Let bob work on this project" ] &&
    [ "$(cat "$FAKE/pr-body")" = "After this, bob works on its branch dev. \
A push of checked work to dev opens a draft pull request here." ]
}
t_init_ends_by_telling_the_agent_to_push_checked_work_to_dev() {
  init
  code 0 && has "When its work is checked, the agent pushes it to dev: \
a draft pull request opens here." &&
    ! has "gh bot-flow ready" &&
    has "Run workflows from fork pull requests" && has "https://github.com/org/app/settings/actions" &&
    ! has "If a push does not open" && ! has "enable the workflows" &&
      ! grep -q "bob/app/actions" <<<"$OUT"
}
t_init_never_shows_the_token() {
  init
  code 0 && ! grep -q agent-token <<<"$OUT"
}
t_init_without_a_yes_changes_nothing() {
  TOKEN_IN=agent-token run init org/app
  code 1 && log_is ""
}
t_init_again_before_the_merge_uses_the_same_pull_request() {
  init; echo triage >"$FAKE/role"; : >"$FAKE/log"; init
  code 0 && log_is "secret-project secret-fork actions dispatch " &&
    has "pull/1"
}
# A pull request from deliver/dev waits and dev moved on: init does not move
# deliver/dev itself. With the workflows on, it starts the delivery workflow
# for dev, which runs the checks and then updates the pull request.
t_init_again_starts_the_delivery_of_dev_after_the_workflows_are_on() {
  init; : >"$FAKE/log"; init
  code 0 && [ "$(tail -n 1 "$FAKE/log")" = dispatch ] &&
    grep -Fqx "dispatch-ref dev" "$FAKE/dispatch" &&
    has "the workflow of bob/app checks dev and then updates the pull request"
}
t_init_says_how_to_start_the_delivery_when_it_cannot() {
  init; : >"$FAKE/log"; touch "$FAKE/dispatch-fail"; init
  code 0 &&
    has "Start it, signed in as bob: gh bot-flow deliver dev -R org/app"
}
# The pull request waits at the head of dev: nothing to start.
t_init_again_starts_nothing_when_the_pull_request_is_at_dev() {
  init; echo triage >"$FAKE/role"; cp "$FAKE/dev" "$FAKE/pr-sha"
  : >"$FAKE/log"; init
  code 0 && log_is "secret-project secret-fork actions " &&
    [ ! -e "$FAKE/dispatch" ]
}
t_init_again_after_the_merge_asks_for_nothing() {
  touch "$FAKE/main-sync-fork.yml" "$FAKE/main-bot-flow-deliver.yml"
  echo FORK_SYNC_TOKEN >"$FAKE/secrets"
  fresh >"$FAKE/main-AGENTS.md"
  TOKEN_IN='' run init org/app; code 0 && log_is "" && has "already works"
}
# A project with both files is complete too.
t_init_again_with_both_workflow_files_asks_for_nothing() {
  touch "$FAKE/main-sync-fork.yml" "$FAKE/main-bot-flow-deliver.yml" \
    "$FAKE/main-upstream-pr.yml"
  echo FORK_SYNC_TOKEN >"$FAKE/secrets"
  fresh >"$FAKE/main-AGENTS.md"
  TOKEN_IN='' run init org/app; code 0 && log_is "" && has "already works"
}
# Only sync-fork.yml counts.
t_init_with_only_upstream_pr_yml_adds_sync_fork_yml() {
  touch "$FAKE/main-upstream-pr.yml"
  echo FORK_SYNC_TOKEN >"$FAKE/secrets"
  fresh >"$FAKE/main-AGENTS.md"
  init
  code 0 && [ -e "$FAKE/tree-.github_workflows_sync-fork.yml" ] &&
    ! has "already works"
}
t_init_new_token_replaces_the_saved_one() {
  touch "$FAKE/main-sync-fork.yml" "$FAKE/main-bot-flow-deliver.yml"
  echo FORK_SYNC_TOKEN >"$FAKE/secrets"
  echo triage >"$FAKE/role"
  echo "bob/app org/app" >"$FAKE/fork"
  echo work >"$FAKE/dev"
  init --new-token
  code 0 && log_is "secret-project secret-fork actions " &&
    [ "$(cat "$FAKE/dev")" = work ]
}
# A project with sync-fork.yml and no deliver caller: init adds it.
t_init_with_only_sync_fork_yml_adds_the_deliver_caller() {
  touch "$FAKE/main-sync-fork.yml"
  echo FORK_SYNC_TOKEN >"$FAKE/secrets"
  fresh >"$FAKE/main-AGENTS.md"
  init
  code 0 && [ -e "$FAKE/tree-.github_workflows_bot-flow-deliver.yml" ] &&
    ! has "already works"
}
t_init_keeps_the_work_on_dev() {
  echo "bob/app org/app" >"$FAKE/fork"; echo work >"$FAKE/dev"; init
  code 0 && grep -qF 'parents[]=work' "$FAKE/log"
}
t_init_finds_the_pull_request_the_workflow_opened_first() {
  touch "$FAKE/race"
  init
  code 0 && has "pull/1"
}
t_init_allows_forks_of_a_private_project() {
  echo "org/app Organization false true main true false" >"$FAKE/info"; init
  code 0 && log_is "${ALL_STEPS/fork/allow fork}"
}
t_init_tells_when_the_organization_forbids_forks() {
  echo "org/app Organization false true main true false" >"$FAKE/info"
  touch "$FAKE/no-forking"
  init
  code 1 && has "organizations/org/settings/member_privileges" &&
    log_is "triage accept "
}
t_init_notes_an_agent_that_can_write() {
  echo write >"$FAKE/role"
  init
  code 0 && has "NOTE: bob can write" && ! grep -q triage "$FAKE/log"
}
init_refused() { init; code 1 && has "$1" && log_is ""; }
t_init_refuses_the_token_of_the_user() {
  TOKEN_IN=good-token init_refused "your own account"
}
t_init_refuses_a_bad_token() {
  TOKEN_IN=bad init_refused "GitHub refused the token"
}
t_init_refuses_a_token_without_the_scopes() {
  echo "repo:status, workflow" >"$FAKE/agent-scopes"
  init_refused "scopes repo and workflow"
}
t_init_refuses_a_fine_grained_token() {
  : >"$FAKE/agent-scopes"
  init_refused "classic token"
}
t_init_refuses_another_repository_of_the_same_name() {
  echo "bob/app -" >"$FAKE/fork"
  init_refused "is not a fork of org/app"
}
t_init_refuses_a_personal_repository() {
  echo "org/app User false true main true true" >"$FAKE/info"
  init_refused "every collaborator can write"
}
t_init_refuses_a_main_branch_named_dev() {
  echo "org/app Organization false true dev true true" >"$FAKE/info"
  init_refused "main branch of org/app is dev"
}
t_init_does_not_force_a_fork_with_its_own_commits() {
  touch "$FAKE/diverged"
  init
  code 1 && has "commits of its own" && [ ! -e "$FAKE/dev" ]
}
t_init_tells_when_the_fork_takes_long() {
  touch "$FAKE/slow"
  BOT_FLOW_WAIT=0 init
  code 1 && has "still making bob/app"
}
t_init_help() {
  run init --help
  code 0 && has "FLAGS" && has "signed in as yourself"
}
t_init_help_tells_that_a_push_of_checked_work_opens_a_draft() {
  run init --help
  code 0 && has "a push of checked work to dev opens a draft pull request" &&
    ! has "gh bot-flow ready"
}

# ---------- init: the section in AGENTS.md ----------

t_init_creates_agents_md_and_claude_md_in_the_same_commit() {
  init
  code 0 && log_is "$ALL_STEPS" && fresh >"$FAKE/exp" &&
    same "$FAKE/tree-AGENTS.md" "$FAKE/exp" &&
    printf '@AGENTS.md\n' >"$FAKE/exp" &&
      same "$FAKE/tree-CLAUDE.md" "$FAKE/exp" &&
    [ -e "$FAKE/tree-.github_workflows_sync-fork.yml" ] &&
      [ ! -e "$FAKE/tree-.github_workflows_upstream-pr.yml" ]
}
t_init_does_not_create_llms_txt() {
  init
  code 0 && [ -e "$FAKE/tree-AGENTS.md" ] && [ ! -e "$FAKE/tree-llms.txt" ]
}
t_init_adds_the_section_at_the_end_of_agents_md() {
  printf '# My rules\n\nBe kind.\n' >"$FAKE/fork-AGENTS.md"; init
  code 0 && added "$FAKE/fork-AGENTS.md" >"$FAKE/exp" &&
    same "$FAKE/tree-AGENTS.md" "$FAKE/exp"
}
t_init_adds_the_final_newline_that_agents_md_lacks() {
  printf '# My rules\n\nBe kind.' >"$FAKE/fork-AGENTS.md"; init
  code 0 && printf '# My rules\n\nBe kind.\n\n' >"$FAKE/exp" &&
    sec >>"$FAKE/exp" &&
    same "$FAKE/tree-AGENTS.md" "$FAKE/exp"
}
t_init_replaces_only_the_text_between_the_markers() {
  { printf 'intro\n\n<!-- bot-flow -->\nold words\n'
    printf '<!-- /bot-flow -->\n\nafter\n'; } \
    >"$FAKE/fork-AGENTS.md"
  init
  code 0 && { printf 'intro\n\n'; sec; printf '\nafter\n'; } >"$FAKE/exp" &&
    same "$FAKE/tree-AGENTS.md" "$FAKE/exp"
}
t_init_keeps_the_text_after_a_section_that_is_in_place() {
  { printf 'intro\n\n'; sec; printf '\nafter\n'; } >"$FAKE/fork-AGENTS.md"; init
  code 0 && grep -qx 'AGENTS.md ref=abc' "$FAKE/fork-reads" &&
    [ ! -e "$FAKE/tree-AGENTS.md" ]
}
t_init_changes_nothing_when_the_section_is_in_place() {
  fresh >"$FAKE/fork-AGENTS.md"; init
  code 0 && log_is "$ALL_STEPS" &&
    grep -qx 'AGENTS.md ref=abc' "$FAKE/fork-reads" &&
    [ ! -e "$FAKE/tree-AGENTS.md" ] && [ ! -e "$FAKE/tree-CLAUDE.md" ] &&
    [ ! -e "$FAKE/tree-llms.txt" ] &&
      [ -e "$FAKE/tree-.github_workflows_sync-fork.yml" ]
}
t_init_leaves_claude_md_and_llms_txt_alone_when_agents_md_is_in_place() {
  fresh >"$FAKE/fork-AGENTS.md"
  echo "# Index" >"$FAKE/fork-llms.txt"
  echo "other" >"$FAKE/fork-CLAUDE.md"
  init
  code 0 && grep -qx 'AGENTS.md ref=abc' "$FAKE/fork-reads" &&
    [ ! -e "$FAKE/tree-CLAUDE.md" ] &&
    [ ! -e "$FAKE/tree-llms.txt" ] && ! grep -q "NOTE: " <<<"$OUT"
}
t_init_keeps_a_claude_md_that_has_the_line() {
  printf '# Claude\n@AGENTS.md\n' >"$FAKE/fork-CLAUDE.md"; init
  code 0 && [ -e "$FAKE/tree-AGENTS.md" ] && [ ! -e "$FAKE/tree-CLAUDE.md" ] &&
    ! grep -q "NOTE: " <<<"$OUT"
}
t_init_keeps_another_claude_md_and_tells_to_add_the_line() {
  printf '# Claude\nBe brief.\n' |
    tee "$FAKE/main-CLAUDE.md" >"$FAKE/fork-CLAUDE.md"
  init
  code 0 && [ -e "$FAKE/tree-AGENTS.md" ] && [ ! -e "$FAKE/tree-CLAUDE.md" ] &&
    has "NOTE:" && has "@AGENTS.md"
}
t_init_adds_a_section_to_llms_txt_that_has_no_link() {
  printf '# App\n\n## Docs\n\n- [Guide](docs/guide.md): how to use it\n' \
    >"$FAKE/fork-llms.txt"
  init
  code 0 && llms_ok "$FAKE/tree-llms.txt" "$FAKE/fork-llms.txt"
}
t_init_keeps_an_llms_txt_that_has_the_link() {
  printf '# App\n\n- [AGENTS.md](AGENTS.md): rules\n' >"$FAKE/fork-llms.txt"
  init
  code 0 && [ -e "$FAKE/tree-AGENTS.md" ] && [ ! -e "$FAKE/tree-llms.txt" ]
}
t_init_reads_the_old_files_at_the_commit_of_dev() {
  echo "bob/app org/app" >"$FAKE/fork"; echo work >"$FAKE/dev"; init
  code 0 && grep -qx 'AGENTS.md ref=work' "$FAKE/fork-reads" &&
    grep -qx 'CLAUDE.md ref=work' "$FAKE/fork-reads" &&
    grep -qx 'llms.txt ref=work' "$FAKE/fork-reads"
}
t_init_reads_the_old_files_at_the_default_branch_when_there_is_no_dev() {
  init; code 0 && grep -qx 'AGENTS.md ref=abc' "$FAKE/fork-reads"
}
t_init_stops_when_a_start_marker_has_no_end() {
  echo "bob/app org/app" >"$FAKE/fork"; echo triage >"$FAKE/role"
  printf 'x\n<!-- bot-flow -->\nhalf\n' >"$FAKE/fork-AGENTS.md"; init
  code 1 && has "AGENTS.md" && log_is ""
}
t_init_stops_when_an_old_file_cannot_be_read() {
  touch "$FAKE/fork-read-fails"
  init
  code 1 && ! grep -q 'dev=' "$FAKE/log" && [ ! -e "$FAKE/tree-AGENTS.md" ]
}
t_init_never_shows_the_token_with_the_section() {
  init
  code 0 && ! grep -q agent-token <<<"$OUT" && [ -e "$FAKE/tree-AGENTS.md" ]
}

# ---------- init again: the section by a pull request ----------

# second ARGS: a project that has the agent; no token is asked.
second() {
  touch "$FAKE/main-sync-fork.yml" "$FAKE/main-bot-flow-deliver.yml"
  echo FORK_SYNC_TOKEN >"$FAKE/secrets"
  TOKEN_IN='' run init org/app "$@"
}
t_init_again_with_the_section_in_place_changes_nothing() {
  fresh >"$FAKE/main-AGENTS.md"
  second
  code 0 && log_is "" && has "already works" && ! has "bot-flow-agents"
}
t_init_again_with_the_section_in_place_ignores_the_other_files() {
  fresh >"$FAKE/main-AGENTS.md"
  echo "other" >"$FAKE/main-CLAUDE.md"
  second --yes
  code 0 && log_is "" && has "already works"
}
t_init_again_with_no_section_shows_the_plan_and_needs_the_yes() {
  second; code 1 && log_is "" && has "bot-flow-agents"
}
t_init_again_with_no_section_asks_for_no_token() {
  second --yes
  code 0 && logged "put AGENTS.md" && ! has "Token" &&
    ! has "no token was given"
}
t_init_again_opens_a_pull_request_with_agents_md_and_claude_md() {
  second --yes
  code 0 && logged branch && logged "put AGENTS.md" && logged "put CLAUDE.md" &&
    ! logged "put llms.txt" &&
    [ "$(grep -c '^agents-pr' "$FAKE/log")" = 1 ] && has "https://github.com/org/app/pull/2" &&
    fresh >"$FAKE/exp" && same "$FAKE/bot-flow-agents-AGENTS.md" "$FAKE/exp" &&
    printf '@AGENTS.md\n' >"$FAKE/exp" &&
      same "$FAKE/bot-flow-agents-CLAUDE.md" "$FAKE/exp"
}
t_init_again_adds_the_section_to_the_agents_md_of_the_project() {
  printf '# My rules\n\nBe kind.' >"$FAKE/main-AGENTS.md"; second --yes
  code 0 && added "$FAKE/main-AGENTS.md" >"$FAKE/exp" &&
    same "$FAKE/bot-flow-agents-AGENTS.md" "$FAKE/exp"
}
t_init_again_replaces_an_old_section_and_keeps_the_text_after_it() {
  { printf 'intro\n\n<!-- bot-flow -->\nold words\n'
    printf '<!-- /bot-flow -->\n\nafter\n'; } \
    >"$FAKE/main-AGENTS.md"
  second --yes
  code 0 && { printf 'intro\n\n'; sec; printf '\nafter\n'; } >"$FAKE/exp" &&
    same "$FAKE/bot-flow-agents-AGENTS.md" "$FAKE/exp"
}
t_init_again_adds_the_section_to_llms_txt() {
  printf '# App\n\n- [Guide](docs/guide.md): how to use it\n' \
    >"$FAKE/main-llms.txt"
  second --yes
  code 0 && logged "put llms.txt" &&
    llms_ok "$FAKE/bot-flow-agents-llms.txt" "$FAKE/main-llms.txt"
}
t_init_again_keeps_an_llms_txt_that_has_the_link() {
  printf '# App\n\n- [AGENTS.md](AGENTS.md): rules\n' >"$FAKE/main-llms.txt"
  second --yes
  code 0 && logged "put AGENTS.md" && ! logged "put llms.txt"
}
t_init_again_keeps_a_claude_md_that_has_the_line() {
  printf '@AGENTS.md\n' >"$FAKE/main-CLAUDE.md"; second --yes
  code 0 && logged "put AGENTS.md" && ! logged "put CLAUDE.md" && ! has "NOTE: "
}
t_init_again_keeps_another_claude_md_and_tells_to_add_the_line() {
  printf '# Claude\nBe brief.\n' >"$FAKE/main-CLAUDE.md"; second --yes
  code 0 && logged "put AGENTS.md" && ! logged "put CLAUDE.md" && has "NOTE:" &&
    has "@AGENTS.md"
}
t_init_again_with_an_open_pull_request_updates_its_branch() {
  touch "$FAKE/agents-branch"; echo https://github.com/org/app/pull/2 >"$FAKE/agents-pr"
  printf 'old\n' >"$FAKE/bot-flow-agents-AGENTS.md"; second --yes
  code 0 && logged "put AGENTS.md sha=" && ! logged branch && ! logged agents-pr && has "https://github.com/org/app/pull/2" &&
    fresh >"$FAKE/exp" && same "$FAKE/bot-flow-agents-AGENTS.md" "$FAKE/exp"
}
t_init_again_with_a_branch_and_no_pull_request_stops() {
  touch "$FAKE/agents-branch"
  second --yes
  code 1 && has "bot-flow-agents" && log_is ""
}
t_init_again_lists_the_old_branch_and_deletes_nothing_without_a_yes() {
  old_branch bot-flow-agents agents-branch; second
  code 1 && has "  - delete the old branch bot-flow-agents, already accepted" &&
    log_is "" && [ -e "$FAKE/agents-branch" ]
}
t_init_again_makes_the_old_branch_again_after_the_yes() {
  old_branch bot-flow-agents agents-branch; second --yes
  code 0 && log_is "delete branch put AGENTS.md  put CLAUDE.md  agents-pr " &&
    has "pull/2" &&
    fresh >"$FAKE/exp" && same "$FAKE/bot-flow-agents-AGENTS.md" "$FAKE/exp"
}
t_init_again_stops_at_a_branch_that_was_not_merged() {
  old_branch bot-flow-agents agents-branch
  echo new1 >"$FAKE/head-bot-flow-agents"
  second --yes
  code 1 &&
    has "the branch bot-flow-agents exists in org/app, \
with no open pull request" && log_is ""
}
t_init_again_stops_at_a_branch_whose_pull_request_was_closed_not_merged() {
  old_branch bot-flow-agents agents-branch
  echo "old1 " >"$FAKE/closed-bot-flow-agents"
  second --yes
  code 1 &&
    has "the branch bot-flow-agents exists in org/app, \
with no open pull request" && log_is ""
}
t_init_again_stops_at_a_merged_pull_request_with_another_head() {
  old_branch bot-flow-agents agents-branch
  echo "other1 2026-12-01T10:00:00Z" >"$FAKE/closed-bot-flow-agents"
  second --yes
  code 1 &&
    has "the branch bot-flow-agents exists in org/app, \
with no open pull request" && log_is ""
}
t_init_again_keeps_a_branch_with_an_open_pull_request() {
  old_branch bot-flow-agents agents-branch; echo https://github.com/org/app/pull/2 >"$FAKE/agents-pr"
  printf 'old\n' >"$FAKE/bot-flow-agents-AGENTS.md"; second --yes
  code 0 && logged "put AGENTS.md sha=" && ! logged delete &&
    ! has "delete the old branch"
}
t_init_again_stops_when_a_start_marker_has_no_end() {
  printf 'x\n<!-- bot-flow -->\nhalf\n' >"$FAKE/main-AGENTS.md"
  second --yes
  code 1 && has "AGENTS.md" && log_is ""
}
t_init_again_stops_at_a_second_start_marker() {
  { printf '<!-- bot-flow -->\nkeep me\n'; sec; } >"$FAKE/main-AGENTS.md"
  second --yes
  code 1 && has "AGENTS.md" && log_is ""
}
t_init_again_without_the_text_of_the_section_changes_nothing() {
  # A write that fails must not send half a file.
  mkdir "$FAKE/ext"
  cp "$ROOT/gh-bot-flow" "$FAKE/ext/"
  cp -r "$ROOT/templates" "$FAKE/ext/"
  rm "$FAKE/ext/templates/agents-section.md"
  printf '# Rules\n' >"$FAKE/main-AGENTS.md"
  touch "$FAKE/main-sync-fork.yml" "$FAKE/main-bot-flow-deliver.yml"
  echo FORK_SYNC_TOKEN >"$FAKE/secrets"
  OUT=$("$FAKE/ext/gh-bot-flow" init org/app --yes 2>&1 </dev/null); CODE=$?
  code 1 && has "AGENTS.md" && log_is ""
}
t_init_again_takes_a_section_at_the_end_with_no_final_newline() {
  { printf '# Rules\n\n'; sec; } >"$FAKE/x"
  printf %s "$(cat "$FAKE/x")" >"$FAKE/main-AGENTS.md"
  second; code 0 && log_is "" && has "already works"
}
t_init_again_reads_the_default_branch_of_the_project() {
  echo "org/app Organization false true trunk true true" >"$FAKE/info"
  echo FORK_SYNC_TOKEN >"$FAKE/secrets"
  touch "$FAKE/trunk-sync-fork.yml" "$FAKE/trunk-bot-flow-deliver.yml"
  sec >"$FAKE/trunk-AGENTS.md"
  TOKEN_IN='' run init org/app; code 0 && log_is "" && has "already works"
}
t_init_again_gives_no_note_for_a_claude_md_that_is_agents_md() {
  # GitHub answers a symbolic link with the text of its target.
  printf '# Rules\n' | tee "$FAKE/main-AGENTS.md" >"$FAKE/main-CLAUDE.md"
  second --yes
  code 0 && logged "put AGENTS.md" && ! logged "put CLAUDE.md" &&
    ! grep -q "NOTE:" <<<"$OUT"
}
t_init_again_keeps_an_llms_txt_with_a_dot_link() {
  printf '# App\n\n- [Rules](./AGENTS.md): rules\n' >"$FAKE/main-llms.txt"
  second --yes
  code 0 && logged "put AGENTS.md" && ! logged "put llms.txt"
}
t_init_again_adds_the_final_newline_that_llms_txt_lacks() {
  printf '# App\n\n- [Guide](docs/guide.md): how to use it' \
    >"$FAKE/main-llms.txt"
  second --yes
  local want
  want=$(printf '%s\n\n%s' "- [Guide](docs/guide.md): how to use it" \
    "## For agents")
  code 0 &&
    [ "$(sed -n 3,5p "$FAKE/bot-flow-agents-llms.txt")" = "$want" ]
}
t_init_again_notes_a_claude_md_that_only_names_agents_md() {
  printf 'See AGENTS.md.\n' >"$FAKE/main-CLAUDE.md"
  second --yes
  code 0 && has "NOTE:" && has "@AGENTS.md"
}
t_init_shows_each_file_before_the_yes() {
  printf '# App\n' >"$FAKE/main-llms.txt"; TOKEN_IN=agent-token run init org/app
  code 1 && log_is "" && has "AGENTS.md CLAUDE.md llms.txt"
}
t_init_stops_at_a_wrong_agents_md_before_the_fork_is_made() {
  printf '<!-- bot-flow -->\nhalf\n' >"$FAKE/main-AGENTS.md"
  init
  code 1 && has "AGENTS.md" && log_is ""
}
t_init_again_with_a_new_token_does_not_open_the_pull_request() {
  touch "$FAKE/main-sync-fork.yml" "$FAKE/main-bot-flow-deliver.yml"
  echo FORK_SYNC_TOKEN >"$FAKE/secrets"
  echo triage >"$FAKE/role"
  echo "bob/app org/app" >"$FAKE/fork"
  echo work >"$FAKE/dev"
  init --new-token; code 0 && log_is "secret-project secret-fork actions "
}

# ---------- import ----------

# outside: the project has a private file and newer work; ana/app has the
# release and pull request 7 of eva, who changes README.md. Only local
# repositories: an https request fails.
outside() {
  local w=$FAKE/w
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null \
    GIT_ALLOW_PROTOCOL=file GIT_CONFIG_COUNT=2 \
    GIT_CONFIG_KEY_0="url.$FAKE/org.git.insteadOf" \
    GIT_CONFIG_VALUE_0=https://github.com/org/app.git \
    GIT_CONFIG_KEY_1="url.$FAKE/ana.git.insteadOf" \
    GIT_CONFIG_VALUE_1=https://github.com/ana/app.git
  git init -q --bare -b main "$FAKE/org.git"
  git init -q --bare -b main "$FAKE/ana.git"
  git init -q -b main "$w"
  git -C "$w" config user.name Ana
  git -C "$w" config user.email ana@example.org
  printf '%s\n' one two three four five six seven >"$w/README.md"
  git -C "$w" add -A
  git -C "$w" commit -qm "Release v0.1.0"
  git -C "$w" push -q "$FAKE/ana.git" main
  git -C "$w" switch -qc pr
  git -C "$w" config user.name Eva
  git -C "$w" config user.email eva@example.org
  propose seven SEVEN
  git -C "$w" switch -q --orphan private; git -C "$w" config user.name Ana
  printf '%s\n' ONE two three four five six seven >"$w/README.md"
  echo secret >"$w/AGENTS.md"
  git -C "$w" add -A
  git -C "$w" commit -qm "private work"
  git -C "$w" push -q "$FAKE/org.git" private:main
  git -C "$w" switch -q pr
  echo README.md >"$FAKE/public-files"
}
# propose FROM TO: one more commit of eva in the pull request.
propose() {
  sed -i.bak "s/^$1\$/$2/" "$FAKE/w/README.md"; rm -f "$FAKE/w/README.md.bak"
  git -C "$FAKE/w" commit -qam "change $1"
  git -C "$FAKE/w" push -q "$FAKE/ana.git" "+HEAD:refs/pull/7/head"
  HEAD7=$(git -C "$FAKE/w" rev-parse HEAD)
  echo "open main $HEAD7 eva 1 Fix the README" >"$FAKE/public-pr"
}
in_org() { git -C "$FAKE/org.git" "$@"; }
bring() { run import 7 -R org/app --yes; }
t_import_brings_the_change_with_its_author() {
  outside; bring
  code 0 && log_is "pr " && has "https://github.com/org/app/pull/1" && has "by eva" || return 1
  [ "$(in_org log -1 --format='%an <%ae>' contribution-7)" = \
    "Eva <eva@example.org>" ] &&
    [ "$(in_org show contribution-7:README.md | tr '\n' ' ')" = \
      "ONE two three four five six SEVEN " ] &&
    [ "$(in_org show contribution-7:AGENTS.md)" = secret ] &&
    [ "$(in_org rev-list --count main..contribution-7)" = 1 ] &&
    in_org log -1 --format=%B contribution-7 |
      grep -Fxq "Contribution: ana/app#7 $HEAD7 by eva"
}
t_import_without_a_yes_changes_nothing() {
  outside
  run import 7 -R org/app
  code 1 && log_is "" &&
    ! in_org rev-parse -q --verify refs/heads/contribution-7 >/dev/null
}
t_import_again_adds_only_what_is_new() {
  outside; bring; propose six SIX; echo "open https://github.com/org/app/pull/1" >"$FAKE/org-pr"; : >"$FAKE/log"; bring
  code 0 && log_is "" &&
    [ "$(in_org rev-list --count main..contribution-7)" = 2 ] &&
    [ "$(in_org show contribution-7:README.md | tr '\n' ' ')" = \
      "ONE two three four five SIX SEVEN " ]
}
t_import_again_with_nothing_new_changes_nothing() {
  outside; bring; echo "open https://github.com/org/app/pull/1" >"$FAKE/org-pr"; : >"$FAKE/log"; run import 7 -R org/app
  code 0 && log_is "" && has "pull/1" &&
    [ "$(in_org rev-list --count main..contribution-7)" = 1 ]
}
t_import_after_the_merge_says_so() {
  outside; echo "merged https://github.com/org/app/pull/1" >"$FAKE/org-pr"; bring; code 0 && has "already accepted" && log_is ""
}
t_import_refuses_workflow_files() {
  outside
  printf '%s\n' README.md .github/workflows/check.yml >"$FAKE/public-files"
  bring
  code 1 && has "could read the secrets" && log_is "" &&
    ! in_org rev-parse -q --verify refs/heads/contribution-7 >/dev/null
}
t_import_tells_about_a_conflict() {
  outside
  propose one uno
  bring
  code 1 && has "conflicts with org/app" && has "README.md" && log_is ""
}
t_import_does_not_read_a_moved_project_by_its_old_address() {
  outside; echo "org/app private" >"$FAKE/moved"; bring
  code 1 && has "ana/app is the old address of org/app" && log_is ""
}
# pile N: N more commits on contribution-7 in the project, none marked.
pile() {
  local p=$FAKE/pile i
  [ -d "$p" ] || git clone -q -b contribution-7 "$FAKE/org.git" "$p"
  for i in $(seq 1 "$1"); do
    printf 'commit refs/heads/contribution-7\n'
    printf 'committer Ana <ana@example.org> 1700000000 +0000\n'
    printf 'data 5\nwork\n'
    [ "$i" != 1 ] || printf 'from refs/remotes/origin/contribution-7\n'
    printf '\n'
  done | git -C "$p" fast-import --quiet &&
    git -C "$p" push -q origin contribution-7
}
# quote: a commit on contribution-7 that only quotes the mark of pull
# request 8.
quote() {
  [ -d "$FAKE/pile" ] ||
    git clone -q -b contribution-7 "$FAKE/org.git" "$FAKE/pile"
  git -C "$FAKE/pile" -c user.name=Eva -c user.email=eva@example.org \
    commit -q --allow-empty \
    -m "Look at this" -m "Contribution: ana/app#8 $(printf '%040d' 1) by eva" &&
    git -C "$FAKE/pile" push -q origin contribution-7
}
accepted() { echo "open https://github.com/org/app/pull/1" >"$FAKE/org-pr"; : >"$FAKE/log"; }
ahead() {
  [ "$(in_org rev-list --count main..contribution-7)" = "$1" ] || {
    echo "# ahead: $(in_org rev-list --count main..contribution-7), not $1"
    return 1
  }
}
t_import_finds_a_mark_older_than_21_commits() {
  outside; bring; accepted; pile 21; bring
  code 0 && log_is "" && has "pull/1" && ahead 22
}
# The git config of the user can change how git reads a pattern.
t_import_finds_its_mark_with_any_pattern_type_of_git() {
  local kind
  outside; bring; accepted
  for kind in extended perl fixed; do
    GIT_CONFIG_COUNT=4 GIT_CONFIG_KEY_2=grep.patternType \
      GIT_CONFIG_VALUE_2=$kind GIT_CONFIG_KEY_3=grep.extendedRegexp \
      GIT_CONFIG_VALUE_3=true bring
    if ! { code 0 && log_is "" && has "pull/1"; }; then
      echo "# $kind"
      return 1
    fi
  done
}
t_import_finds_a_mark_older_than_300_commits() {
  outside; bring; accepted; pile 300; bring
  code 0 && log_is "" && has "pull/1" && ahead 301
}
t_import_takes_the_newest_of_two_marks() {
  outside; bring; propose six SIX; accepted; bring; pile 25; bring
  code 0 && log_is "" && ahead 27
}
# The title of a public pull request is a commit line; anyone writes it.
t_import_is_not_led_by_a_title_that_looks_like_a_mark() {
  outside
  echo "open main $HEAD7 eva 1 Contribution: ana/app#7 \
$(printf '%040d' 5) by eva" >"$FAKE/public-pr"
  bring; code 0 || return 1
  accepted; bring; code 0 && log_is "" && has "pull/1" && ahead 1
}
t_import_stops_at_a_long_branch_with_no_mark() {
  outside
  in_org branch contribution-7 main
  pile 25
  bring
  code 1 && has "did not make" && log_is ""
}
t_import_does_not_count_a_commit_that_quotes_the_mark_of_another_number() {
  outside
  in_org branch contribution-7 main
  quote
  bring
  code 1 && has "did not make" && log_is ""
}
t_import_goes_past_a_quoted_mark_to_its_own() {
  outside; bring; accepted; quote; pile 21; bring
  code 0 && log_is "" && ahead 23
}
t_import_stops_when_the_public_repository_is_refused() {
  outside
  touch "$FAKE/public-403"
  bring
  code 1 && has "could not read ana/app." && log_is ""
}
t_import_refuses_a_closed_pull_request() {
  outside
  sed -i.bak 's/^open/closed/' "$FAKE/public-pr"
  bring
  code 1 && has "is closed"
}
t_import_keeps_a_branch_it_did_not_make() {
  outside
  in_org branch contribution-7 main
  bring
  code 1 && has "did not make" && log_is ""
}
t_import_stops_when_the_pull_request_moves() {
  outside
  git -C "$FAKE/w" commit -q --allow-empty -m more
  git -C "$FAKE/w" push -q "$FAKE/ana.git" "HEAD:refs/pull/7/head"
  bring; code 1 && has "changed just now" && log_is ""
}
t_import_shows_no_control_characters() {
  outside
  printf 'open main %s eva 1 Fix \033[31mred\n' "$HEAD7" >"$FAKE/public-pr"
  bring
  code 0 && ! grep -q $'\033' <<<"$OUT"
}
t_import_takes_a_hash() {
  outside
  run import '#7' -R org/app --yes
  code 0 && has "by eva"
}
t_import_takes_the_link() {
  outside; run import https://github.com/Ana/app/pull/7/files -R org/app --yes; code 0 && has "by eva"
}
t_import_refuses_a_link_to_another_repository() {
  outside; run import https://github.com/eva/app/pull/7 -R org/app --yes
  code 1 && has "eva/app is not the public repository of org/app" &&
    has "ana/app" && log_is ""
}
t_import_refuses_a_link_that_is_not_a_pull_request() {
  run import https://github.com/ana/app/pull/x -R org/app; code 1 && has "is not a link to a pull request"
}
t_import_in_the_public_clone_asks_for_the_private_one() {
  echo ana/app >"$FAKE/folder"
  run import 7
  code 1 && has "ana/app is the public repository" &&
    has "import 12 -R my-org/app"
}
t_import_takes_the_long_repo_flag() {
  outside
  run import 7 --repo=org/app -y
  code 0 && has "by eva"
}
t_import_refuses_the_repository_without_the_flag() {
  run import 7 org/app
  code 1 && has "unknown argument org/app" && has "import 12 -R org/app"
}
t_import_needs_the_repository_after_the_flag() {
  run import 7 -R
  code 1 && has "needs the private repository"
}
t_a_short_yes_works() { run mirror org/app -y; code 0 && has "https://github.com/org/app/pull/1"; }
t_import_needs_a_number() {
  run import -R org/app
  code 1 && has "tell which pull request"
}
t_import_help() { run import --help; code 0 && has "NUMBER"; }

# ---------- check ----------

# add_pr NUMBER BRANCH STATE DRAFT [OWNER]: a pull request into org/app
# from the fork of OWNER (default bob), in pulls.json. A closed one is
# merged. It is created on the day NUMBER of December 2026.
add_pr() {
  local n=$1 branch=$2 state=$3 draft=$4 owner=${5:-bob}
  [ -s "$FAKE/pulls.json" ] || echo '[]' >"$FAKE/pulls.json"
  jq --argjson n "$n" --arg b "$branch" --arg s "$state" \
    --argjson d "$draft" --arg o "$owner" \
    '. + [{number: $n, state: $s, draft: $d,
      html_url: "https://github.com/org/app/pull/\($n)",
      created_at: "2026-12-0\($n)T10:00:00Z",
      merged_at: (if $s == "closed" then "2026-12-0\($n)T12:00:00Z"
                  else null end),
      author_association: "COLLABORATOR", user: {login: $o},
      head: {ref: $b, label: "\($o):\($b)", sha: "sha\($n)",
             repo: {full_name: "\($o)/app", fork: true}}}]' \
    "$FAKE/pulls.json" >"$FAKE/pulls.tmp" &&
      mv "$FAKE/pulls.tmp" "$FAKE/pulls.json"
}
# working: a project with the agent and the mirror, all in order. Its
# agent opened a pull request from deliver/dev, now merged.
working() {
  local f
  for f in sync-fork mirror bot-flow-deliver; do
    cp "$ROOT/templates/workflows/$f.yml" "$FAKE/main-$f.yml"
    echo active >"$FAKE/state-$f"
    echo "success 2026-05-02T10:00:00Z https://github.com/run/$f" >"$FAKE/run-$f"
  done
  cp "$ROOT/templates/check.yml" "$FAKE/main-check.yml"
  fresh >"$FAKE/main-AGENTS.md"
  printf '%s\n' "FORK_SYNC_TOKEN 2026-05-01T10:00:00Z" \
    "MIRROR_TOKEN 2026-05-01T10:00:00Z" >"$FAKE/secrets"
  echo "v$(cat "$ROOT/VERSION")" >"$FAKE/latest"
  add_pr 1 deliver/dev closed false
  echo true >"$FAKE/fork-admin"
  echo triage >"$FAKE/role"
  echo identical >"$FAKE/compare-main"
  echo 0 >"$FAKE/compare-dev"
  echo public >"$FAKE/public"
}
check() { run check org/app; log_is "" && code "$1" && has "$2"; }
t_check_finds_no_problem_and_changes_nothing() {
  working
  check 0 "No problems found." && ! grep -Eq '  (FAIL|note|[?])  ' <<<"$OUT"
}
t_check_of_a_project_without_bot_flow_is_not_a_problem() {
  check 0 "To set it up: gh bot-flow init org/app" &&
    has "To set it up: gh bot-flow mirror org/app"
}
# check ignores the file upstream-pr.yml.
t_check_says_nothing_of_upstream_pr_yml() {
  working
  printf '# bot-flow\nname: Upstream pull request\n' \
    >"$FAKE/main-upstream-pr.yml"
  check 0 "No problems found." && ! grep -q "upstream-pr" <<<"$OUT"
}
# Nothing looks at the secret or the runs of the fork.
t_check_does_not_look_at_the_secret_or_the_runs_of_the_fork() {
  working
  check 0 "No problems found." && [ ! -e "$FAKE/fork-looked" ] &&
    ! has "UPSTREAM_PR_TOKEN"
}
t_check_finds_a_missing_token_in_the_project() {
  working
  echo "MIRROR_TOKEN 2026-05-01T10:00:00Z" >"$FAKE/secrets"
  check 1 "FORK_SYNC_TOKEN is missing"
}
t_check_finds_a_failed_run() {
  working; echo "failure 2026-05-03T10:00:00Z https://github.com/run/9" >"$FAKE/run-sync-fork"
  check 1 "it failed on 2026-05-03" && has "https://github.com/run/9" && has "init org/app --new-token" &&
    has "1 problem found."
}
t_check_does_not_blame_a_token_replaced_after_the_failure() {
  working; echo "failure 2026-04-03T10:00:00Z https://github.com/run/9" >"$FAKE/run-sync-fork"
  check 0 "before the token was replaced"
}
t_check_finds_a_disabled_workflow() {
  working
  echo disabled_manually >"$FAKE/state-sync-fork"
  check 1 "sync-fork.yml is disabled in org/app"
}
t_check_finds_a_fork_that_is_behind() {
  working
  echo behind >"$FAKE/compare-main"
  check 1 "is behind org/app"
}
t_check_finds_a_fork_with_its_own_commits() {
  working
  echo diverged >"$FAKE/compare-main"
  check 1 "commits of its own"
}
t_check_finds_a_fork_without_dev() {
  working
  rm "$FAKE/compare-dev"
  check 1 "no branch dev"
}
t_check_notes_an_agent_that_can_write() {
  working
  echo write >"$FAKE/role"
  check 0 "bob can write to org/app"
}
t_check_shows_what_waits_for_the_user() {
  working
  add_pr 3 deliver/dev open false
  echo 1 >"$FAKE/compare-dev"
  echo v1.2.0 >"$FAKE/drafts"
  check 0 "waits for you: https://github.com/org/app/pull/3" && has "a draft waits for you: v1.2.0"
}
t_check_notes_work_without_a_pull_request() {
  working; echo 2 >"$FAKE/compare-dev"
  check 0 "  note  dev has work that is not in a pull request yet" &&
    has "        A push to dev delivers it when the checks of the fork pass." &&
      ! has "gh bot-flow ready"
}
t_check_finds_a_missing_check_yml_for_the_deliver_caller() {
  working; rm "$FAKE/main-check.yml"
  check 1 "  FAIL  check.yml is missing, and bot-flow-deliver.yml runs it first"
}
t_check_finds_a_missing_deliver_caller() {
  working; rm "$FAKE/main-bot-flow-deliver.yml"
  check 1 "  FAIL  bot-flow-deliver.yml is missing" &&
    has "Run: gh bot-flow init org/app"
}
t_check_counts_a_pull_request_from_a_delivery_branch() {
  working; add_pr 3 deliver/dev open true; echo 1 >"$FAKE/compare-dev"
  check 0 "  note  a draft is not ready yet: https://github.com/org/app/pull/3" && ! has "not in a pull request yet"
}
t_check_takes_the_agent_from_a_pull_request_of_a_delivery_branch() {
  working; echo '[]' >"$FAKE/pulls.json"; add_pr 2 deliver/dev closed false
  check 0 "bob can read org/app, and not write"
}
t_check_does_not_note_work_that_has_a_pull_request() {
  working; add_pr 3 deliver/dev open true; echo 2 >"$FAKE/compare-dev"
  check 0 "a draft is not ready yet" && ! has "not in a pull request yet"
}
t_check_takes_the_agent_of_the_last_pull_request() {
  working
  echo '[]' >"$FAKE/pulls.json"
  add_pr 1 deliver/dev closed false eve
  add_pr 2 deliver/fix/a closed false
  check 0 "bob can read org/app, and not write" && ! grep -q "eve/app" <<<"$OUT"
}
# Pull requests of the flow come only from deliver/*.
t_check_ignores_a_pull_request_from_dev_or_bot_flow_pr() {
  working
  echo '[]' >"$FAKE/pulls.json"
  add_pr 2 dev closed false
  add_pr 3 bot-flow-pr closed false
  run check org/app; code 0 && ! has "bob can read" && has "Lines with ?"
}
t_check_ignores_a_pull_request_from_another_branch_of_a_fork() {
  working; echo '[]' >"$FAKE/pulls.json"; add_pr 2 fix-typo closed false
  run check org/app; code 0 && ! has "bob can read" && has "Lines with ?"
}
t_check_notes_an_old_version() {
  working
  echo v99.0.0 >"$FAKE/latest"
  check 0 "not on the latest bot-flow, v99.0.0: sync-fork.yml"
}
t_check_notes_a_mirror_file_without_links() {
  working
  sed -i.bak '/pull-requests: read/d' "$FAKE/main-mirror.yml"
  check 0 "cannot mark contributions as merged"
}
t_check_finds_a_check_file_the_mirror_cannot_call() {
  working
  echo "on: push" >"$FAKE/main-check.yml"
  check 1 "cannot be called by the mirror"
}
t_check_finds_that_the_public_address_leads_to_a_moved_project() {
  working
  echo "org/app private" >"$FAKE/moved"
  check 1 "ana/app does not exist" && ! grep -q "is private" <<<"$OUT"
}
t_check_notes_a_token_older_than_the_public_repository() {
  working; echo 2026-05-20T10:00:00Z >"$FAKE/public-made"
  check 0 "the token is older than ana/app, and may not reach it" &&
    has "gh bot-flow mirror org/app --new-token"
}
t_check_finds_a_missing_public_repository() {
  working
  rm "$FAKE/public"
  check 1 "ana/app does not exist"
}
t_check_goes_on_when_the_public_repository_is_refused() {
  working; touch "$FAKE/public-403"
  check 0 "  ?     ana/app: GitHub refused to show it" && has "Lines with ?" &&
    has "Version" &&
    has "on the latest bot-flow" && ! grep -Eq '  FAIL  ' <<<"$OUT"
}
t_check_stops_at_a_network_failure_for_the_public_repository() {
  working; touch "$FAKE/public-offline"
  check 1 "could not read ana/app." && ! has "Version" &&
    ! grep -q "FAIL" <<<"$OUT"
}
t_check_says_what_the_account_cannot_see() {
  working
  echo "org/app Organization false false main true true" >"$FAKE/info"
  rm "$FAKE/fork-admin"
  check 0 "only an administrator can see" && has "Lines with ?"
}
t_check_of_the_fork_goes_to_the_project() {
  working
  run check bob/app
  code 0 && has "org/app, seen by ana"
}
t_check_does_not_take_a_network_failure_for_a_problem() {
  working
  touch "$FAKE/offline"
  check 1 "could not read" && ! grep -q "FAIL" <<<"$OUT"
}
t_check_says_that_agents_md_tells_how_a_change_gets_in() {
  working; check 0 "AGENTS.md tells how a change gets in"
}
t_check_notes_an_agents_md_without_the_section() {
  working; echo "# Rules" >"$FAKE/main-AGENTS.md"
  check 0 "note  AGENTS.md does not have the current section on how a \
change gets in" && has "To add it: gh bot-flow init org/app" &&
    ! grep -q FAIL <<<"$OUT"
}
t_check_notes_a_missing_agents_md() {
  working
  rm "$FAKE/main-AGENTS.md"
  check 0 "AGENTS.md does not have the current section on how a change \
gets in" && has "To add it: gh bot-flow init org/app"
}
t_check_notes_an_outdated_section() {
  working
  printf '# Rules\n\n<!-- bot-flow -->\nold words\n<!-- /bot-flow -->\n' \
    >"$FAKE/main-AGENTS.md"
  check 0 "AGENTS.md does not have the current section on how a change gets in"
}
t_check_accepts_text_around_the_section() {
  working
  { printf 'intro\n\n'; sec; printf '\nafter\n'; } >"$FAKE/main-AGENTS.md"
  check 0 "AGENTS.md tells how a change gets in"
}
t_check_says_nothing_of_agents_md_without_bot_flow() {
  check 0 "To set it up" && ! grep -q "AGENTS.md" <<<"$OUT"
}
t_check_help() { run check --help; code 0 && has "only reads"; }

for t in $(declare -F | awk '$3 ~ /^t_/ { print $3 }'); do
  count=$((count + 1))
  setup
  if "$t"; then
    echo "ok $count - ${t#t_}"
  else
    echo "not ok $count - ${t#t_}"
    failed=$((failed + 1))
  fi
  rm -rf "$FAKE"
done
echo "1..$count"
[ "$failed" = 0 ] || {
  echo "# $failed failed"
  exit 1
}
