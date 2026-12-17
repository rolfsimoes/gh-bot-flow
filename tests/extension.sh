#!/usr/bin/env bash
# The tests of gh bot-flow, against the stand-in tests/fake/gh. No request reaches GitHub.
# shellcheck disable=SC2001 # sed indents every line of the output
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export PATH="$ROOT/tests/fake:$PATH"
failed=0 count=0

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
run() { OUT=$("$ROOT/gh-bot-flow" "$@" 2>&1 <<<"${TOKEN_IN-good-token}"); CODE=$?; }
has() { grep -Fq -- "$1" <<<"$OUT" || { echo "# missing: $1"; echo "$OUT" | sed 's/^/#   /'; return 1; }; }
code() { [ "$CODE" = "$1" ] || { echo "# exit $CODE, not $1"; echo "$OUT" | sed 's/^/#   /'; return 1; }; }
log_is() { [ "$(tr '\n' ' ' <"$FAKE/log")" = "$1" ] || { echo "# log: $(tr '\n' ' ' <"$FAKE/log")"; return 1; }; }

t_a_new_mirror_does_every_step() {
  run mirror org/app --yes
  code 0 && log_is "create secret branch put mirror.yml  put check.yml  pr " &&
    has "https://github.com/org/app/pull/1" && has "target_name=ana" &&
    [ "$(cat "$FAKE/saved")" = good-token ] &&
    cmp -s "$FAKE/bot-flow-mirror-mirror.yml" "$ROOT/templates/workflows/mirror.yml" &&
    cmp -s "$FAKE/bot-flow-mirror-check.yml" "$ROOT/templates/check.yml"
}
t_the_token_is_never_shown() { run mirror org/app --yes; code 0 && ! grep -q good-token <<<"$OUT"; }
t_the_current_folder_gives_the_repository() { run mirror --yes; code 0 && has "org/app  ->  ana/app"; }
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
  code 0 && log_is "put mirror.yml sha=sha-of-file put check.yml sha=sha-of-file " && has "pull/1"
}
t_without_a_yes_nothing_changes() { run mirror org/app; code 1 && log_is ""; }
t_a_weak_token_is_not_saved() {
  TOKEN_IN=weak-token run mirror org/app --yes
  code 1 && has "cannot write to ana/app" && [ ! -e "$FAKE/saved" ]
}
t_a_token_of_another_account_is_not_saved() {
  TOKEN_IN=other-token run mirror org/app --yes; code 1 && has "is of bob" && [ ! -e "$FAKE/saved" ]
}
t_a_refused_token_is_not_saved() {
  TOKEN_IN=bad run mirror org/app --yes; code 1 && has "GitHub refused the token" && [ ! -e "$FAKE/saved" ]
}
t_an_empty_token_is_refused() { TOKEN_IN='' run mirror org/app --yes; code 1 && has "no token was given"; }
t_new_token_replaces_the_saved_one() {
  echo MIRROR_TOKEN >"$FAKE/secrets"; echo public >"$FAKE/public"; echo 422 >"$FAKE/refs"
  echo x >"$FAKE/main-mirror.yml"; cp "$ROOT/templates/check.yml" "$FAKE/main-check.yml"
  run mirror org/app --yes --new-token; code 0 && log_is "secret "
}
t_a_public_repository_with_files_gets_a_note() {
  echo public >"$FAKE/public"; touch "$FAKE/files"; run mirror org/app; has "NOTE: it has files"
}
t_a_private_repository_of_the_same_name_is_refused() {
  echo private >"$FAKE/public"; run mirror org/app --yes; code 1 && has "is private" && log_is ""
}
t_the_own_check_of_the_repository_is_kept() {
  cp "$ROOT/templates/check.yml" "$FAKE/main-check.yml"
  run mirror org/app --yes; code 0 && log_is "create secret branch put mirror.yml  pr "
}
t_a_check_that_cannot_be_called_is_refused() {
  echo "on: push" >"$FAKE/main-check.yml"; run mirror org/app --yes; code 1 && has "workflow_call" && log_is ""
}
refused() { run mirror org/app --yes; code 1 && has "$1" && log_is ""; }
t_a_personal_repository_is_refused() { echo "org/app User false true main true true" >"$FAKE/info"; refused "not in an organization"; }
t_a_fork_is_refused() { echo "org/app Organization true true main true true" >"$FAKE/info"; refused "is a fork"; }
t_an_administrator_is_needed() { echo "org/app Organization false false main true true" >"$FAKE/info"; refused "not an administrator"; }
t_a_public_email_is_needed() { echo >"$FAKE/email"; refused "no public email"; }
t_the_workflow_scope_is_needed() { echo "repo" >"$FAKE/scopes"; refused "gh auth refresh -s workflow"; }
t_help_and_wrong_use() {
  run --help; code 0 && has "COMMANDS" || return 1
  run mirror --help; code 0 && has "FLAGS" || return 1
  run nope; code 1 && has "unknown command" || return 1
  run mirror --nope; code 1 && has "unknown flag"
}

