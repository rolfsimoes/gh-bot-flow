#!/usr/bin/env bash
# Public checks for bot-flow: tests of the files the mirror keeps. No network.
# The tests of the files the mirror leaves out are in .prumo/tests/test_flow.sh.
# Prints "ok N - name" or "not ok N - name"; exits 1 if any check fails. The rules of prumo are not
# tested here: the release check calls the public action of prumo, and prumo tests its own rules.
# The t_ functions are called by main in tests/lib.sh, which shellcheck does not follow here.
# shellcheck disable=SC2317,SC2329
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ensure_pyyaml || exit 1

# The release tag of the public action of prumo that check.yml calls. It is read from the file, since
# Dependabot moves it.
PRUMO_TAG=$(sed -nE 's#^ *(- )?uses: rolfsimoes/prumo/check@(v[0-9]+\.[0-9]+\.[0-9]+)$#\2#p' "$CF")

# ---------- all flow files ----------

t_version_file_is_the_release_version() {
  setup
  req eq "$VERSION" 0.27.0
}

t_no_action_has_a_secret_or_a_credential_url_in_a_run_block_and_none_reads_secrets() {
  setup
  local f
  acts_exist || return 1
  for f in "${ALL_ACT[@]}"; do
    # shellcheck disable=SC2016
    if run_blocks "$f" | grep -Eq 'secrets\.|https://[^[:space:]]*@|x-access-token|Authorization'; then
      echo "# a secret or a credential url in a run block of $f" >&2
      return 1
    fi
    if grep -v '^[[:space:]]*#' "$f" | grep -Fq 'secrets.'; then
      echo "# secrets. in $f" >&2
      return 1
    fi
  done
}

# Secrets and github values come in as inputs, so an action never reads these contexts itself.
t_no_action_reads_the_github_context_in_an_expression() {
  setup
  local f
  acts_exist || return 1
  for f in "${ALL_ACT[@]}"; do
    if grep -v '^[[:space:]]*#' "$f" | grep -Eq '\$\{\{[^}]*(secrets|github)\.'; then
      echo "# a secrets or github expression in $f" >&2
      return 1
    fi
  done
}

t_no_expression_inside_any_run_block_of_the_actions() {
  setup
  local f
  acts_exist || return 1
  for f in "${ALL_ACT[@]}"; do
    req test -n "$(run_blocks "$f")" || return 1
    # shellcheck disable=SC2016
    if run_blocks "$f" | grep -Fq '${{'; then
      echo "# \${{ inside a run block of $f" >&2
      return 1
    fi
  done
}

t_action_files_and_templates_are_valid_yaml() {
  setup
  need_pyyaml || return 1
  acts_exist && tpls_exist || return 1
  req python3 -I -c 'import sys, yaml
for p in sys.argv[1:]:
    yaml.safe_load(open(p))' "${ALL_ACT[@]}" "${ALL_TPL[@]}"
}

t_each_action_is_a_composite_action_with_a_name_a_description_and_shell_on_every_run_step() {
  setup
  local f
  acts_exist || return 1
  for f in "${ALL_ACT[@]}"; do
    req yaml_py "$f" 'assert d["runs"]["using"] == "composite", d.get("runs")
assert d.get("name") and d.get("description"), sorted(d)
st = d["runs"]["steps"]
assert st
for s in st:
    assert ("run" in s) != ("uses" in s), s
    if "run" in s:
        assert s.get("shell") == "bash", s' || return 1
  done
}

t_every_external_uses_in_the_actions_is_pinned_by_a_full_sha_with_a_version_comment() {
  setup
  local f
  acts_exist || return 1
  for f in "${ALL_ACT[@]}"; do
    if grep -E '^[[:space:]]*(- )?uses:' "$f" | grep -Fv 'uses: ./' \
      | grep -Evq '@[0-9a-f]{40} # v[0-9]+\.[0-9]+\.[0-9]+[[:space:]]*$'; then
      echo "# unpinned uses in $f" >&2
      return 1
    fi
  done
}

t_the_templates_use_only_the_bot_flow_actions_at_the_version_and_the_repo_check() {
  setup
  local f
  tpls_exist || return 1
  for f in "${ALL_TPL[@]}"; do
    if grep -E '^[[:space:]]*(- )?uses:' "$f" | grep -Fv 'uses: ./.github/workflows/check.yml' \
      | grep -Evq "uses:[[:space:]]*rolfsimoes/gh-bot-flow/[a-z-]+@v${VERSION}[[:space:]]*\$"; then
      echo "# another uses in $f" >&2
      return 1
    fi
    ! grep -Eq 'uses:[[:space:]]*\./[a-z]' "$f" || { echo "# local action in $f" >&2; return 1; }
  done
}

t_the_templates_folder_holds_exactly_the_three_callers() {
  setup
  req eq "$(find "$TWFDIR" -mindepth 1 -printf "%f\n" 2>/dev/null | sort | tr '\n' ' ')" \
    "mirror.yml prumo.yml sync-fork.yml "
}

# The settings of the flow are in one file, and no code holds a number of them.
t_defaults_toml_holds_the_limits_of_the_flow() {
  setup
  cat >"$T/want" <<'EOF'
# The limits of the flow. A project changes them in its own .github/bot-flow.toml, on its main branch.
minutes_for_checks = 20
needs_checks = true
seconds_for_late_checks = 60
EOF
  req test -f "$ROOT/defaults.toml" || return 1
  req cmp -s "$ROOT/defaults.toml" "$T/want"
}

# limit_lines FILE: the lines of the file, comments left out, that hold the number of a limit (24, 3, 20, or
# these in seconds or minutes) next to a word of time. The numbers are read from the settings, never written
# in the code.
limit_lines() {
  sed -E 's/(^|[[:space:]])#.*$//' "$1" |
    grep -En '(^|[^0-9A-Za-z_.:/-])(24|3|20|72|4320|1200|86400|259200)([^0-9A-Za-z_.:/-]|$)' |
    grep -Ei 'hour|day|minute|3600' || true
}

# shellcheck disable=SC2016
t_the_guard_of_the_limits_sees_a_number_of_a_limit_and_leaves_a_version_alone() {
  setup
  printf '%s\n' 'hours=24' 'echo "after 24 hours"' 'DAYS=3' 'wait=$((20 * 60)) # minutes' 'minutes: 20' >"$T/bad"
  req eq "$(limit_lines "$T/bad" | wc -l | tr -d ' ')" 4 || return 1
  printf '%s\n' '# 24 hours, 3 days and 20 minutes' 'tag v0.24.0 of the days' 'retention-days: 1' \
    'for try in 1 2 3 20; do sleep 3; done' 'x=$((a + 3))' 'per_page=100' >"$T/good"
  req eq "$(limit_lines "$T/good" | wc -l | tr -d ' ')" 0
}

t_no_code_holds_a_number_of_the_limits_of_the_flow() {
  setup
  local f hit
  for f in "$ROOT/gh-bot-flow" "$ROOT"/commands/* "$ROOT"/*/action.yml "$ROOT/mirror-tree/public-files.sh"; do
    [ -f "$f" ] || continue
    hit=$(limit_lines "$f")
    [ -z "$hit" ] || { echo "# $f: $hit" >&2; return 1; }
  done
}

# The replay needs git, so the action is not only API calls. The token stays the GH_TOKEN of a call.
t_sync_fork_yml_uses_the_fork_token_only_as_the_gh_token_of_a_call() {
  setup
  local other
  req test -f "$ACT_SF" || return 1
  ! grep -Eq 'GIT_ASKPASS|FORK_SYNC_KEY' "$ACT_SF" || return 1
  # shellcheck disable=SC2016
  other=$(run_blocks "$ACT_SF" | grep -F 'FORK_TOKEN' | grep -Fv 'GH_TOKEN=$FORK_TOKEN' | grep -Fv -- '-z "$FORK_TOKEN"' || true)
  [ -z "$other" ] || { echo "# the fork token is used in another way: $other" >&2; return 1; }
  # shellcheck disable=SC2016
  req test -n "$(run_blocks "$ACT_SF" | grep -F 'GH_TOKEN=$FORK_TOKEN')"
}

# ---------- check.yml and the dependabot files, static ----------

t_check_yml_is_a_reusable_workflow_with_an_optional_string_input_tree() {
  setup
  req test -f "$CF" || return 1
  need_pyyaml || return 1
  req python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
p = d.get("on") if "on" in d else d.get(True)
assert list(p) == ["workflow_call"], list(p)
i = p["workflow_call"]["inputs"]
assert sorted(i) == ["tag", "tree"], list(i)
assert i["tree"]["type"] == "string", i["tree"]
assert not i["tree"].get("required", False), i["tree"]
assert d["permissions"] == {"contents": "read"}, d.get("permissions")' "$CF"
}

t_check_yml_of_bot_flow_declares_the_optional_string_input_tag_and_uses_it() {
  setup
  req test -f "$CF" || return 1
  need_pyyaml || return 1
  req python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
p = d.get("on") if "on" in d else d.get(True)
i = p["workflow_call"]["inputs"]
assert sorted(i) == ["tag", "tree"], list(i)
assert i["tag"]["type"] == "string", i["tag"]
assert not i["tag"].get("required", False), i["tag"]
assert i["tag"].get("default", "") == "", i["tag"]
desc = str(i["tag"].get("description", ""))
assert "no package version" not in desc and "no mirror" not in desc, desc' "$CF" \
    && req grep -Fq 'inputs.tag' "$CF"
}

t_check_yml_downloads_the_tree_artifact_or_checks_out_and_runs_make_check_and_then_the_prumo_action() {
  setup
  req test -f "$CF" || return 1
  req grep -Eq 'uses:[[:space:]]*actions/download-artifact@[0-9a-f]{40}' "$CF" \
    && req grep -Eq 'uses:[[:space:]]*actions/checkout@[0-9a-f]{40}' "$CF" \
    && req grep -Eq 'uses:[[:space:]]*rolfsimoes/prumo/check@v[0-9]+\.[0-9]+\.[0-9]+[[:space:]]*$' "$CF" \
    && req grep -Fq 'tree.tar' "$CF" \
    && ! grep -Fq 'pip install' "$CF" \
    && ! grep -Fq 'is not v' "$CF" \
    && ! grep -Fq 'tests/prumo' "$CF" \
    && run_blocks "$CF" | grep -Fq 'make check' \
    && req eq "$(top_permissions "$CF")" "contents:read"
}

# The last step is the public action of prumo, by a release tag: the folder of the tree, the release
# scope and the tag. It is no shell code any more, and it comes after make check.
t_check_yml_runs_the_prumo_action_last_with_the_folder_the_release_scope_and_the_tag_input() {
  setup
  req test -f "$CF" || return 1
  need_pyyaml || return 1
  req yaml_py "$CF" 'steps = d["jobs"]["check"]["steps"]
mk = [i for i, s in enumerate(steps) if "make check" in str(s.get("run", ""))]
pr = [i for i, s in enumerate(steps) if str(s.get("uses", "")).startswith("rolfsimoes/prumo/check@")]
assert len(mk) == 1 and pr == [len(steps) - 1] and mk[0] < pr[0], (mk, pr)
s = steps[pr[0]]
assert s["uses"] == "rolfsimoes/prumo/check@" + sys.argv[3], s["uses"]
want = {"dir": "\x24{{ env.CHECK_DIR }}", "release": True, "tag": "\x24{{ inputs.tag }}"}
assert s["with"] == want, s["with"]
assert not {"run", "env", "if", "continue-on-error"} & set(s), s
assert "continue-on-error" not in d["jobs"]["check"], d["jobs"]["check"]
assert "inputs.tree" not in str(steps[mk[0]].get("if", "")), steps[mk[0]]' "$PRUMO_TAG" \
    && ! grep -Fq 'RELEASE_TAG' "$CF"
}

