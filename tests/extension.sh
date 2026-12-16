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
  echo "org/app Organization false true main" >"$FAKE/info"
  echo 409 >"$FAKE/refs"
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
t_a_personal_repository_is_refused() { echo "org/app User false true main" >"$FAKE/info"; refused "not in an organization"; }
t_a_fork_is_refused() { echo "org/app Organization true true main" >"$FAKE/info"; refused "is a fork"; }
t_an_administrator_is_needed() { echo "org/app Organization false false main" >"$FAKE/info"; refused "not an administrator"; }
t_a_public_email_is_needed() { echo >"$FAKE/email"; refused "no public email"; }
t_the_workflow_scope_is_needed() { echo "repo" >"$FAKE/scopes"; refused "gh auth refresh -s workflow"; }
t_help_and_wrong_use() {
  run --help; code 0 && has "COMMANDS" || return 1
  run mirror --help; code 0 && has "FLAGS" || return 1
  run nope; code 1 && has "unknown command" || return 1
  run mirror --nope; code 1 && has "unknown flag"
}

for t in $(declare -F | awk '$3 ~ /^t_/ { print $3 }'); do
  count=$((count + 1)); setup
  if "$t"; then echo "ok $count - ${t#t_}"; else echo "not ok $count - ${t#t_}"; failed=$((failed + 1)); fi
  rm -rf "$FAKE"
done
echo "1..$count"; [ "$failed" = 0 ] || { echo "# $failed failed"; exit 1; }