# ---------- init ----------

init() { TOKEN_IN=${TOKEN_IN-agent-token} run init org/app --yes "$@"; }
ALL_STEPS="triage accept fork actions secret-fork secret-project parents[]=abc dev=new-commit pr "
t_init_does_every_step() {
  init
  code 0 && log_is "$ALL_STEPS" && has "https://github.com/org/app/pull/1" &&
    has "git clone --branch dev https://github.com/bob/app.git" &&
    [ "$(cat "$FAKE/saved-fork" "$FAKE/saved-project")" = agent-tokenagent-token ]
}
t_init_never_shows_the_token() { init; code 0 && ! grep -q agent-token <<<"$OUT"; }
t_init_without_a_yes_changes_nothing() { TOKEN_IN=agent-token run init org/app; code 1 && log_is ""; }
t_init_again_before_the_merge_uses_the_same_pull_request() {
  init; echo triage >"$FAKE/role"; : >"$FAKE/log"; init
  code 0 && log_is "actions secret-fork secret-project " && has "pull/1"
}
t_init_again_after_the_merge_asks_for_nothing() {
  touch "$FAKE/main-sync-fork.yml" "$FAKE/main-upstream-pr.yml"; echo FORK_SYNC_TOKEN >"$FAKE/secrets"
  TOKEN_IN='' run init org/app; code 0 && log_is "" && has "already works"
}
t_init_new_token_replaces_both() {
  touch "$FAKE/main-sync-fork.yml" "$FAKE/main-upstream-pr.yml"; echo FORK_SYNC_TOKEN >"$FAKE/secrets"
  echo triage >"$FAKE/role"; echo "bob/app org/app" >"$FAKE/fork"; echo work >"$FAKE/dev"
  init --new-token; code 0 && log_is "actions secret-fork secret-project " && [ "$(cat "$FAKE/dev")" = work ]
}
t_init_keeps_the_work_on_dev() {
  echo "bob/app org/app" >"$FAKE/fork"; echo work >"$FAKE/dev"; init
  code 0 && grep -qF 'parents[]=work' "$FAKE/log"
}
t_init_finds_the_pull_request_the_workflow_opened_first() { touch "$FAKE/race"; init; code 0 && has "pull/1"; }
t_init_allows_forks_of_a_private_project() {
  echo "org/app Organization false true main true false" >"$FAKE/info"; init
  code 0 && log_is "${ALL_STEPS/fork/allow fork}"
}
t_init_tells_when_the_organization_forbids_forks() {
  echo "org/app Organization false true main true false" >"$FAKE/info"; touch "$FAKE/no-forking"; init
  code 1 && has "organizations/org/settings/member_privileges" && log_is "triage accept "
}
t_init_notes_an_agent_that_can_write() {
  echo write >"$FAKE/role"; init; code 0 && has "NOTE: bob can write" && ! grep -q triage "$FAKE/log"
}
init_refused() { init; code 1 && has "$1" && log_is ""; }
t_init_refuses_the_token_of_the_user() { TOKEN_IN=good-token init_refused "your own account"; }
t_init_refuses_a_bad_token() { TOKEN_IN=bad init_refused "GitHub refused the token"; }
t_init_refuses_a_token_without_the_scopes() { echo "repo:status, workflow" >"$FAKE/agent-scopes"; init_refused "scopes repo and workflow"; }
t_init_refuses_a_fine_grained_token() { : >"$FAKE/agent-scopes"; init_refused "classic token"; }
t_init_refuses_another_repository_of_the_same_name() { echo "bob/app -" >"$FAKE/fork"; init_refused "is not a fork of org/app"; }
t_init_refuses_a_personal_repository() { echo "org/app User false true main true true" >"$FAKE/info"; init_refused "every collaborator can write"; }
t_init_refuses_a_main_branch_named_dev() { echo "org/app Organization false true dev true true" >"$FAKE/info"; init_refused "main branch of org/app is dev"; }
t_init_does_not_force_a_fork_with_its_own_commits() { touch "$FAKE/diverged"; init; code 1 && has "commits of its own" && [ ! -e "$FAKE/dev" ]; }
t_init_tells_when_the_fork_takes_long() { touch "$FAKE/slow"; BOT_FLOW_WAIT=0 init; code 1 && has "still making bob/app"; }
t_init_help() { run init --help; code 0 && has "FLAGS" && has "signed in as yourself"; }