# test.yml is gone: the pull request runs the whole suite through prumo.yml and .prumo/check.
t_test_yml_does_not_exist() {
  setup
  req test ! -e "$WFDIR/test.yml"
}

t_check_yml_has_no_expression_in_a_run_block_and_no_secret() {
  setup
  req test -f "$CF" || return 1
  req test -n "$(run_blocks "$CF")" || return 1
  # shellcheck disable=SC2016
  ! run_blocks "$CF" | grep -Fq '${{' && ! grep -Fq 'secrets.' "$CF"
}

# Dependabot reads exclude-paths as globs relative to the directory, so there is no leading slash.
# The callers hold bot-flow tags, which Dependabot moves, so nothing is excluded. A new release of another
# package waits 3 days, and one of rolfsimoes does not.
t_templates_dependabot_yml_updates_github_actions_weekly_at_the_root_with_a_cooldown_and_excludes_no_path() {
  setup
  req test -f "$TDEP" || return 1
  need_pyyaml || return 1
  req python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
assert d["version"] == 2, d
u = d["updates"]
assert len(u) == 1, u
u = u[0]
assert u["package-ecosystem"] == "github-actions", u
assert u.get("directory") == "/" or u.get("directories") == ["/"], u
assert u["schedule"]["interval"] == "weekly", u
assert "exclude-paths" not in u, u
assert u["open-pull-requests-limit"] == 1, u
assert u["cooldown"] == {"default-days": 3, "exclude": ["rolfsimoes/*"]}, u.get("cooldown")
assert len(u["groups"]) == 1 and list(u["groups"].values())[0]["patterns"] == ["*"], u["groups"]' "$TDEP"
}

t_prumo_template_runs_on_pull_request_only_and_cancels_a_superseded_run() {
  setup
  req yaml_py "$TWFDIR/prumo.yml" 'p = d.get("on") if "on" in d else d.get(True)
assert "push" not in p and list(p) == ["pull_request"], list(p)
c = d["concurrency"]
assert c["group"] == "prumo-\x24{{ github.event.pull_request.number }}", c
assert c["cancel-in-progress"] is True, c
w = d["jobs"]["prumo"]["steps"][-1]["with"]
assert w["base-sha"] == "\x24{{ github.event.pull_request.base.sha }}", w'
}

t_sync_fork_template_job_if_runs_only_on_the_default_branch_and_keeps_the_old_guards() {
  setup
  local c
  c=$(job_if_lines "$TWFDIR/sync-fork.yml")
  req eq "$(printf '%s\n' "$c" | grep -Fc 'github.ref_name == github.event.repository.default_branch')" 1 || return 1
  req grep -Fq '!github.event.repository.fork' <<<"$c" || return 1
  req grep -Fq "github.event.repository.owner.type == 'Organization'" <<<"$c" || return 1
  req grep -Fq '!github.event.deleted' <<<"$c" || return 1
  req yaml_py "$TWFDIR/sync-fork.yml" 'p = d.get("on") if "on" in d else d.get(True)
assert list(p) == ["push"] and p["push"]["branches"] == ["**"], p'
}

t_sync_fork_template_permissions_are_contents_read_and_pull_requests_read() {
  setup
  req eq "$(top_permissions "$TWFDIR/sync-fork.yml" | sort | tr '\n' ' ')" "contents:read pull-requests:read "
}

t_sync_fork_template_job_if_skips_a_branch_delete() {
  setup
  req eq "$(job_if_lines "$TWFDIR/sync-fork.yml" | grep -Fc '!github.event.deleted')" 1
}

t_sync_fork_yml_the_forced_updates_are_guarded_ones_of_dev_and_of_a_hotfix_branch() {
  setup
  local calls
  req test -f "$ACT_SF" || return 1
  calls=$(run_blocks "$ACT_SF" | grep -E '^[[:space:]]+move_branch ' | sed 's/^ *//; s/ ||.*//')
  # shellcheck disable=SC2016
  req eq "$calls" 'move_branch "$BRANCH"
move_branch dev' || return 1
  # Two forced updates: the reset of dev and the delete of a merged hotfix branch. Each names the commit
  # that the branch must still be at.
  # shellcheck disable=SC2016
  req eq "$(run_blocks "$ACT_SF" | grep -Eic 'force[^a-z]*true')" 2 || return 1
  # shellcheck disable=SC2016
  req eq "$(run_blocks "$ACT_SF" | grep -F 'force:true' | grep -Fc 'beforeOid:$before')" 2 || return 1
  # shellcheck disable=SC2016
  req eq "$(run_blocks "$ACT_SF" | grep -Fc -- '-f name=refs/heads/dev')" 1 \
    && req eq "$(run_blocks "$ACT_SF" | grep -Fc -- '-f "name=refs/heads/$1"')" 1 \
    && run_blocks "$ACT_SF" | grep -Fq '[[ $name =~ ^bot-flow-hotfix/[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] || continue'
}

# The replay of the new work is in sync-fork now. One push has no lease: the plain one in the commands
# printed for a merge commit. It forces nothing.
t_sync_fork_pushes_only_dev_with_a_lease_never_forced() {
  setup
  local pushes p r plain='&& git push origin dev:refs/heads/dev"'
  req test -f "$ACT_SF" || return 1
  # a command split by a backslash is joined first
  pushes=$(run_blocks "$ACT_SF" | sed -e ':a' -e '/\\$/N; s/\\\n//; ta' | grep -E 'git .*push ')
  req eq "$(grep -Fc -- "$plain" <<<"$pushes")" 1 || return 1
  pushes=$(grep -Fv -- "$plain" <<<"$pushes")
  req test -n "$pushes" || return 1
  while IFS= read -r p; do
    req grep -Fq -- '--force-with-lease=refs/heads/dev:' <<<"$p" || return 1
    if grep -Eq -- '--force([[:space:]]|$)|--mirror|[[:space:]]-f([[:space:]]|$)|[[:space:]:"]\+[^[:space:]]' <<<"$p"; then
      echo "# forced push in $ACT_SF: $p" >&2
      return 1
    fi
    while IFS= read -r r; do
      req eq "$r" refs/heads/dev || return 1
    done < <(grep -o "refs/heads/[[:alnum:]_\${}-]*" <<<"${p#*--force-with-lease=refs/heads/dev:}")
    req grep -Fq ':refs/heads/dev' <<<"$p" || return 1
  done <<<"$pushes"
}

# upstream-pr opens nothing, changes nothing and calls nothing: it says which command to use. The inputs
# stay, all optional, so an old caller works.
t_upstream_pr_action_only_says_to_run_ready() {
  setup
  local steps
  req test -f "$ACT_UF" || return 1
  run_blocks "$ACT_UF" >"$T/blocks"
  req grep -Fq 'A push to dev opens no pull request any more. When the work is checked, the agent runs: gh bot-flow ready COMMIT' \
    "$T/blocks" || return 1
  steps=$(grep -Fv 'gh bot-flow ready COMMIT' "$T/blocks" || true)
  if grep -Eq 'gh (api|pr|auth|secret|repo|release|workflow)|git |curl|GH_TOKEN|[$][{]?(PR|REPO)_TOKEN' <<<"$steps"; then
    echo "# upstream-pr calls something: $steps" >&2
    return 1
  fi
  req yaml_py "$ACT_UF" 'assert sorted(d["inputs"]) == ["head-owner", "pr-token", "repo-token"], sorted(d["inputs"])
assert not any(v.get("required") for v in d["inputs"].values()), d["inputs"]
assert all("uses" not in s for s in d["runs"]["steps"]), d["runs"]["steps"]'
}

t_mirror_yml_checks_that_a_tag_commit_is_on_the_default_branch() {
  setup
  # shellcheck disable=SC2016
  mir_runs | grep -Fq 'merge-base --is-ancestor "$SHA" "origin/$DEFAULT_BRANCH"' || return 1
}

t_mirror_yml_makes_one_release_commit_by_the_mirror_owner() {
  setup
  local r
  r=$(mir_runs)
  req test -n "$r" || return 1
  # shellcheck disable=SC2016
  printf '%s\n' "$r" | grep -Fq 'commit-tree' \
    && printf '%s\n' "$r" | grep -Fq 'Release $REF_NAME' \
    && printf '%s\n' "$r" | grep -Fq 'GIT_AUTHOR_NAME' \
    && printf '%s\n' "$r" | grep -Fq 'GIT_AUTHOR_EMAIL' \
    && printf '%s\n' "$r" | grep -Fq 'GIT_COMMITTER_NAME' \
    && printf '%s\n' "$r" | grep -Fq 'GIT_COMMITTER_EMAIL' \
    && printf '%s\n' "$r" | grep -Fq 'refs/heads/$DEFAULT_BRANCH' \
    && printf '%s\n' "$r" | grep -Fq 'refs/tags/$REF_NAME'
}

# The mirror push is a local path in the dry runs, so no credential helper is called there. The
# token reaches git only if each mirror push, fetch and ls-remote line sets GH_TOKEN for that
# command; checked on the text.
t_mirror_yml_every_git_push_and_fetch_line_passes_the_token_as_gh_token() {
  setup
  local lines bad
  lines=$(mir_runs | grep -E 'git (push|fetch|ls-remote)' || true)
  req test -n "$lines" || return 1
  printf '%s\n' "$lines" | grep -Eq 'git push' || return 1
  printf '%s\n' "$lines" | grep -Eq 'git fetch' || return 1
  # shellcheck disable=SC2016
  bad=$(printf '%s\n' "$lines" | grep -Evc 'GH_TOKEN=\$MIRROR_TOKEN git (push|fetch|ls-remote)' || true)
  req eq "$bad" 0
}

t_mirror_yml_pushes_branch_and_tag_in_one_atomic_push() {
  setup
  local pushes
  pushes=$(mir_runs | grep -E 'git push' || true)
  req eq "$(printf '%s\n' "$pushes" | grep -c .)" 1 || return 1
  # shellcheck disable=SC2016
  printf '%s\n' "$pushes" | grep -Fq 'GH_TOKEN=$MIRROR_TOKEN git push --atomic "$url" ' \
    && printf '%s\n' "$pushes" | grep -Fq '"$new:refs/heads/' \
    && printf '%s\n' "$pushes" | grep -Fq '"$new:refs/tags/$REF_NAME"'
}

t_mirror_yml_reads_the_mirror_default_branch_with_ls_remote_symref() {
  setup
  # shellcheck disable=SC2016
  mir_runs | grep -E 'git ls-remote' | grep -Fq -- '--symref' \
    && mir_runs | grep -E 'git ls-remote' | grep -Fq 'GH_TOKEN=$MIRROR_TOKEN git ls-remote'
}

t_mirror_yml_reads_the_profile_with_one_api_call_and_tsv() {
  setup
  req eq "$(mir_runs | grep -c 'gh api user')" 1 || return 1
  mir_runs | grep 'gh api user' | grep -Fq '@tsv'
}

# Honest limit: this checks the text of each line (a guard on the same line), not what the guard
# prints; the dry run of a failed setup-git checks the printed error.
t_mirror_yml_setup_git_and_fetch_lines_are_guarded() {
  setup
  local f
  req test -n "$(mir_runs | grep -E 'gh auth setup-git')" || return 1
  req test -n "$(mir_runs | grep -E 'git fetch')" || return 1
  f=$(mir_runs | grep -E 'gh auth setup-git|git fetch' | grep -Evc 'if !|\|\| ' || true)
  req eq "$f" 0
}