# ---------- import ----------

# outside: the project has a private file and newer work; ana/app has the release, and pull request 7
# of eva, who changes README.md. Only local repositories: an https request fails.
outside() {
  local w=$FAKE/w
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_ALLOW_PROTOCOL=file GIT_CONFIG_COUNT=2 \
    GIT_CONFIG_KEY_0="url.$FAKE/org.git.insteadOf" GIT_CONFIG_VALUE_0=https://github.com/org/app.git \
    GIT_CONFIG_KEY_1="url.$FAKE/ana.git.insteadOf" GIT_CONFIG_VALUE_1=https://github.com/ana/app.git
  git init -q --bare -b main "$FAKE/org.git"; git init -q --bare -b main "$FAKE/ana.git"; git init -q -b main "$w"
  git -C "$w" config user.name Ana; git -C "$w" config user.email ana@example.org
  printf '%s\n' one two three four five six seven >"$w/README.md"
  git -C "$w" add -A; git -C "$w" commit -qm "Release v0.1.0"; git -C "$w" push -q "$FAKE/ana.git" main
  git -C "$w" switch -qc pr; git -C "$w" config user.name Eva; git -C "$w" config user.email eva@example.org
  propose seven SEVEN
  git -C "$w" switch -q --orphan private; git -C "$w" config user.name Ana
  printf '%s\n' ONE two three four five six seven >"$w/README.md"; echo secret >"$w/AGENTS.md"
  git -C "$w" add -A; git -C "$w" commit -qm "private work"; git -C "$w" push -q "$FAKE/org.git" private:main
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
  [ "$(in_org log -1 --format='%an <%ae>' contribution-7)" = "Eva <eva@example.org>" ] &&
    [ "$(in_org show contribution-7:README.md | tr '\n' ' ')" = "ONE two three four five six SEVEN " ] &&
    [ "$(in_org show contribution-7:AGENTS.md)" = secret ] &&
    [ "$(in_org rev-list --count main..contribution-7)" = 1 ] &&
    in_org log -1 --format=%B contribution-7 | grep -Fxq "Contribution: ana/app#7 $HEAD7 by eva"
}
t_import_without_a_yes_changes_nothing() {
  outside; run import 7 -R org/app; code 1 && log_is "" && ! in_org rev-parse -q --verify refs/heads/contribution-7 >/dev/null
}
t_import_again_adds_only_what_is_new() {
  outside; bring; propose six SIX; echo "open https://github.com/org/app/pull/1" >"$FAKE/org-pr"; : >"$FAKE/log"; bring
  code 0 && log_is "" && [ "$(in_org rev-list --count main..contribution-7)" = 2 ] &&
    [ "$(in_org show contribution-7:README.md | tr '\n' ' ')" = "ONE two three four five SIX SEVEN " ]
}
t_import_again_with_nothing_new_changes_nothing() {
  outside; bring; echo "open https://github.com/org/app/pull/1" >"$FAKE/org-pr"; : >"$FAKE/log"; run import 7 -R org/app
  code 0 && log_is "" && has "pull/1" && [ "$(in_org rev-list --count main..contribution-7)" = 1 ]
}
t_import_after_the_merge_says_so() {
  outside; echo "merged https://github.com/org/app/pull/1" >"$FAKE/org-pr"; bring; code 0 && has "already accepted" && log_is ""
}
t_import_refuses_workflow_files() {
  outside; printf '%s\n' README.md .github/workflows/check.yml >"$FAKE/public-files"; bring
  code 1 && has "could read the secrets" && log_is "" && ! in_org rev-parse -q --verify refs/heads/contribution-7 >/dev/null
}
t_import_tells_about_a_conflict() { outside; propose one uno; bring; code 1 && has "conflicts with org/app" && has "README.md" && log_is ""; }
t_import_refuses_a_closed_pull_request() { outside; sed -i.bak 's/^open/closed/' "$FAKE/public-pr"; bring; code 1 && has "is closed"; }
t_import_keeps_a_branch_it_did_not_make() {
  outside; in_org branch contribution-7 main; bring; code 1 && has "did not make" && log_is ""
}
t_import_stops_when_the_pull_request_moves() {
  outside; git -C "$FAKE/w" commit -q --allow-empty -m more; git -C "$FAKE/w" push -q "$FAKE/ana.git" "HEAD:refs/pull/7/head"
  bring; code 1 && has "changed just now" && log_is ""
}
t_import_shows_no_control_characters() {
  outside; printf 'open main %s eva 1 Fix \033[31mred\n' "$HEAD7" >"$FAKE/public-pr"; bring; code 0 && ! grep -q $'\033' <<<"$OUT"
}
t_import_takes_a_hash() { outside; run import '#7' -R org/app --yes; code 0 && has "by eva"; }
t_import_takes_the_link() {
  outside; run import https://github.com/Ana/app/pull/7/files -R org/app --yes; code 0 && has "by eva"
}
t_import_refuses_a_link_to_another_repository() {
  outside; run import https://github.com/eva/app/pull/7 -R org/app --yes
  code 1 && has "eva/app is not the public repository of org/app" && has "ana/app" && log_is ""
}
t_import_refuses_a_link_that_is_not_a_pull_request() {
  run import https://github.com/ana/app/pull/x -R org/app; code 1 && has "is not a link to a pull request"
}
t_import_in_the_public_clone_asks_for_the_private_one() {
  echo ana/app >"$FAKE/folder"; run import 7; code 1 && has "ana/app is the public repository" && has "import 12 -R my-org/app"
}
t_import_takes_the_long_repo_flag() { outside; run import 7 --repo=org/app -y; code 0 && has "by eva"; }
t_import_refuses_the_repository_without_the_flag() {
  run import 7 org/app; code 1 && has "unknown argument org/app" && has "import 12 -R org/app"
}
t_import_needs_the_repository_after_the_flag() { run import 7 -R; code 1 && has "needs the private repository"; }
t_a_short_yes_works() { run mirror org/app -y; code 0 && has "https://github.com/org/app/pull/1"; }
t_import_needs_a_number() { run import -R org/app; code 1 && has "tell which pull request"; }
t_import_help() { run import --help; code 0 && has "NUMBER"; }