# prumo_step_line TAG: the line the dry run prints for the prumo step of check.yml (CHECK_WANT is the
# folder the step must get).
prumo_step_line() {
  printf '[dry] uses rolfsimoes/prumo/check@%s with dir=%s release=true tag=%s' \
    "$PRUMO_TAG" "$CHECK_WANT" "$1"
}

t_check_yml_dry_run_with_a_tree_runs_make_check_then_the_prumo_action_on_the_tree_folder() {
  dry_can_run || return 1
  check_dry 0.18.0 v0.18.0
  req eq "$RC" 0 && req grep -Fq 'make check' "$T/out" \
    && req grep -Fxq "$(prumo_step_line v0.18.0)" "$T/out" \
    && req test "$(grep -n 'make check' "$T/out" | head -n 1 | cut -d: -f1)" -lt \
      "$(grep -n 'uses rolfsimoes/prumo/check@' "$T/out" | head -n 1 | cut -d: -f1)" \
    && req eq "$CHECK_WANT" "$RT/check-tree"
}

# R15 is tested in prumo: here the tag goes to the action as it is, whatever the tree version.
t_check_yml_dry_run_passes_the_tag_to_the_prumo_action_as_it_is() {
  dry_can_run || return 1
  check_dry 0.18.0 v0.19.0
  req eq "$RC" 0 && req grep -Fxq "$(prumo_step_line v0.19.0)" "$T/out" || return 1
  check_dry 0.18.0 0.18.0
  req eq "$RC" 0 && req grep -Fxq "$(prumo_step_line 0.18.0)" "$T/out"
}

t_check_yml_dry_run_an_empty_tag_gives_the_prumo_action_an_empty_tag() {
  dry_can_run || return 1
  check_dry 9.9.9 ''
  req eq "$RC" 0 && req grep -Fq 'make check' "$T/out" \
    && req grep -Fxq "$(prumo_step_line '')" "$T/out"
}

t_check_yml_dry_run_a_checkout_without_a_tree_runs_the_prumo_action_on_the_work_tree() {
  dry_can_run || return 1
  check_dry 0.18.0 v0.18.0 checkout
  req eq "$RC" 0 && req grep -Fq 'make check' "$T/out" \
    && req grep -Fxq "$(prumo_step_line v0.18.0)" "$T/out" \
    && req eq "$CHECK_WANT" "$ORGW"
}

t_check_yml_dry_run_a_checkout_without_a_tree_and_an_empty_tag_gives_an_empty_tag() {
  dry_can_run || return 1
  check_dry 0.18.0 '' checkout
  req eq "$RC" 0 && req grep -Fq 'make check' "$T/out" \
    && req grep -Fxq "$(prumo_step_line '')" "$T/out"
}

# On a GitHub runner, the outer GITHUB_WORKSPACE and CHECK_DIR point to the real checkout. The dry
# run must use its own work tree, never the outer one: the prumo step gets the folder of the dry run.
t_check_yml_dry_run_the_prumo_step_never_gets_the_workspace_of_the_runner() {
  dry_can_run || return 1
  local outer
  outer=$(mktemp -d)
  printf '9.9.9\n' >"$outer/VERSION"
  GITHUB_WORKSPACE=$outer CHECK_DIR=$outer check_dry 0.18.0 v0.18.0 checkout
  if ! { req eq "$RC" 0 && req grep -Fxq "$(prumo_step_line v0.18.0)" "$T/out" \
    && ! grep -Fq "dir=$outer" "$T/out"; }; then
    rm -rf "$outer"
    return 1
  fi
  GITHUB_WORKSPACE=$outer CHECK_DIR=$outer check_dry 0.18.0 v0.18.0
  rm -rf "$outer"
  req eq "$RC" 0 && req grep -Fxq "$(prumo_step_line v0.18.0)" "$T/out"
}

t_check_yml_dry_run_when_make_check_fails_the_prumo_action_does_not_run() {
  dry_can_run || return 1
  MAKE_FAILS=1 check_dry 0.18.0 v0.18.0
  req test "$RC" -ne 0 && req grep -Fq 'make check' "$T/out" \
    && ! grep -Fq 'uses rolfsimoes/prumo/check@' "$T/out" || return 1
  MAKE_FAILS=1 check_dry 0.18.0 v0.18.0 checkout
  req test "$RC" -ne 0 && ! grep -Fq 'uses rolfsimoes/prumo/check@' "$T/out"
}

t_the_reference_names_every_file_the_mirror_leaves_out() {
  setup
  local w
  for w in AGENTS.md CLAUDE.md llms.txt sync-fork.yml upstream-pr.yml mirror.yml prumo.yml \
    .github/dependabot.yml .github/bot-flow.toml .prumo/; do
    sed -n '/never published/,/^A tag must/p' "$ROOT/docs/reference.md" | grep -Fq -- "\`$w\`" \
      || { echo "# not named: $w" >&2; return 1; }
  done
}

# The list of the left-out paths is in one place, the script, and the action calls it.
t_mirror_tree_action_calls_the_script_that_holds_the_left_out_list() {
  setup
  req test -f "$ACT_MT" || return 1
  # shellcheck disable=SC2016
  req grep -Fq '$GITHUB_ACTION_PATH/public-files.sh' <(run_blocks "$ACT_MT") || return 1
  ! grep -Fq 'AGENTS.md|CLAUDE.md|llms.txt' "$ACT_MT" || { echo "# the action holds the list" >&2; return 1; }
  ! grep -Eq '(sync-fork|upstream-pr|prumo|mirror-tree|mirror-push)/action' "$ACT_MT"
}

t_mirror_yml_tree_step_makes_the_files_a_git_work_tree_before_tar_with_no_commit() {
  setup
  local b ni na nt
  b=$(mir_runs)
  printf '%s\n' "$b" | grep -Eq 'git .*init' || return 1
  ni=$(printf '%s\n' "$b" | grep -En 'git .*init' | head -n 1 | cut -d: -f1)
  na=$(printf '%s\n' "$b" | grep -En 'git .*add .*-f' | head -n 1 | cut -d: -f1)
  nt=$(printf '%s\n' "$b" | grep -En 'tar .*-cf' | head -n 1 | cut -d: -f1)
  req test -n "$ni" && req test -n "$na" && req test -n "$nt" \
    && req test "$ni" -lt "$na" && req test "$na" -lt "$nt" || return 1
  ! printf '%s\n' "$b" | grep -Eq 'git .*commit( |$)'
}

t_mirror_yml_tree_job_uploads_the_tree_with_a_pinned_upload_artifact() {
  setup
  req yaml_py "$ACT_MT" 'import re
u = [s.get("uses", "") for s in d["runs"]["steps"]]
assert any(re.fullmatch(r"actions/upload-artifact@[0-9a-f]{40}", x) for x in u), u
names = [s["with"]["name"] for s in d["runs"]["steps"] if "upload-artifact" in s.get("uses", "")]
assert names == ["mirror-tree", "mirror-meta"], names'
}

t_mirror_yml_the_upload_artifact_steps_keep_the_files_one_day() {
  setup
  req yaml_py "$ACT_MT" 'n = 0
for s in d["runs"]["steps"]:
    if str(s.get("uses", "")).startswith("actions/upload-artifact@"):
        n += 1
        assert s["with"].get("retention-days") == 1, s
assert n == 2, n'
}

t_mirror_push_action_downloads_the_list_of_dropped_paths_that_mirror_tree_uploads() {
  setup
  acts_exist || return 1
  req yaml_py "$ACT_MP" 'import re
st = [s for s in d["runs"]["steps"] if str(s.get("uses", "")).startswith("actions/download-artifact@")]
assert len(st) == 1 and st[0]["with"]["name"] == "mirror-meta", st
assert re.fullmatch(r"actions/download-artifact@[0-9a-f]{40}", st[0]["uses"]), st'
}

# ----- mirror.yml v9, static -----

t_mirror_yml_creates_the_release_as_a_draft_with_title_repo_and_notes_file() {
  setup
  local l
  req grep -Fq -- '--draft' "$ACT_MP" || return 1
  l=$(mir_runs | grep -E 'gh release create' || true)
  req eq "$(printf '%s\n' "$l" | grep -c .)" 1 || return 1
  for w in '--repo' '--draft' '--title' '--notes-file'; do
    printf '%s\n' "$l" | grep -Fq -- "$w" || { echo "# missing $w" >&2; return 1; }
  done
}

t_mirror_yml_checks_for_an_existing_release_with_gh_release_view() {
  setup
  req test -n "$(mir_runs | grep -E 'gh release view')"
}

t_mirror_yml_every_gh_call_line_sets_gh_token_for_that_call() {
  setup
  local lines bad
  lines=$(mir_runs | grep -E '(^|[^A-Za-z_-])gh (api|auth|release)' || true)
  req test -n "$lines" || return 1
  printf '%s\n' "$lines" | grep -Eq 'gh release create' || return 1
  printf '%s\n' "$lines" | grep -Eq 'gh release view' || return 1
  # shellcheck disable=SC2016
  bad=$(printf '%s\n' "$lines" | grep -Evc 'GH_TOKEN=\$(MIRROR|REPO)_TOKEN gh (api|auth|release)' || true)
  req eq "$bad" 0
}

t_mirror_yml_release_notes_come_from_the_first_parent_log() {
  setup
  mir_runs | grep -F 'git log' | grep -Fq -- '--first-parent' \
    && mir_runs | grep -F 'git log' | grep -Fq -- '--format=%s' \
    && mir_runs | grep -Fq 'First release.'
}