# ---------- check ----------

# working: a project with the agent and the mirror, all in order.
working() {
  local f
  for f in sync-fork upstream-pr mirror; do
    cp "$ROOT/templates/workflows/$f.yml" "$FAKE/main-$f.yml"
    echo active >"$FAKE/state-$f"
    echo "success 2026-05-02T10:00:00Z https://github.com/run/$f" >"$FAKE/run-$f"
  done
  cp "$ROOT/templates/check.yml" "$FAKE/main-check.yml"
  printf '%s\n' "FORK_SYNC_TOKEN 2026-05-01T10:00:00Z" "MIRROR_TOKEN 2026-05-01T10:00:00Z" >"$FAKE/secrets"
  echo "v$(cat "$ROOT/VERSION")" >"$FAKE/latest"
  echo bob/app >"$FAKE/agent-fork"; echo true >"$FAKE/fork-admin"; echo triage >"$FAKE/role"
  echo 2026-05-01T10:00:00Z >"$FAKE/fork-secret"
  echo identical >"$FAKE/compare-main"; echo 0 >"$FAKE/compare-dev"; echo public >"$FAKE/public"
}
check() { run check org/app; log_is "" && code "$1" && has "$2"; }
t_check_finds_no_problem_and_changes_nothing() {
  working; check 0 "No problems found." && ! grep -Eq '  (FAIL|note|[?])  ' <<<"$OUT"
}
t_check_of_a_project_without_bot_flow_is_not_a_problem() {
  check 0 "To set it up: gh bot-flow init org/app" && has "To set it up: gh bot-flow mirror org/app"
}
t_check_finds_a_missing_file() { working; rm "$FAKE/main-upstream-pr.yml"; check 1 "upstream-pr.yml is missing"; }
t_check_finds_a_missing_token_in_the_project() {
  working; echo "MIRROR_TOKEN 2026-05-01T10:00:00Z" >"$FAKE/secrets"; check 1 "FORK_SYNC_TOKEN is missing"
}
t_check_finds_a_missing_token_in_the_fork() { working; rm "$FAKE/fork-secret"; check 1 "UPSTREAM_PR_TOKEN is missing"; }
t_check_finds_a_failed_run() {
  working; echo "failure 2026-05-03T10:00:00Z https://github.com/run/9" >"$FAKE/run-sync-fork"
  check 1 "it failed on 2026-05-03" && has "https://github.com/run/9" && has "init org/app --new-token" &&
    has "1 problem found."
}
t_check_does_not_blame_a_token_replaced_after_the_failure() {
  working; echo "failure 2026-04-03T10:00:00Z https://github.com/run/9" >"$FAKE/run-sync-fork"
  check 0 "before the token was replaced"
}
t_check_finds_a_disabled_workflow() { working; echo disabled_manually >"$FAKE/state-upstream-pr"; check 1 "upstream-pr.yml is disabled in bob/app"; }
t_check_finds_a_fork_that_is_behind() { working; echo behind >"$FAKE/compare-main"; check 1 "is behind org/app"; }
t_check_finds_a_fork_with_its_own_commits() { working; echo diverged >"$FAKE/compare-main"; check 1 "commits of its own"; }
t_check_finds_a_fork_without_dev() { working; rm "$FAKE/compare-dev"; check 1 "no branch dev"; }
t_check_notes_an_agent_that_can_write() { working; echo write >"$FAKE/role"; check 0 "bob can write to org/app"; }
t_check_shows_what_waits_for_the_user() {
  working; echo https://github.com/org/app/pull/3 >"$FAKE/pr"; echo 1 >"$FAKE/compare-dev"; echo v1.2.0 >"$FAKE/drafts"
  check 0 "waits for you: https://github.com/org/app/pull/3" && has "a draft waits for you: v1.2.0"
}
t_check_notes_work_without_a_pull_request() { working; echo 2 >"$FAKE/compare-dev"; check 0 "no open pull request"; }
t_check_notes_an_old_version() { working; echo v99.0.0 >"$FAKE/latest"; check 0 "not on the latest bot-flow, v99.0.0: sync-fork.yml"; }
t_check_notes_a_mirror_file_without_links() {
  working; sed -i.bak '/pull-requests: read/d' "$FAKE/main-mirror.yml"; check 0 "cannot mark contributions as merged"
}
t_check_finds_a_check_file_the_mirror_cannot_call() { working; echo "on: push" >"$FAKE/main-check.yml"; check 1 "cannot be called by the mirror"; }
t_check_finds_a_missing_public_repository() { working; rm "$FAKE/public"; check 1 "ana/app does not exist"; }
t_check_says_what_the_account_cannot_see() {
  working; echo "org/app Organization false false main true true" >"$FAKE/info"; rm "$FAKE/fork-admin"
  check 0 "only an administrator can see" && has "the fork bob/app: ana cannot see it" && has "Lines with ?"
}
t_check_of_the_fork_goes_to_the_project() { working; run check bob/app; code 0 && has "org/app, seen by ana"; }
t_check_does_not_take_a_network_failure_for_a_problem() {
  working; touch "$FAKE/offline"; check 1 "could not read" && ! grep -q "FAIL" <<<"$OUT"
}
t_check_help() { run check --help; code 0 && has "only reads"; }

for t in $(declare -F | awk '$3 ~ /^t_/ { print $3 }'); do
  count=$((count + 1)); setup
  if "$t"; then echo "ok $count - ${t#t_}"; else echo "not ok $count - ${t#t_}"; failed=$((failed + 1)); fi
  rm -rf "$FAKE"
done
echo "1..$count"; [ "$failed" = 0 ] || { echo "# $failed failed"; exit 1; }