t_check_repo_a_conforming_repo_passes_with_no_output() {
  setup
  repo_sample || return 1
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

# agents_text: what a conforming root AGENTS.md holds.
agents_text() {
  printf '# Agent rules\n\n'
  if [ -f "$ROOT/templates/agents-section.md" ]; then cat "$ROOT/templates/agents-section.md"
  else printf '<!-- bot-flow -->\nthe template is missing\n<!-- /bot-flow -->\n'; fi
}

t_check_repo_a_missing_root_agents_md_fails_naming_the_section() {
  setup
  repo_sample || return 1
  rm "$R/AGENTS.md"
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(cat "$T/out")" 'differs from bot-flow: AGENTS.md section'
}

t_check_repo_an_agents_md_with_no_section_fails_naming_the_section() {
  setup
  repo_sample || return 1
  echo '# Agent rules' >"$R/AGENTS.md"
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(cat "$T/out")" 'differs from bot-flow: AGENTS.md section'
}

t_check_repo_a_section_that_differs_from_the_template_fails_naming_the_section() {
  setup
  repo_sample || return 1
  printf '# Agent rules\n\n<!-- bot-flow -->\nold words\n<!-- /bot-flow -->\n' >"$R/AGENTS.md"
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(cat "$T/out")" 'differs from bot-flow: AGENTS.md section'
}

t_check_repo_a_section_with_no_end_marker_fails_naming_the_section() {
  setup
  repo_sample || return 1
  printf '# Agent rules\n\n<!-- bot-flow -->\nhalf\n' >"$R/AGENTS.md"
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(cat "$T/out")" 'differs from bot-flow: AGENTS.md section'
}

t_check_repo_text_around_the_section_is_free() {
  setup
  repo_sample || return 1
  { printf 'intro text\n\n'; agents_text; printf '\nmore text\n'; } >"$R/AGENTS.md"
  repo_track
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

# The three sections that a project may hold: the template, and the files of tests/earlier.
EARLIER=$ROOT/tests/earlier
t_check_repo_the_section_of_0_24_0_passes_with_no_output() {
  setup
  repo_sample || return 1
  req test -f "$EARLIER/agents-section-0.24.0.md" || return 1
  { printf '# Agent rules\n\n'; cat "$EARLIER/agents-section-0.24.0.md"; } >"$R/AGENTS.md"
  repo_track
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

t_check_repo_the_section_of_the_pace_passes_with_no_output() {
  setup
  repo_sample || return 1
  req test -f "$EARLIER/agents-section-pace.md" || return 1
  { printf 'intro\n\n'; cat "$EARLIER/agents-section-pace.md"; printf '\nmore text\n'; } >"$R/AGENTS.md"
  repo_track
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

t_check_repo_a_fourth_section_fails_naming_the_section() {
  setup
  repo_sample || return 1
  { printf '# Agent rules\n\n'; sed 's/Work on/Work in/' "$EARLIER/agents-section-pace.md"; } >"$R/AGENTS.md"
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(cat "$T/out")" 'differs from bot-flow: AGENTS.md section'
}

t_the_earlier_sections_have_the_markers_and_the_template_is_a_new_one() {
  setup
  local f
  for f in "$EARLIER"/agents-section-*.md; do
    req eq "$(sed -n 1p "$f")" '<!-- bot-flow -->' && req eq "$(tail -n 1 "$f")" '<!-- /bot-flow -->' || return 1
    ! cmp -s "$f" "$ROOT/templates/agents-section.md" || { echo "# the template is $f" >&2; return 1; }
  done
  req eq "$(find "$EARLIER" -name 'agents-section-*.md' | wc -l | tr -d ' ')" 2
}

# The text of the section, word for word.
t_agents_section_template_is_the_text_of_the_flow() {
  setup
  cat >"$T/want" <<'EOF'
<!-- bot-flow -->
## How a change gets in

- Work and push on `dev` of the fork, at any time. It opens no pull request: never open one by hand.
- Never push to the project in the organization, nor to the main branch of the fork.
- When the work is finished, and another agent or person, who did not write it, has read the last commit and found nothing that must be fixed, run `gh bot-flow ready COMMIT`. The pull request that waits for the owner takes the new work.
- For an urgent fix of published work that loses data, exposes a secret or gives a wrong result, start a branch `hotfix/NAME` of the fork from the main branch of the project, with only the fix, and run `gh bot-flow ready hotfix/NAME`.
- A release is made when the owner asks for it. Before you give the tag command, run `gh bot-flow release vX.Y.Z`.
- The owner of the project reviews and squashes. Then take the updated `dev` before new work.
- More: https://github.com/rolfsimoes/gh-bot-flow/blob/main/docs/setup.md
<!-- /bot-flow -->
EOF
  req cmp -s "$ROOT/templates/agents-section.md" "$T/want"
}

t_agents_section_template_has_the_markers_a_heading_and_items_and_no_version() {
  setup
  local f=$ROOT/templates/agents-section.md
  req test -f "$f" || return 1
  req eq "$(sed -n 1p "$f")" '<!-- bot-flow -->' \
    && req eq "$(tail -n 1 "$f")" '<!-- /bot-flow -->' \
    && req eq "$(grep -c 'bot-flow -->' "$f")" 2 \
    && req grep -Fxq '## How a change gets in' "$f" \
    && req test "$(grep -c '^- ' "$f")" -ge 2 \
    && ! grep -Eq '[0-9]+\.[0-9]+\.[0-9]+|v[0-9]' "$f"
}

t_check_repo_a_workflow_copy_that_differs_fails_naming_it() {
  setup
  repo_sample || return 1
  echo 'x-local: change' >>"$R/.github/workflows/mirror.yml"
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(wc -l <"$T/out" | tr -d ' ')" 1 && req grep -Fq 'mirror.yml' "$T/out"
}

t_check_repo_a_missing_workflow_copy_fails_naming_it() {
  setup
  repo_sample || return 1
  rm "$R/.github/workflows/sync-fork.yml"
  check_repo "$R"
  req eq "$RC" 1 && req grep -Fq 'sync-fork.yml' "$T/out"
}

t_check_repo_a_missing_check_yml_fails_naming_it() {
  setup
  repo_sample || return 1
  rm "$R/.github/workflows/check.yml"
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(wc -l <"$T/out" | tr -d ' ')" 1 && req grep -Fq 'check.yml' "$T/out"
}

t_check_repo_a_missing_dependabot_yml_fails_naming_it() {
  setup
  repo_sample || return 1
  rm "$R/.github/dependabot.yml"
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(wc -l <"$T/out" | tr -d ' ')" 1 && req grep -Fq 'dependabot.yml' "$T/out"
}

t_check_repo_a_dependabot_yml_that_differs_from_the_template_fails_naming_it() {
  setup
  repo_sample || return 1
  echo '# local change' >>"$R/.github/dependabot.yml"
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(wc -l <"$T/out" | tr -d ' ')" 1 && req grep -Fq 'dependabot.yml' "$T/out"
}

t_check_repo_callers_at_a_newer_bot_flow_tag_pass_with_no_output() {
  setup
  repo_sample || return 1
  repo_tag 0.19.3
  req grep -Fq 'rolfsimoes/gh-bot-flow/sync-fork@v0.19.3' "$R/.github/workflows/sync-fork.yml" || return 1
  req eq "$(grep -c 'rolfsimoes/gh-bot-flow/.*@v0.19.3' "$R/.github/workflows/mirror.yml")" 2 || return 1
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

t_check_repo_a_later_release_passes_when_the_callers_are_at_a_newer_tag_than_the_templates() {
  setup
  repo_sample || return 1
  repo_first_line '# bot-flow'
  repo_tag 0.18.1
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

t_check_repo_callers_at_an_older_tag_than_the_templates_pass() {
  setup
  repo_sample || return 1
  repo_first_line '# bot-flow'
  repo_tag 0.17.0
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

t_check_repo_a_first_line_other_than_bot_flow_in_a_caller_differs() {
  setup
  repo_sample || return 1
  repo_first_line '# bot-flow'
  sed -i '1s/.*/# bot-flow v0.18.0/' "$R/.github/workflows/mirror.yml"
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(wc -l <"$T/out" | tr -d ' ')" 1 \
    && req grep -Fq 'differs from bot-flow: .github/workflows/mirror.yml' "$T/out"
}

t_check_repo_callers_that_use_two_different_tags_fail_with_one_mixed_tags_line() {
  setup
  repo_sample || return 1
  repo_tag 99.0.0 prumo.yml
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(wc -l <"$T/out" | tr -d ' ')" 1 && req grep -Fq 'mixed bot-flow tags' "$T/out"
}

t_check_repo_two_tags_inside_one_caller_fail_with_one_mixed_tags_line() {
  setup
  repo_sample || return 1
  sed -i -E "s#(rolfsimoes/gh-bot-flow/mirror-push)@v[0-9.]+#\1@v99.0.0#" "$R/.github/workflows/mirror.yml"
  req grep -Fq 'rolfsimoes/gh-bot-flow/mirror-push@v99.0.0' "$R/.github/workflows/mirror.yml" || return 1
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(wc -l <"$T/out" | tr -d ' ')" 1 && req grep -Fq 'mixed bot-flow tags' "$T/out"
}

t_check_repo_a_caller_that_calls_another_action_path_differs_whatever_the_tag() {
  setup
  repo_sample || return 1
  sed -i -E "s#rolfsimoes/gh-bot-flow/prumo@#rolfsimoes/gh-bot-flow/sync-fork@#" "$R/.github/workflows/prumo.yml"
  repo_tag 0.19.3
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(wc -l <"$T/out" | tr -d ' ')" 1 \
    && req grep -Fq 'differs from bot-flow: .github/workflows/prumo.yml' "$T/out"
}

t_check_repo_a_caller_with_a_changed_step_differs_even_at_a_newer_tag() {
  setup
  repo_sample || return 1
  repo_tag 0.19.3
  echo 'x-local: change' >>"$R/.github/workflows/sync-fork.yml"
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(wc -l <"$T/out" | tr -d ' ')" 1 \
    && req grep -Fq 'differs from bot-flow: .github/workflows/sync-fork.yml' "$T/out"
}

# upstream-pr.yml is no longer a caller of the templates: it may be there or not, and is not compared.
# pr_caller: the old caller, at the tag of an earlier release.
pr_caller() {
  printf '%s\n' '# bot-flow' 'name: Upstream pull request' 'jobs:' '  pr:' '    steps:' \
    '      - uses: rolfsimoes/gh-bot-flow/upstream-pr@v0.1.0' >"$R/.github/workflows/upstream-pr.yml"
  repo_track
}

t_check_repo_without_upstream_pr_yml_passes_with_no_output() {
  setup
  repo_sample || return 1
  req test ! -e "$R/.github/workflows/upstream-pr.yml" || return 1
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

t_check_repo_with_the_old_upstream_pr_yml_passes_with_no_output() {
  setup
  repo_sample || return 1
  pr_caller
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

t_check_repo_a_changed_upstream_pr_yml_passes_with_no_output() {
  setup
  repo_sample || return 1
  pr_caller
  echo 'x-local: change' >>"$R/.github/workflows/upstream-pr.yml"
  sed -i '1s/.*/# a first line of its own/' "$R/.github/workflows/upstream-pr.yml"
  repo_track
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

# Its tag is not read: a project that moves its callers to a new tag may keep it for a while.
t_check_repo_the_tag_of_upstream_pr_yml_does_not_count_as_a_mixed_tag() {
  setup
  repo_sample || return 1
  repo_tag 0.30.0
  pr_caller
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

# .github/bot-flow.toml holds the settings of the project: it is free.
t_check_repo_a_bot_flow_toml_is_free() {
  setup
  repo_sample || return 1
  printf 'hours_between_pull_requests = 12\nwhatever = "x"\n' >"$R/.github/bot-flow.toml"
  repo_track
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

# The dependabot.yml of the version before the cooldown is accepted too.
t_check_repo_the_earlier_dependabot_yml_passes_with_no_output() {
  setup
  repo_sample || return 1
  req test -f "$EARLIER/dependabot.yml" || return 1
  cp "$EARLIER/dependabot.yml" "$R/.github/dependabot.yml"
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

t_check_repo_a_changed_earlier_dependabot_yml_fails_naming_it() {
  setup
  repo_sample || return 1
  { cat "$EARLIER/dependabot.yml"; echo '# local change'; } >"$R/.github/dependabot.yml"
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(cat "$T/out")" 'differs from bot-flow: .github/dependabot.yml'
}

t_the_template_of_dependabot_yml_is_a_new_one() {
  setup
  req test -f "$EARLIER/dependabot.yml" || return 1
  ! cmp -s "$EARLIER/dependabot.yml" "$TDEP" || { echo "# the template is the earlier file" >&2; return 1; }
}

t_check_repo_a_dependabot_yml_with_the_old_exclusions_differs_from_the_template() {
  setup
  repo_sample || return 1
  printf '    exclude-paths:\n      - .github/workflows/prumo.yml\n' >>"$R/.github/dependabot.yml"
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(wc -l <"$T/out" | tr -d ' ')" 1 \
    && req grep -Fq 'differs from bot-flow: .github/dependabot.yml' "$T/out"
}

t_check_repo_an_agents_file_in_a_sub_folder_fails_naming_it() {
  setup
  repo_sample || return 1
  mkdir -p "$R/docs/deep"
  echo x >"$R/docs/deep/AGENTS.md"
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req grep -Fq 'docs/deep/AGENTS.md' "$T/out"
}

t_check_repo_a_claude_file_in_a_sub_folder_fails_naming_it() {
  setup
  repo_sample || return 1
  mkdir -p "$R/docs"
  echo x >"$R/docs/CLAUDE.md"
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req grep -Fq 'docs/CLAUDE.md' "$T/out"
}

t_check_repo_an_llms_file_in_a_sub_folder_fails_naming_it() {
  setup
  repo_sample || return 1
  mkdir -p "$R/pkg"
  echo x >"$R/pkg/llms.txt"
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req grep -Fq 'pkg/llms.txt' "$T/out"
}

t_check_repo_prints_one_line_per_problem() {
  setup
  repo_sample || return 1
  rm "$R/.github/workflows/check.yml"
  echo 'x-local: change' >>"$R/.github/workflows/sync-fork.yml"
  mkdir -p "$R/a"
  echo x >"$R/a/llms.txt"
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(wc -l <"$T/out" | tr -d ' ')" 3
}

t_check_repo_skips_node_modules_and_dot_git() {
  setup
  repo_sample || return 1
  mkdir -p "$R/node_modules/pkg" "$R/.git/info" "$R/web/node_modules/x"
  echo x >"$R/node_modules/pkg/AGENTS.md"
  echo x >"$R/web/node_modules/x/CLAUDE.md"
  echo x >"$R/.git/info/llms.txt"
  repo_track
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

t_check_repo_agent_files_at_the_root_are_allowed() {
  setup
  repo_sample || return 1
  echo b >"$R/CLAUDE.md"
  echo c >"$R/llms.txt"
  repo_track
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out" || return 1
  check_repo "$R/"
  req eq "$RC" 0 && req test ! -s "$T/out" || return 1
  cd "$R" && check_repo .
  req eq "$RC" 0 && req test ! -s "$T/out"
}

t_check_repo_agent_files_at_the_root_do_not_hide_those_in_a_sub_folder() {
  setup
  repo_sample || return 1
  echo b >"$R/CLAUDE.md"
  echo c >"$R/llms.txt"
  echo d >"$R/src/CLAUDE.md"
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(wc -l <"$T/out" | tr -d ' ')" 1 && req grep -Fq 'src/CLAUDE.md' "$T/out"
}

t_check_repo_untracked_and_ignored_files_are_not_checked() {
  setup
  repo_sample || return 1
  mkdir -p "$R/.worktrees/w" "$R/.venv/lib"
  echo x >"$R/.worktrees/w/AGENTS.md"
  echo x >"$R/.venv/lib/llms.txt"
  echo '.venv/' >"$R/.gitignore"
  git -C "$R" add .gitignore
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out" || return 1
  echo x >"$R/src/AGENTS.md"
  git -C "$R" add src/AGENTS.md
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(wc -l <"$T/out" | tr -d ' ')" 1 && req grep -Fq 'src/AGENTS.md' "$T/out"
}

t_check_repo_a_directory_that_is_not_a_git_repo_exits_2_saying_so() {
  setup
  repo_sample || return 1
  rm -rf "$R/.git"
  check_repo "$R"
  req eq "$RC" 2 && req grep -Fq 'not a git repository' "$T/out"
}

t_check_repo_a_failing_git_ls_files_exits_2() {
  setup
  repo_sample || return 1
  mkdir -p "$R/src"
  echo x >"$R/src/AGENTS.md"
  repo_track
  # As root, chmod does not block reading: the check then passes trivially.
  if [ "$(id -u)" = 0 ]; then return 0; fi
  chmod 000 "$R/.git/index"
  check_repo "$R"
  chmod 644 "$R/.git/index"
  req eq "$RC" 2
}

t_check_repo_a_directory_name_starting_with_a_dash_works() {
  setup
  repo_sample || return 1
  mv "$R" "$T/-x"
  R=$T/-x
  mkdir -p "$R/docs"
  echo x >"$R/docs/CLAUDE.md"
  repo_track
  cd "$T" && check_repo -x
  req eq "$RC" 1 && req eq "$(wc -l <"$T/out" | tr -d ' ')" 1 && req grep -Fq 'docs/CLAUDE.md' "$T/out"
}

t_check_repo_a_relative_directory_ignores_cdpath() {
  setup
  repo_sample || return 1
  mkdir -p "$T/cwd" "$T/other/proj"
  mv "$R" "$T/cwd/proj"
  R=$T/cwd/proj
  echo x >"$R/CLAUDE.md"
  mkdir -p "$R/docs"
  echo x >"$R/docs/AGENTS.md"
  repo_track
  cd "$T/cwd" && CDPATH=$T/other check_repo proj
  req eq "$RC" 1 && req eq "$(wc -l <"$T/out" | tr -d ' ')" 1 && req grep -Fq 'docs/AGENTS.md' "$T/out"
}

t_check_repo_without_a_directory_or_with_two_is_a_usage_error() {
  setup
  repo_sample || return 1
  check_repo
  req eq "$RC" 2 || return 1
  check_repo "$R" "$R"
  req eq "$RC" 2 || return 1
  check_repo "$T/no-such-dir"
  req eq "$RC" 2
}

t_prumo_yml_step_without_a_prumo_folder_prints_a_notice_and_succeeds() {
  setup
  req test -f "$ACT_PF" || return 1
  prumo_run r1 ':'
  req eq "$RC" 0 && req grep -Fq 'no .prumo: not a prumo repo' "$T/out"
}

t_prumo_yml_step_with_a_prumo_folder_and_no_check_fails_with_an_error_line() {
  setup
  req test -f "$ACT_PF" || return 1
  prumo_run r2 'mkdir .prumo'
  req eq "$RC" 1 && req grep -Fq '::error::' "$T/out"
}

t_prumo_yml_step_with_a_check_that_is_not_executable_fails() {
  setup
  req test -f "$ACT_PF" || return 1
  prumo_run r3 'mkdir .prumo && printf "#!/bin/sh\nexit 0\n" >.prumo/check && chmod -x .prumo/check'
  req eq "$RC" 1 && req grep -Fq '::error::' "$T/out"
}

t_prumo_yml_step_runs_the_check_and_passes_when_it_exits_0() {
  setup
  req test -f "$ACT_PF" || return 1
  prumo_run r4 'mkdir .prumo && printf "#!/bin/sh\necho ran-check\nexit 0\n" >.prumo/check && chmod +x .prumo/check'
  req eq "$RC" 0 && req grep -Fq 'ran-check' "$T/out"
}

t_prumo_yml_step_fails_when_the_check_exits_3() {
  setup
  req test -f "$ACT_PF" || return 1
  prumo_run r5 'mkdir .prumo && printf "#!/bin/sh\nexit 3\n" >.prumo/check && chmod +x .prumo/check'
  req test "$RC" -ne 0
}

t_prumo_yml_the_checkout_fetches_the_full_history_and_tags() {
  setup
  req test -f "$ACT_PF" || return 1
  need_pyyaml || return 1
  req python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
st = [s for s in d["runs"]["steps"] if str(s.get("uses", "")).startswith("actions/checkout@")]
assert len(st) == 1, st
assert st[0]["with"].get("fetch-depth") == 0, st[0]' "$ACT_PF"
}

# The caller computes the base sha (see its test) and hands it in; the action only passes it on.
t_prumo_yml_the_check_step_gets_prumo_base_sha_from_an_input() {
  setup
  req test -f "$ACT_PF" || return 1
  need_pyyaml || return 1
  req python3 -I -c 'import re, sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
st = [s for s in d["runs"]["steps"] if ".prumo/check" in str(s.get("name", ""))]
assert len(st) == 1, st
e = st[0].get("env") or {}
v = str(e.get("PRUMO_BASE_SHA", ""))
assert re.fullmatch(r"\x24\{\{ inputs\.[\w-]+ \}\}", v), v
assert "\x24{{" not in st[0]["run"], st[0]["run"]' "$ACT_PF"
}

t_prumo_yml_no_expression_in_any_run_block() {
  setup
  req test -f "$ACT_PF" || return 1
  run_blocks "$ACT_PF" >"$T/step.sh"
  # shellcheck disable=SC2016
  ! grep -Fq '${{' "$T/step.sh" || { echo "# expression in run:" >&2; return 1; }
}

# ---------- prumo.yml v14: Node for a JavaScript repo ----------

t_prumo_yml_has_a_language_step_with_id_language_that_reads_prumo_toml() {
  setup
  req test -f "$ACT_PF" || return 1
  need_pyyaml || return 1
  req step_script language >"$T/lang.sh" && req grep -Fq '.prumo/prumo.toml' "$T/lang.sh" \
    && req grep -Fq 'GITHUB_OUTPUT' "$T/lang.sh"
}

t_prumo_yml_sets_up_node_pinned_by_sha_with_lts_only_for_javascript() {
  setup
  req test -f "$ACT_PF" || return 1
  need_pyyaml || return 1
  req grep -Eq 'uses:[[:space:]]*actions/setup-node@[0-9a-f]{40} # v[0-9]+\.[0-9]+\.[0-9]+' "$ACT_PF" \
    || return 1
  req python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
st = [s for s in d["runs"]["steps"] if str(s.get("uses", "")).startswith("actions/setup-node@")]
assert len(st) == 1, st
s = st[0]
assert s["with"]["node-version"] == "lts/*", s
c = str(s.get("if", ""))
assert "steps.language.outputs.language == \x27javascript\x27" in c, c' "$ACT_PF"
}

t_prumo_yml_step_order_is_checkout_python_language_node_check() {
  setup
  req test -f "$ACT_PF" || return 1
  need_pyyaml || return 1
  req python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
st = d["runs"]["steps"]
def at(f):
    r = [i for i, s in enumerate(st) if f(s)]
    assert len(r) == 1, r
    return r[0]
order = [
    at(lambda s: str(s.get("uses", "")).startswith("actions/checkout@")),
    at(lambda s: str(s.get("uses", "")).startswith("actions/setup-python@")),
    at(lambda s: s.get("id") == "language"),
    at(lambda s: str(s.get("uses", "")).startswith("actions/setup-node@")),
    at(lambda s: ".prumo/check" in str(s.get("name", ""))),
]
assert order == sorted(order), order' "$ACT_PF"
}

t_prumo_yml_language_step_gives_javascript_for_a_javascript_repo() {
  setup
  req test -f "$ACT_PF" || return 1
  lang_run l1 'mkdir .prumo && printf "name = \"x\"\nlanguage = \"javascript\"\n" >.prumo/prumo.toml'
  req eq "$RC" 0 && req eq "$LANG_OUT" javascript
}

t_prumo_yml_language_step_reads_a_value_without_spaces_around_the_equal_sign() {
  setup
  req test -f "$ACT_PF" || return 1
  lang_run l2 'mkdir .prumo && printf "language=\"javascript\"\n" >.prumo/prumo.toml'
  req eq "$RC" 0 && req eq "$LANG_OUT" javascript
}

t_prumo_yml_language_step_gives_python_for_a_python_repo() {
  setup
  req test -f "$ACT_PF" || return 1
  lang_run l3 'mkdir .prumo && printf "language = \"python\"\n" >.prumo/prumo.toml'
  req eq "$RC" 0 && req eq "$LANG_OUT" python
}

t_prumo_yml_language_step_gives_bash_for_a_bash_repo() {
  setup
  req test -f "$ACT_PF" || return 1
  lang_run l4 'mkdir .prumo && printf "language = \"bash\"\n" >.prumo/prumo.toml'
  req eq "$RC" 0 && req eq "$LANG_OUT" bash
}

t_prumo_yml_language_step_gives_nothing_when_prumo_toml_has_no_language() {
  setup
  req test -f "$ACT_PF" || return 1
  lang_run l5 'mkdir .prumo && printf "name = \"x\"\n" >.prumo/prumo.toml'
  req eq "$RC" 0 && req eq "$LANG_OUT" ""
}

t_prumo_yml_language_step_gives_nothing_without_a_prumo_folder() {
  setup
  req test -f "$ACT_PF" || return 1
  lang_run l6 ':'
  req eq "$RC" 0 && req eq "$LANG_OUT" ""
}

t_prumo_yml_language_step_never_gives_javascript_for_an_unknown_language() {
  setup
  req test -f "$ACT_PF" || return 1
  lang_run l7 'mkdir .prumo && printf "language = \"cobol\"\n" >.prumo/prumo.toml'
  req eq "$RC" 0 && req test "$LANG_OUT" != javascript
}

t_prumo_yml_language_step_with_a_prumo_folder_and_no_toml_succeeds_with_no_language() {
  setup
  req test -f "$ACT_PF" || return 1
  lang_run l8 'mkdir .prumo'
  req eq "$RC" 0 && req eq "$LANG_OUT" ""
}

# ---------- prumo.yml v16: R for an R repo ----------

t_prumo_yml_sets_up_r_and_its_dependencies_pinned_by_sha_only_for_r() {
  setup
  req test -f "$ACT_PF" || return 1
  need_pyyaml || return 1
  req python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
steps = d["runs"]["steps"]
import re
raw = open(sys.argv[1]).read()
def pick(name):
    return [s for s in steps if str(s.get("uses", "")).startswith("r-lib/actions/" + name + "@")]
a = pick("setup-r")
b = pick("setup-r-dependencies")
assert len(a) == 1 and len(b) == 1, (a, b)
shas = set()
for name in ("setup-r", "setup-r-dependencies"):
    m = re.findall(r"uses:[ \t]*r-lib/actions/" + name + r"@([0-9a-f]{40}) # v[0-9]+\.[0-9]+\.[0-9]+[ \t]*$", raw, re.M)
    assert len(m) == 1, (name, m)
    shas.add(m[0])
assert len(shas) == 1, shas
w = b[0].get("with") or {}
assert str(w.get("needs")) == "check", w
assert str(w.get("extra-packages")) == "any::lintr, any::pkgload", w
assert w.get("cache") is False, w
want = "\x24{{ steps.language.outputs.language == \x27r\x27 }}"
for s in (a[0], b[0]):
    c = str(s.get("if", "")).strip()
    assert c == want, c' "$ACT_PF"
}

t_prumo_yml_step_order_for_r_is_language_setup_r_dependencies_check_and_no_node_for_r() {
  setup
  req test -f "$ACT_PF" || return 1
  need_pyyaml || return 1
  req python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
st = d["runs"]["steps"]
def at(f):
    r = [i for i, s in enumerate(st) if f(s)]
    assert len(r) == 1, r
    return r[0]
order = [
    at(lambda s: s.get("id") == "language"),
    at(lambda s: str(s.get("uses", "")).startswith("r-lib/actions/setup-r@")),
    at(lambda s: str(s.get("uses", "")).startswith("r-lib/actions/setup-r-dependencies@")),
    at(lambda s: ".prumo/check" in str(s.get("name", ""))),
]
assert order == sorted(order), order
node = [s for s in st if str(s.get("uses", "")).startswith("actions/setup-node@")]
assert len(node) == 1 and "\x27r\x27" not in str(node[0].get("if", "")), node' "$ACT_PF"
}

t_prumo_yml_language_step_gives_r_for_an_r_repo() {
  setup
  req test -f "$ACT_PF" || return 1
  lang_run l9 'mkdir .prumo && printf "language = \"r\"\n" >.prumo/prumo.toml'
  req eq "$RC" 0 && req eq "$LANG_OUT" r
}

t_prumo_yml_language_step_never_gives_r_for_python_bash_or_javascript() {
  setup
  req test -f "$ACT_PF" || return 1
  local n=0 l
  for l in python bash javascript; do
    n=$((n + 1))
    lang_run "lr$n" "mkdir .prumo && printf 'language = \"$l\"\\n' >.prumo/prumo.toml"
    req eq "$RC" 0 && req eq "$LANG_OUT" "$l" || return 1
  done
}

t_check_repo_a_missing_prumo_yml_fails_naming_it() {
  setup
  repo_sample || return 1
  rm "$R/.github/workflows/prumo.yml"
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(wc -l <"$T/out" | tr -d ' ')" 1 && req grep -Fq 'prumo.yml' "$T/out"
}

t_check_repo_a_prumo_yml_that_differs_fails_naming_it() {
  setup
  repo_sample || return 1
  echo 'x-local: change' >>"$R/.github/workflows/prumo.yml"
  check_repo "$R"
  req eq "$RC" 1 && req grep -Fq 'prumo.yml' "$T/out"
}

t_check_repo_a_prumo_yml_with_the_old_push_trigger_differs_from_the_template() {
  setup
  repo_sample || return 1
  local f=$R/.github/workflows/prumo.yml
  # the on: block of 0.22.0: pull_request and a push to main; every other line stays
  awk '/^on:/ { on = 1 } on && /^[a-z]/ && !/^on:/ { on = 0 }
    on && (/^  push:/ || /^    branches:/) { next }
    { print } on && /^  pull_request:$/ { print "  push:"; print "    branches: [main]" }' \
    "$f" >"$f.tmp" && mv "$f.tmp" "$f"
  req eq "$(diff "$TWFDIR/prumo.yml" "$f" | grep -c '^[<>]')" 2 \
    && req eq "$(diff "$TWFDIR/prumo.yml" "$f" | grep '^>' | tr '\n' '|')" '>   push:|>     branches: [main]|' \
    || return 1
  check_repo "$R"
  req eq "$RC" 1 && req grep -Fq 'differs from bot-flow: .github/workflows/prumo.yml' "$T/out"
}

# ---------- prumo.yml with a .prumo.toml (the new model) ----------

# shellcheck disable=SC2016
NO_RULE_LINE='no prumo rule in the release: .github/workflows/check.yml must call rolfsimoes/prumo/check@vX.Y.Z, with release: true and tag: ${{ inputs.tag }}'
OLD_CALLER_LINE='old prumo caller: .github/workflows/prumo.yml must call rolfsimoes/prumo/check@vX.Y.Z'

t_check_repo_the_old_model_with_the_new_caller_still_differs_from_bot_flow() {
  setup
  repo_sample || return 1
  repo_new_model
  rm "$R/.prumo.toml"
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(cat "$T/out")" 'differs from bot-flow: .github/workflows/prumo.yml'
}

t_check_repo_the_new_model_with_a_prumo_caller_passes_with_no_output() {
  setup
  repo_sample || return 1
  repo_new_model
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

t_check_repo_the_new_model_passes_with_another_prumo_version() {
  setup
  repo_sample || return 1
  repo_new_model v0.99.1
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

t_check_repo_the_new_model_passes_with_a_comment_after_the_tag() {
  setup
  repo_sample || return 1
  repo_new_model v0.12.0 ' # v0.12.0'
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

t_check_repo_the_new_model_does_not_need_the_caller_to_equal_the_template() {
  setup
  repo_sample || return 1
  repo_new_model
  printf '\n# prumo owns this file\n' >>"$R/.github/workflows/prumo.yml"
  repo_track
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

t_check_repo_the_new_model_with_the_old_bot_flow_caller_fails_with_one_line() {
  setup
  repo_sample || return 1
  repo_new_model
  cp "$TWFDIR/prumo.yml" "$R/.github/workflows/prumo.yml"
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(cat "$T/out")" "$OLD_CALLER_LINE"
}

t_check_repo_the_new_model_with_a_caller_of_both_actions_fails_with_one_line() {
  setup
  repo_sample || return 1
  repo_new_model
  cat >>"$R/.github/workflows/prumo.yml" <<'EOF'
      - name: Old
        uses: rolfsimoes/gh-bot-flow/prumo@v0.25.2
EOF
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(cat "$T/out")" "$OLD_CALLER_LINE"
}

t_check_repo_the_new_model_with_only_a_comment_that_names_the_action_fails_with_one_line() {
  setup
  repo_sample || return 1
  repo_new_model
  sed -i 's#^\( *\)uses: rolfsimoes/prumo/check@#\1\# uses: rolfsimoes/prumo/check@#' \
    "$R/.github/workflows/prumo.yml"
  req grep -Fq '# uses: rolfsimoes/prumo/check@v0.12.0' "$R/.github/workflows/prumo.yml" || return 1
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(cat "$T/out")" "$OLD_CALLER_LINE"
}

t_check_repo_the_new_model_with_a_comment_and_the_old_call_fails_with_one_line() {
  setup
  repo_sample || return 1
  repo_new_model
  cp "$TWFDIR/prumo.yml" "$R/.github/workflows/prumo.yml"
  sed -i '1s/.*/# call rolfsimoes\/prumo\/check@v0.12.0 instead/' "$R/.github/workflows/prumo.yml"
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(cat "$T/out")" "$OLD_CALLER_LINE"
}

t_check_repo_the_new_model_with_a_missing_prumo_yml_says_missing() {
  setup
  repo_sample || return 1
  repo_new_model
  rm "$R/.github/workflows/prumo.yml"
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(cat "$T/out")" 'missing: .github/workflows/prumo.yml'
}

t_check_repo_the_new_model_with_a_tag_that_is_not_a_release_fails_with_one_line() {
  local tag
  for tag in v0.12.0-rc1 v0.12.0.1 v0.12.0x v0 main; do
    setup
    repo_sample || return 1
    repo_new_model "$tag"
    check_repo "$R"
    req eq "$RC" 1 && req eq "$(cat "$T/out")" "$OLD_CALLER_LINE" || return 1
  done
}

t_check_repo_the_new_model_passes_with_a_quoted_call() {
  setup
  repo_sample || return 1
  repo_new_model
  sed -i 's#uses: \(rolfsimoes/prumo/check@v0.12.0\)#uses: "\1"#' "$R/.github/workflows/prumo.yml"
  req grep -Fq '"rolfsimoes/prumo/check@v0.12.0"' "$R/.github/workflows/prumo.yml" || return 1
  repo_track
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

# The release check of the old model ran the copies of the rules. Without them it would be green with
# no rule checked.
t_check_repo_the_new_model_with_a_check_yml_that_does_not_call_prumo_fails_with_one_line() {
  setup
  repo_sample || return 1
  repo_new_model
  printf 'name: Check\n# uses: rolfsimoes/prumo/check@v0.12.0\n' >"$R/.github/workflows/check.yml"
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(cat "$T/out")" \
    "$NO_RULE_LINE"
}

# Without the release scope or the tag, the release would not compare the tag with the version.
t_check_repo_the_new_model_needs_the_release_scope_and_the_tag_in_check_yml() {
  local edit f=.github/workflows/check.yml
  for edit in '/release: true/d' '/tag: /d' 's/release: true/release: false/' 's/tag: .*/tag:/' \
    's/\( *\)release: true/\1# release: true/' 's/\( *\)tag: /\1# tag: /' 's/inputs.tag/inputs.tree/'; do
    setup
    repo_sample || return 1
    repo_new_model
    sed -i "$edit" "$R/$f"
    repo_track
    check_repo "$R"
    if ! { req eq "$RC" 1 && req eq "$(cat "$T/out")" "$NO_RULE_LINE"; }; then
      echo "# $edit" >&2
      return 1
    fi
  done
}

# The two keys must be in the step that calls prumo, not in another one.
t_check_repo_the_new_model_does_not_take_the_release_and_the_tag_of_another_step() {
  setup
  repo_sample || return 1
  repo_new_model
  # shellcheck disable=SC2016
  printf '%s\n' 'jobs:' '  check:' '    steps:' '      - uses: rolfsimoes/prumo/check@v0.12.0' \
    '      - uses: other/action##AT##v1.0.0' '        with:' '          release: true' \
    '          tag: ${{ inputs.tag }}' >"$R/.github/workflows/check.yml"
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(cat "$T/out")" "$NO_RULE_LINE"
}

t_check_repo_the_new_model_takes_the_keys_of_check_yml_in_any_order_and_quoted() {
  setup
  repo_sample || return 1
  repo_new_model
  # shellcheck disable=SC2016
  printf '%s\n' 'jobs:' '  check:' '    steps:' '    - with:' '        tag: "${{inputs.tag}}"' \
    "        release: 'true' # the release scope" '        dir: x' \
    '      uses: "rolfsimoes/prumo/check@v0.12.0"' >"$R/.github/workflows/check.yml"
  repo_track
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

t_check_repo_the_new_model_reads_the_steps_of_check_yml_in_any_form() {
  local f=.github/workflows/check.yml
  # shellcheck disable=SC2016
  local good='      - uses: rolfsimoes/prumo/check@v0.12.0
        with: {release: true, tag: "${{ inputs.tag }}"}
@      -
        name: Prumo
        uses: rolfsimoes/prumo/check@v0.12.0
        with:
          dir: |
            - a list line in a text
          release: true
          tag: ${{ inputs.tag }}'
  # shellcheck disable=SC2016
  local bad='      - uses: rolfsimoes/prumo/check@v0.12.0
      -
        uses: other/action##AT##v1.0.0
        with:
          release: true
          tag: ${{ inputs.tag }}
@      - uses: rolfsimoes/prumo/check@v0.12.0 # release: true
        with: {tag: "${{ inputs.tag }}"}'
  local text want
  for want in 0 1; do
    [ "$want" = 0 ] && text=$good || text=$bad
    while IFS= read -r -d @ step || [ -n "$step" ]; do
      setup
      repo_sample || return 1
      repo_new_model
      printf 'jobs:\n  check:\n    steps:\n%s\n' "${step//\#\#AT\#\#/@}" >"$R/$f"
      repo_track
      check_repo "$R"
      req eq "$RC" "$want" || { cat "$R/$f" >&2; return 1; }
    done <<<"${text//check@v/check##AT##v}"
  done
}

# A comment changes nothing in a caller, so a new text in the templates makes no project differ.
t_check_repo_a_caller_with_other_comments_is_not_a_difference() {
  setup
  repo_sample || return 1
  local f
  for f in sync-fork.yml mirror.yml prumo.yml; do
    sed -i -e '3,12{/^#/d;}' -e '$a # a comment of the project\n\n  # another one' "$R/.github/workflows/$f"
  done
  repo_track
  ! cmp -s "$TWFDIR/mirror.yml" "$R/.github/workflows/mirror.yml" || return 1
  check_repo "$R"
  req eq "$RC" 0 && req test ! -s "$T/out"
}

t_check_repo_a_line_turned_into_a_comment_is_a_difference() {
  setup
  repo_sample || return 1
  sed -i 's/^\( *\)uses: /\1# uses: /' "$R/.github/workflows/sync-fork.yml"
  repo_track
  check_repo "$R"
  req eq "$RC" 1 && req eq "$(cat "$T/out")" 'differs from bot-flow: .github/workflows/sync-fork.yml'
}

# ---------- the old action stops a project of the new model ----------

STOP_LINE='::error::.prumo.toml needs the action of prumo. In .github/workflows/prumo.yml, write: uses: rolfsimoes/prumo/check@vX.Y.Z'

t_prumo_yml_step_with_a_prumo_toml_and_no_prumo_folder_stops_with_the_new_caller_line() {
  setup
  req test -f "$ACT_PF" || return 1
  prumo_run n1 'printf "language = \"bash\"\n" >.prumo.toml'
  req eq "$RC" 1 && req grep -Fq "$STOP_LINE" "$T/out" && ! grep -Fq 'not a prumo repo' "$T/out"
}

t_prumo_yml_step_with_a_prumo_toml_and_a_prumo_folder_stops_and_does_not_run_the_check() {
  setup
  req test -f "$ACT_PF" || return 1
  prumo_run n2 'printf "language = \"bash\"\n" >.prumo.toml && mkdir .prumo && printf "#!/bin/sh\necho ran-check\nexit 0\n" >.prumo/check && chmod +x .prumo/check'
  req eq "$RC" 1 && req grep -Fq "$STOP_LINE" "$T/out" && ! grep -Fq 'ran-check' "$T/out"
}

# ---------- prumo adoption, lib.sh, mirror tree ----------

# .prumo/check runs tests/run.sh directly (prumo: "an executable"), and the mirror keeps the mode.
t_run_sh_is_executable() {
  setup
  req test -x "$ROOT/tests/run.sh"
}

# AGENTS.md tells agents to run it directly: tests/check-repo.sh <repo>.
t_check_repo_sh_is_executable() {
  setup
  req test -x "$ROOT/tests/check-repo.sh"
}

# With CDPATH in the environment, `cd tests/..` can go to a folder of the same name somewhere else.
t_every_script_that_looks_for_its_folder_drops_cdpath_first() {
  setup
  local f
  for f in gh-bot-flow tests/lib.sh tests/extension.sh tests/check-repo.sh; do
    req test -n "$(grep -n 'cd .*dirname' "$ROOT/$f")" || return 1
    req test "$(grep -n '^unset CDPATH$' "$ROOT/$f" | head -n 1 | cut -d: -f1)" -lt \
      "$(grep -n 'cd .*dirname' "$ROOT/$f" | head -n 1 | cut -d: -f1)" || { echo "# $f" >&2; return 1; }
  done
}

t_check_repo_finds_its_templates_with_a_cdpath_that_holds_another_tests_folder() {
  setup
  repo_sample || return 1
  mkdir -p "$T/other/tests"
  RC=0
  (cd "$ROOT" && CDPATH=$T/other bash tests/check-repo.sh "$R") >"$T/out" 2>&1 || RC=$?
  req eq "$RC" 0 && req test ! -s "$T/out"
}

t_the_comment_of_the_mirror_caller_says_which_repos_have_the_version_rule() {
  setup
  local f
  for f in "$MF" "$TWFDIR/mirror.yml"; do
    [ -f "$f" ] || continue
    ! tr '\n' ' ' <"$f" | sed 's/ # / /g' | grep -Fq 'The version step is checked on each pull request by prumo' \
      || { echo "# $f" >&2; return 1; }
    req grep -Fq 'prumo rule R16' "$f" || return 1
  done
}

# The copies of the rules of prumo are gone: prumo runs from its public action.
t_the_folder_tests_prumo_does_not_exist_and_run_sh_and_the_makefile_do_not_name_it() {
  setup
  req test ! -e "$ROOT/tests/prumo" || return 1
  req test -f "$ROOT/Makefile" || return 1
  ! grep -Fq 'tests/prumo' "$ROOT/Makefile" || { echo "# Makefile names tests/prumo" >&2; return 1; }
  awk '/^t_[a-z0-9_]*\(\) \{/ { skip = 1 } !skip { print } /^\}/ { skip = 0 }' "$ROOT/tests/run.sh" \
    | grep -Fq 'tests/prumo' && { echo "# run.sh runs tests/prumo" >&2; return 1; }
  return 0
}

# The phrase is written with a bracket so that this file does not hold it.
t_no_file_of_the_public_tree_says_copied_from_prumo() {
  setup
  local p
  tree_paths | mirror_dropped >"$T/dropped"
  while IFS= read -r p; do
    grep -Fxq -- "$p" "$T/dropped" && continue
    if grep -Iq 'Copied from pru[m]o' "$ROOT/$p"; then
      echo "# copied from prumo: $p" >&2
      return 1
    fi
  done < <(tree_paths)
}

t_the_mirror_keeps_prumo_toml_and_drops_only_the_prumo_folder() {
  setup
  printf '%s\n' .prumo.toml .prumo/check .prumo/tests/test_flow.sh sub/.prumo.toml | mirror_dropped >"$T/dropped"
  req eq "$(tr '\n' ' ' <"$T/dropped")" '.prumo/check .prumo/tests/test_flow.sh '
}

t_ensure_pyyaml_installs_a_pinned_pyyaml_when_the_import_fails() {
  setup
  req test -f "$ROOT/tests/lib.sh" || return 1
  pyyaml_stub
  # shellcheck source=/dev/null
  . "$ROOT/tests/lib.sh"
  req ensure_pyyaml || return 1
  req grep -Eq 'pip install.*PyYAML==[0-9]+(\.[0-9]+)+' "$T/pip.log"
}

t_ensure_pyyaml_does_not_install_when_the_import_works() {
  setup
  req test -f "$ROOT/tests/lib.sh" || return 1
  pyyaml_stub
  : >"$T/installed"
  # shellcheck source=/dev/null
  . "$ROOT/tests/lib.sh"
  req ensure_pyyaml || return 1
  req test ! -e "$T/pip.log"
}

t_ensure_pyyaml_fails_with_a_message_when_the_install_does_not_help() {
  setup
  req test -f "$ROOT/tests/lib.sh" || return 1
  pyyaml_stub
  export STUB_PIP_FAIL=1
  # shellcheck source=/dev/null
  . "$ROOT/tests/lib.sh"
  local rc=0
  ensure_pyyaml >"$T/out" 2>&1 || rc=$?
  req test "$rc" -ne 0 && req grep -Fq PyYAML "$T/out"
}

# ---------- mirror-tree/public-files.sh: SHA DROPPED FILES ----------

PFS=$ROOT/mirror-tree/public-files.sh

# pf_old SHA DROPPED FILES: the code of the action mirror-tree before 0.27.0, with .github/bot-flow.toml
# added to the left-out files, run in the current repository. It prints the git tree.
pf_old() {
  local sha=$1 dropped=$2 files=$3 idx list path
  idx=$(mktemp -u)
  list=$(mktemp)
  GIT_INDEX_FILE=$idx git read-tree "$sha"
  git ls-tree -r -z --name-only "$sha" >"$list"
  while IFS= read -r -d '' path; do
    case "$path" in
      .prumo/*) printf '%s\0' "$path"; continue ;;
    esac
    case "${path##*/}" in
      AGENTS.md|CLAUDE.md|llms.txt) ;;
      *)
        case "$path" in
          .github/workflows/sync-fork.yml|.github/workflows/upstream-pr.yml|.github/workflows/mirror.yml|.github/workflows/prumo.yml|.github/dependabot.yml|.github/bot-flow.toml) ;;
          *) continue ;;
        esac
        ;;
    esac
    printf '%s\0' "$path"
  done <"$list" >"$dropped"
  GIT_INDEX_FILE=$idx git update-index -z --force-remove --stdin <"$dropped"
  GIT_INDEX_FILE=$idx git write-tree
  mkdir "$files"
  GIT_INDEX_FILE=$idx git checkout-index -a -f --prefix="$files/"
  git -C "$files" init -q
  git -C "$files" add -A -f
  rm -f "$idx" "$list"
}

# pf_put PATH: a file of the sample repository, with its own text.
pf_put() {
  case $1 in */*) mkdir -p "$PF/${1%/*}" ;; esac
  printf 'content of %s\n' "$1" >"$PF/$1"
}

# The paths of the sample: what the mirror leaves out, and what it keeps. They have spaces, quotes, a
# star, a line end and a leading dash, and one is ignored by git.
PF_LEFT_OUT=(AGENTS.md llms.txt sub/AGENTS.md sub/deep/CLAUDE.md docs/llms.txt "my dir/AGENTS.md" $'dir\nnl/AGENTS.md'
  'a*/llms.txt' .github/workflows/sync-fork.yml .github/workflows/upstream-pr.yml .github/workflows/mirror.yml
  .github/workflows/prumo.yml .github/dependabot.yml .github/bot-flow.toml .prumo/check .prumo/tests/test_x.sh
  $'.prumo/new\nline' CLAUDE.md sub/CLAUDE.md)
PF_KEPT=(README.md src/app.py bin/run.sh empty.txt .prumo.toml sub/.prumo/keep.txt defaults.toml
  .github/workflows/check.yml .github/workflows/release.yml sub/.github/workflows/mirror.yml .github/dependabot.yaml
  sub/.github/bot-flow.toml NOTAGENTS.md agents.md docs/AGENTS.md.bak LLMS.TXT docs/readme.md
  "dir with space/file name.txt" $'it\'s "quoted" \\back.txt' 'star*.txt' 'a*/b.txt' $'line\nend.txt' $'dir\nnl/keep.txt'
  $'tail\n' -dash.txt "ação.txt" ignored.log build/out.bin .gitignore link-to-readme dangling)

# pf_sample: the repository $PF with those paths, a commit one with all of them (sets PF_SHA), a commit two
# after it, and changes that are not committed.
pf_sample() {
  local p
  PF=$T/pf
  mkdir -p "$PF"
  git -C "$PF" init -q -b main
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
  printf 'ignored.log\nbuild/\n' >"$PF/.gitignore"
  for p in "${PF_LEFT_OUT[@]}" "${PF_KEPT[@]}"; do
    case $p in .gitignore | CLAUDE.md | sub/CLAUDE.md | link-to-readme | dangling) continue ;; esac
    pf_put "$p"
  done
  : >"$PF/empty.txt"
  chmod +x "$PF/bin/run.sh" "$PF/.prumo/check"
  ln -s AGENTS.md "$PF/CLAUDE.md"
  ln -s ../AGENTS.md "$PF/sub/CLAUDE.md"
  ln -s README.md "$PF/link-to-readme"
  ln -s nowhere "$PF/dangling"
  git -C "$PF" add -A -f || return 1
  git -C "$PF" commit -qm one || return 1
  PF_SHA=$(git -C "$PF" rev-parse HEAD)
  printf 'later\n' >>"$PF/README.md"
  git -C "$PF" commit -qam two || return 1
  printf 'dirty\n' >>"$PF/src/app.py"
  : >"$PF/untracked.txt"
  rm "$PF/defaults.toml"
}

# pf_run: runs the script in $PF; sets RC, $T/out (the output) and $T/err.
pf_run() {
  RC=0
  (cd "$PF" && bash "$PFS" "$PF_SHA" "$T/dropped" "$T/files") >"$T/out" 2>"$T/err" || RC=$?
}

# pf_want: writes in $T/want-dropped and $T/want-kept the paths that the mirror leaves out and keeps, from
# the lists above and the files of the commit one.
pf_want() {
  printf '%s\0' "${PF_LEFT_OUT[@]}" | LC_ALL=C sort -z >"$T/want-dropped"
  git -C "$PF" ls-tree -r -z --name-only "$PF_SHA" | LC_ALL=C sort -z >"$T/all"
  LC_ALL=C comm -z -23 "$T/all" "$T/want-dropped" >"$T/want-kept"
}

t_public_files_leaves_out_the_same_paths_as_the_action_did_and_the_bot_flow_toml() {
  setup
  req test -f "$PFS" || return 1
  pf_sample || return 1
  pf_run
  req eq "$RC" 0 || { sed 's/^/# err: /' "$T/err" >&2; return 1; }
  (cd "$PF" && pf_old "$PF_SHA" "$T/old-dropped" "$T/old-files" >"$T/old-tree") || return 1
  req cmp -s "$T/dropped" "$T/old-dropped" || return 1
  pf_want
  req cmp -s "$T/dropped" "$T/want-dropped"
}

t_public_files_prints_the_tree_of_the_public_files() {
  setup
  req test -f "$PFS" || return 1
  pf_sample || return 1
  pf_run
  req eq "$RC" 0 || return 1
  (cd "$PF" && pf_old "$PF_SHA" "$T/old-dropped" "$T/old-files" >"$T/old-tree") || return 1
  req eq "$(wc -l <"$T/out" | tr -d ' ')" 1 && grep -Eq '^[0-9a-f]{40}$' "$T/out" || return 1
  req cmp -s "$T/out" "$T/old-tree" || return 1
  req eq "$(git -C "$T/files" write-tree)" "$(cat "$T/out")" || return 1
  pf_want
  git -C "$PF" ls-tree -r -z --name-only "$(cat "$T/out")" | LC_ALL=C sort -z >"$T/got-kept"
  req cmp -s "$T/got-kept" "$T/want-kept"
}

t_public_files_writes_the_files_with_their_modes_links_and_ignored_ones_as_a_work_tree() {
  setup
  req test -f "$PFS" || return 1
  pf_sample || return 1
  pf_run
  req eq "$RC" 0 || return 1
  (cd "$PF" && pf_old "$PF_SHA" "$T/old-dropped" "$T/old-files" >"$T/old-tree") || return 1
  req diff -r --no-dereference -x .git "$T/files" "$T/old-files" >/dev/null || return 1
  pf_want
  git -C "$T/files" ls-files -z | LC_ALL=C sort -z >"$T/got-index"
  req cmp -s "$T/got-index" "$T/want-kept" || return 1
  req cmp -s <(git -C "$T/files" ls-files -s -z) <(git -C "$T/old-files" ls-files -s -z) || return 1
  req eq "$(git -C "$T/files" ls-files -s -- bin/run.sh | cut -c1-6)" 100755 || return 1
  req eq "$(git -C "$T/files" ls-files -s -- link-to-readme | cut -c1-6)" 120000 || return 1
  req test -x "$T/files/bin/run.sh" && req test -L "$T/files/link-to-readme" && req test -L "$T/files/dangling" || return 1
  req test -f "$T/files/ignored.log" && req test -f "$T/files/build/out.bin" || return 1
  # the commit one is read, not the later commit or the work tree
  req grep -Fqx 'content of README.md' "$T/files/README.md" && req test -f "$T/files/defaults.toml" \
    && req test ! -e "$T/files/untracked.txt" || return 1
  # no commit, and nothing outside the index
  ! git -C "$T/files" rev-parse -q --verify HEAD >/dev/null || { echo "# the folder has a commit" >&2; return 1; }
  req test -z "$(git -C "$T/files" ls-files -z --others | tr -d '\0')"
}

t_public_files_leaves_the_repository_as_it_was() {
  setup
  req test -f "$PFS" || return 1
  pf_sample || return 1
  git -C "$PF" status --porcelain -z >"$T/status.before"
  cp "$PF/.git/index" "$T/index.before"
  pf_run
  req eq "$RC" 0 || return 1
  req cmp -s "$PF/.git/index" "$T/index.before" || return 1
  git -C "$PF" status --porcelain -z >"$T/status.after"
  req cmp -s "$T/status.before" "$T/status.after" && req test ! -e "$PF/.git/index.lock"
}

t_public_files_refuses_a_folder_that_exists() {
  setup
  req test -f "$PFS" || return 1
  pf_sample || return 1
  mkdir "$T/files"
  pf_run
  req test "$RC" -ne 0 && req test -z "$(ls -A "$T/files")" || return 1
  echo keep >"$T/files/sentinel"
  pf_run
  req test "$RC" -ne 0 && req eq "$(cat "$T/files/sentinel")" keep && req test ! -e "$T/files/.git" \
    && req eq "$(ls -A "$T/files")" sentinel
}

t_public_files_refuses_a_link_in_the_place_of_the_folder() {
  setup
  req test -f "$PFS" || return 1
  pf_sample || return 1
  ln -s "$T/nowhere" "$T/files"
  pf_run
  req test "$RC" -ne 0 && req test -L "$T/files" && req test ! -e "$T/nowhere" \
    && req grep -Fq "exists already" "$T/err" && req test ! -e "$T/dropped"
}

t_public_files_with_nothing_to_leave_out_gives_the_tree_of_the_commit() {
  setup
  req test -f "$PFS" || return 1
  PF=$T/small
  mkdir -p "$PF/src"
  git -C "$PF" init -q -b main
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
  echo a >"$PF/README.md"
  echo b >"$PF/src/app.py"
  git -C "$PF" add -A && git -C "$PF" commit -qm one || return 1
  PF_SHA=$(git -C "$PF" rev-parse HEAD)
  pf_run
  req eq "$RC" 0 && req test -f "$T/dropped" && req test ! -s "$T/dropped" \
    && req eq "$(cat "$T/out")" "$(git -C "$PF" rev-parse "$PF_SHA^{tree}")" \
    && req eq "$(git -C "$T/files" ls-files | tr '\n' ' ')" "README.md src/app.py "
}

# The helper of these tests (mirror_dropped in lib.sh) leaves out what the script leaves out, for the files of
# this repository and for the paths of the old test.
t_mirror_case_helper_agrees_with_the_script_of_the_mirror_tree_action() {
  setup
  req test -f "$PFS" || return 1
  local p
  PF=$T/hp
  mkdir -p "$PF"
  git -C "$PF" init -q -b main
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
  { tree_paths; printf '%s\n' AGENTS.md sub/AGENTS.md sub/dir/CLAUDE.md llms.txt .prumo/check \
      .prumo.toml .prumo/tests/test_flow.sh .github/dependabot.yml .github/workflows/mirror.yml \
      .github/workflows/check.yml sub/.github/workflows/mirror.yml prumo/action.yml \
      .github/bot-flow.toml sub/.github/bot-flow.toml defaults.toml; } | LC_ALL=C sort -u >"$T/paths"
  while IFS= read -r p; do
    mkdir -p "$PF/$(dirname "$p")"
    : >"$PF/$p"
  done <"$T/paths"
  git -C "$PF" add -A -f && git -C "$PF" commit -qm one || return 1
  PF_SHA=$(git -C "$PF" rev-parse HEAD)
  pf_run
  req eq "$RC" 0 || return 1
  tr '\0' '\n' <"$T/dropped" >"$T/script.txt"
  mirror_dropped <"$T/paths" >"$T/helper.txt"
  req test -s "$T/helper.txt" && req cmp -s "$T/script.txt" "$T/helper.txt"
}

# shellcheck disable=SC2016
t_run_sh_runs_the_suite_of_the_pace_after_the_suite_of_the_extension() {
  setup
  local e p
  e=$(grep -n '^bash "\$ROOT/tests/extension.sh"' "$ROOT/tests/run.sh" | head -n 1 | cut -d: -f1)
  p=$(grep -n '^bash "\$ROOT/tests/pace.sh"' "$ROOT/tests/run.sh" | head -n 1 | cut -d: -f1)
  req test -n "$e" && req test -n "$p" && req test "$e" -lt "$p"
}

# The files of the release run the public suite with no failure: build the tree as mirror-tree does.
t_the_public_suite_passes_on_a_mirror_tree() {
  setup
  if [ -n "${BOT_FLOW_NESTED:-}" ]; then
    echo "# nested" >&2
    exit 77
  fi
  local m=$T/mirror p
  mkdir -p "$m"
  tree_paths >"$T/all"
  mirror_dropped <"$T/all" >"$T/dropped"
  while IFS= read -r p; do
    grep -Fxq -- "$p" "$T/dropped" && continue
    mkdir -p "$m/$(dirname "$p")"
    cp -p "$ROOT/$p" "$m/$p"
  done <"$T/all"
  git -C "$m" init -q || return 1
  git -C "$m" add -A -f || return 1
  local rc=0
  (cd "$m" && BOT_FLOW_NESTED=1 bash tests/run.sh) >"$T/out" 2>&1 || rc=$?
  grep -E '^not ok' "$T/out" >&2 || true
  req eq "$rc" 0 && ! grep -Eq '^not ok' "$T/out"
}
rc=0
main "${BASH_SOURCE[0]}" || rc=1
bash "$ROOT/tests/extension.sh" || rc=1
bash "$ROOT/tests/pace.sh" || rc=1
exit "$rc"
