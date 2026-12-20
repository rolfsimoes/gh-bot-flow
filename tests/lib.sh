#!/usr/bin/env bash
# Shared code of the bot-flow suites: the paths, the helpers, the dry-run harness and the runner.
# tests/run.sh (public) and .prumo/tests/test_flow.sh (private) source it; it runs nothing itself.
# shellcheck disable=SC2034
# (the variables are used by the suites that source this file)
set -u
unset CDPATH

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WFDIR=$ROOT/.github/workflows
SF=$WFDIR/sync-fork.yml
UF=$WFDIR/upstream-pr.yml
MF=$WFDIR/mirror.yml
PF=$WFDIR/prumo.yml
CF=$WFDIR/check.yml
ALL_WF=("$SF" "$UF" "$MF" "$PF")
# The actions: the steps of the flow, one folder each. The workflows above are the callers.
ACT_SF=$ROOT/sync-fork/action.yml
ACT_UF=$ROOT/upstream-pr/action.yml
ACT_PF=$ROOT/prumo/action.yml
ACT_MT=$ROOT/mirror-tree/action.yml
ACT_MP=$ROOT/mirror-push/action.yml
ALL_ACT=("$ACT_SF" "$ACT_UF" "$ACT_PF" "$ACT_MT" "$ACT_MP")
# The callers for other repos.
TWFDIR=$ROOT/templates/workflows
ALL_TPL=("$TWFDIR/sync-fork.yml" "$TWFDIR/upstream-pr.yml" "$TWFDIR/mirror.yml" "$TWFDIR/prumo.yml")
DEP=$ROOT/.github/dependabot.yml
TDEP=$ROOT/templates/dependabot.yml

VERSION=$(tr -d '[:space:]' <"$ROOT/VERSION")
ORG=acme-org

# ensure_pyyaml: the tests need PyYAML. When python3 cannot import it, install a pinned version;
# when it still cannot, fail with a message. It never installs when the import works.
ensure_pyyaml() {
  python3 -c 'import yaml' 2>/dev/null && return 0
  python3 -m pip install --quiet PyYAML==6.0.2 >&2 || true
  python3 -c 'import yaml' 2>/dev/null && return 0
  echo "PyYAML is missing and could not be installed: python3 -m pip install PyYAML==6.0.2 failed" >&2
  return 1
}

# ---------- helpers ----------

# ---------- helpers ----------

# Fresh sandbox per check. Runs inside the check's subshell.
setup() {
  # a check that sets up again drops its earlier sandbox
  [ -z "${T:-}" ] || rm -rf "$T"
  T=$(mktemp -d)
  trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/bin"
  unset GH_TOKEN GITHUB_TOKEN
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
  export PATH="$T/bin:$PATH"
}

# req CMD...: the check fails when the command fails.
req() {
  "$@" && return 0
  echo "# assertion failed: $*" >&2
  [ ! -s "$T/out" ] || sed 's/^/# out: /' "$T/out" >&2
  return 1
}

eq() { [ "$1" = "$2" ]; }

# job_if_lines FILE: the `if:` lines of the file that are indented (job or step level).
job_if_lines() { grep -E '^[[:space:]]+if:' "$1"; }

# run_blocks FILE: the text of every `run:` of the file (a block or a one-line value).
run_blocks() {
  awk '
    function indent(s) { match(s, /^ */); return RLENGTH }
    {
      if (inblk) {
        if ($0 ~ /^[[:space:]]*$/) { print; next }
        if (indent($0) > ri) { print; next }
        inblk = 0
      }
      if ($0 ~ /^[[:space:]]*(- )?run:/) {
        ri = indent($0)
        if ($0 ~ /^[[:space:]]*- run:/) ri += 2
        rest = $0
        sub(/^[[:space:]]*(- )?run:[[:space:]]*/, "", rest)
        if (rest ~ /^[|>][+-]?$/) inblk = 1; else print rest
      }
    }' "$1"
}

# top_permissions FILE: the lines under the top-level `permissions:`, without spaces.
top_permissions() {
  awk '/^permissions:/ { on = 1; next } on && /^[[:space:]]+[^[:space:]]/ { print; next }
    on { exit }' "$1" | tr -d ' '
}

# acts_exist: the five action files exist.
acts_exist() {
  local f
  for f in "${ALL_ACT[@]}"; do
    req test -f "$f" || return 1
  done
}

# tpls_exist: the four templates of the callers exist.
tpls_exist() {
  local f
  for f in "${ALL_TPL[@]}"; do
    req test -f "$f" || return 1
  done
}

# mir_runs: the run blocks of the two mirror actions.
mir_runs() {
  run_blocks "$ACT_MT"
  run_blocks "$ACT_MP"
}

# yaml_py FILE CODE [ARG...]: runs python CODE with `d` = the parsed FILE (the ARGs are sys.argv[3:]).
# Fails when PyYAML is missing.
yaml_py() {
  need_pyyaml || return 1
  python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
exec(sys.argv[2])' "$@"
}

# ---------- dry runs of the workflow run blocks ----------

# DRY_PY runs the jobs of a workflow in `needs` order and the steps of each job in order.
# `${{ }}` and `if:` are evaluated by a small evaluator over a JSON context (key = dotted name,
# for example secrets.X), steps.ID.outputs.NAME (the current scope), inputs.NAME (of the workflow
# context, or of the running action), needs.JOB.outputs.NAME and needs.JOB.result. A key
# `needs.JOB.outputs.NAME` in the context replaces the real output. A job is skipped when a job it
# needs did not succeed (unless its `if:` has always()) or its `if:` is false. A job with `uses:`
# is a stub: its result is the context key JOB.result (default success). A failed step stops the
# job, except steps with always(). A step `uses: ./DIR` runs DIR/action.yml (from the repo root,
# the context key root): its `with:` and the `default`s make the `inputs`, its steps run in order
# in a scope of their own, and its `outputs:` become the outputs of the calling step. Other `uses:`
# steps are skipped, except the artifact actions, emulated with folders in $RUNNER_TEMP/artifacts/NAME
# (harness only). A `uses:` of another repository prints one line, "[dry] uses NAME@REF with
# KEY=VALUE KEY=VALUE" (the values evaluated; `env.NAME` comes from GITHUB_ENV), and does nothing else.
# GITHUB_OUTPUT and GITHUB_ENV work per step. The exit code is the first failure.
# Each job prints a line "[dry] job NAME: ran" or "skipped"; each local action "[dry] action ./DIR: ran".
read -r -d '' DRY_PY <<'PY'
import glob, json, os, re, shutil, subprocess, sys, tempfile
import yaml
wf, ctxp = sys.argv[1], sys.argv[2]
ctx = json.load(open(ctxp))
doc = yaml.safe_load(open(wf))
jobs = doc['jobs']
RT = os.environ['RUNNER_TEMP']
ROOT = ctx.get('root') or os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(wf))))
results, jouts, genv = {}, {}, {}
SC = {'steps': {}, 'inputs': None}
first = [0]
cur_ok = [True]
DEFAULTS = {'github.event.repository.owner.type': 'Organization'}

def val(name):
    m = re.fullmatch(r"needs\.([\w-]+)\.outputs\.([\w-]+)", name)
    if m:
        return ctx[name] if name in ctx else jouts.get((m.group(1), m.group(2)), '')
    m = re.fullmatch(r"needs\.([\w-]+)\.result", name)
    if m:
        return results.get(m.group(1), '')
    m = re.fullmatch(r"steps\.([\w-]+)\.outputs\.([\w-]+)", name)
    if m:
        return SC['steps'].get((m.group(1), m.group(2)), '')
    if name.startswith('inputs.') and SC['inputs'] is not None:
        return SC['inputs'].get(name[7:], '')
    if name == 'runner.temp':
        return RT
    if name.startswith('env.'):
        return genv.get(name[4:], '')
    return ctx.get(name, DEFAULTS.get(name, ''))

def func(name):
    return {'always': True, 'success': cur_ok[0], 'failure': not cur_ok[0], 'cancelled': False}[name]

TOK = re.compile(r"\s*(?:('[^']*')|(&&)|(\|\|)|(==)|(!=)|(!)|([()])|([A-Za-z_]\w*)\(\)|([A-Za-z_][\w.\-]*))")

def ev(expr):
    expr = expr.strip()
    pos, out = 0, []
    while pos < len(expr):
        m = TOK.match(expr, pos)
        if not m:
            raise ValueError('cannot read: ' + expr)
        pos = m.end()
        s, a, o, eq, ne, no, par, fn, nm = m.groups()
        if s is not None: out.append(s)
        elif a: out.append(' and ')
        elif o: out.append(' or ')
        elif eq: out.append(' == ')
        elif ne: out.append(' != ')
        elif no: out.append(' not ')
        elif par: out.append(par)
        elif fn: out.append("F('%s')" % fn)
        elif nm in ('true', 'false'): out.append(nm.capitalize())
        else: out.append("V('%s')" % nm)
    return eval(''.join(out), {'V': val, 'F': func})

def tostr(v):
    return str(v).lower() if isinstance(v, bool) else str(v)

def sub(v):
    return re.sub(r"\$\{\{(.*?)\}\}", lambda m: tostr(ev(m.group(1))), tostr(v))

def cond(c, ok):
    cur_ok[0] = ok
    if c is None:
        return ok
    c = re.sub(r"^\$\{\{(.*)\}\}$", r"\1", str(c).strip()).strip()
    r = bool(ev(c))
    if re.search(r"\b(always|success|failure|cancelled)\(\)", c):
        return r
    return ok and r

def artifact(step, w):
    u = step['uses']
    name = w.get('name', 'artifact')
    d = os.path.join(RT, 'artifacts', name)
    if u.startswith('actions/upload-artifact@'):
        os.makedirs(d, exist_ok=True)
        for p in str(w.get('path', '')).split('\n'):
            p = p.strip()
            if not p:
                continue
            for g in glob.glob(p if os.path.isabs(p) else os.path.join(ctx['cwd'], p)):
                if os.path.isdir(g):
                    shutil.copytree(g, d, dirs_exist_ok=True)
                else:
                    shutil.copy(g, d)
        print('[dry] artifact uploaded: ' + name)
    elif u.startswith('actions/download-artifact@'):
        if not os.path.isdir(d):
            print('[dry] artifact missing: ' + name)
            return 1
        dest = str(w.get('path', '.'))
        dest = dest if os.path.isabs(dest) else os.path.join(ctx['cwd'], dest)
        os.makedirs(dest, exist_ok=True)
        shutil.copytree(d, dest, dirs_exist_ok=True)
        print('[dry] artifact downloaded: ' + name)
    return 0

def local_action(step, u, w):
    path = os.path.join(ROOT, u[2:], 'action.yml')
    if not os.path.isfile(path):
        print('[dry] action missing: ' + u)
        return 1
    act = yaml.safe_load(open(path))
    ins = {k: sub((v or {}).get('default', '')) for k, v in (act.get('inputs') or {}).items()}
    ins.update(w)
    saved = dict(SC)
    SC.update(steps={}, inputs=ins)
    print('[dry] action %s: ran' % u)
    rc = run_steps(act['runs']['steps'], {})
    outs = {k: sub((v or {}).get('value', '')) for k, v in (act.get('outputs') or {}).items()}
    SC.update(saved)
    for k, v in outs.items():
        SC['steps'][(step.get('id'), k)] = v
    return rc

def run_steps(steps, jenv):
    failed = 0
    for step in steps or []:
        if not cond(step.get('if'), not failed):
            continue
        if 'uses' in step:
            w = {k: sub(v) for k, v in (step.get('with') or {}).items()}
            u = str(step['uses'])
            if u.startswith('./') and not u.startswith('./.github/'):
                r = local_action(step, u, w)
            elif u.startswith(('actions/upload-artifact@', 'actions/download-artifact@')):
                r = artifact(step, w)
            else:
                r = 0
                if not u.startswith('./'):
                    print('[dry] uses ' + u + (' with ' + ' '.join('%s=%s' % kv for kv in w.items()) if w else ''))
            failed = failed or r
            continue
        if 'run' not in step:
            continue
        # The work tree and CHECK_DIR of a real runner never reach a step: the dry run has its own.
        env = {k: v for k, v in os.environ.items() if k != 'CHECK_DIR'}
        env['GITHUB_WORKSPACE'] = ctx['cwd']
        env.update(jenv)
        env.update(genv)
        for k, v in (step.get('env') or {}).items():
            env[k] = sub(v)
        out = tempfile.mktemp(dir=RT, prefix='out.')
        envf = tempfile.mktemp(dir=RT, prefix='env.')
        open(out, 'w').close()
        open(envf, 'w').close()
        env['GITHUB_OUTPUT'] = out
        env['GITHUB_ENV'] = envf
        r = subprocess.run(['bash', '--noprofile', '--norc', '-eo', 'pipefail', '-c', step['run']],
                           env=env, cwd=ctx['cwd'], stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, text=True)
        sys.stdout.write(r.stdout)
        for line in open(out):
            if '=' in line:
                k, v = line.rstrip('\n').split('=', 1)
                SC['steps'][(step.get('id'), k)] = v
        for line in open(envf):
            if '=' in line:
                k, v = line.rstrip('\n').split('=', 1)
                genv[k] = v
        os.unlink(out)
        os.unlink(envf)
        failed = failed or r.returncode
    return failed

def run_job(name, job):
    needs = job.get('needs') or []
    needs = [needs] if isinstance(needs, str) else needs
    if not cond(job.get('if'), all(results.get(n) == 'success' for n in needs)):
        results[name] = 'skipped'
        print('[dry] job %s: skipped' % name)
        return
    SC.update(steps={}, inputs=None)
    genv.clear()
    if 'uses' in job:
        w = {k: sub(v) for k, v in (job.get('with') or {}).items()}
        results[name] = ctx.get(name + '.result', 'success')
        print('[dry] job %s: ran uses %s with %s' % (name, job['uses'], ' '.join('%s=%s' % kv for kv in w.items())))
        if results[name] != 'success' and not first[0]:
            first[0] = 1
        return
    print('[dry] job %s: ran' % name)
    jenv = {k: sub(v) for k, v in (job.get('env') or {}).items()}
    failed = run_steps(job.get('steps'), jenv)
    results[name] = 'failure' if failed else 'success'
    if failed and not first[0]:
        first[0] = failed
    for k, v in (job.get('outputs') or {}).items():
        jouts[(name, k)] = sub(v)

todo = list(jobs)
while todo:
    for n in todo:
        nd = jobs[n].get('needs') or []
        nd = [nd] if isinstance(nd, str) else nd
        if all(x in results for x in nd):
            todo.remove(n)
            run_job(n, jobs[n])
            break
    else:
        print('[dry] needs cycle')
        sys.exit(99)
sys.exit(first[0])
PY

# need_pyyaml: fails, with a message, when python3 cannot import PyYAML. A check that needs it
# fails then: it never passes without having run.
need_pyyaml() {
  python3 -c 'import yaml' 2>/dev/null && return 0
  echo "# PyYAML is missing: python3 -c 'import yaml' failed" >&2
  return 1
}

dry_can_run() { need_pyyaml; }

dcommit() {
  echo "$1" >>"$ORGW/f"
  git -C "$ORGW" add f
  git -C "$ORGW" commit -qm "$1"
}

# dry_setup OWNER/NAME: org work tree (main: c1, c2), an empty bare repo for the fork that shares
# the org objects (as a GitHub fork does), a stub gh, a fresh RUNNER_TEMP. The stub answers, for the
# token PUSH: `api user`, the fork refs (matching-refs, PATCH with force); for the token ghtoken:
# the pull request lists.
dry_setup() {
  setup
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
  ORGW=$T/org
  REMOTE=$T/remote.git
  RT=$T/rt
  mkdir -p "$RT"
  git init -q -b main "$ORGW"
  git init -q --bare -b main "$REMOTE"
  echo "$ORGW/.git/objects" >"$REMOTE/objects/info/alternates"
  dcommit c1
  C1=$(git -C "$ORGW" rev-parse HEAD)
  dcommit c2
  C2=$(git -C "$ORGW" rev-parse HEAD)
  export RUNNER_TEMP=$RT STUB_OWNER=${1%%/*} STUB_FORK=$1 REMOTE T_LAG=$T/lag
  # shellcheck disable=SC2016
  printf '#!/bin/sh\necho "SLEEP $*" >>"$GHLOG"\n' >"$T/bin/sleep"
  chmod +x "$T/bin/sleep"
  GHLOG=$T/ghlog
  : >"$GHLOG"
  export GHLOG
  cat >"$T/bin/gh" <<'SH'
#!/usr/bin/env bash
echo "GH ${GH_TOKEN:-} $*" >>"$GHLOG"
[ "$1" = api ] || exit 98
shift
path= jq= method=GET sha= force= gquery= gid= gname= gbefore= gafter=
while [ $# -gt 0 ]; do
  case $1 in
    --jq) jq=$2; shift ;;
    -X) method=$2; shift ;;
    -f|-F)
      case $2 in
        sha=*) sha=${2#sha=} ;; force=*) force=${2#force=} ;;
        query=*) gquery=${2#query=} ;; id=*) gid=${2#id=} ;; name=*) gname=${2#name=} ;;
        before=*) gbefore=${2#before=} ;; after=*) gafter=${2#after=} ;;
      esac
      shift ;;
    -*) ;;
    *) [ -n "$path" ] || path=$1 ;;
  esac
  shift
done
refs="repos/$STUB_FORK/git"
case "${GH_TOKEN:-} $method $path" in
  "PUSH GET user") json='{"login":"'"$STUB_OWNER"'"}' ;;
  "PUSH GET repos/$STUB_FORK") json='{"node_id":"R_kgDOstub"}' ;;
  # GraphQL updateRefs: moves the ref only when it is at `before`; a commit the fork lacks, or a
  # rewind without force, is an error with the vague text of GitHub. STUB_DEV_AT_UPDATE: a push to
  # dev that lands when the update is asked for. STUB_DEV_ERR: the update of dev is refused.
  "PUSH "*" graphql")
    if [ "$gname" = refs/heads/dev ] && [ -n "${STUB_DEV_AT_UPDATE:-}" ]; then
      git -C "$REMOTE" update-ref refs/heads/dev "$STUB_DEV_AT_UPDATE"
    fi
    if [ -n "${STUB_FORK_GONE:-}" ]; then touch "$T_LAG.gone"; echo "gh: Server Error" >&2; exit 1; fi
    if [ "$gname" = refs/heads/dev ] && [ -n "${STUB_DEV_ERR:-}" ]; then
      echo "gh: $STUB_DEV_ERR" >&2; exit 1
    fi
    old=$(git -C "$REMOTE" rev-parse -q --verify "$gname" 2>/dev/null) || old=
    ok=1
    [[ $gquery == *updateRefs* ]] && [ "$gid" = R_kgDOstub ] && [ -n "$old" ] \
      && [ "$old" = "$gbefore" ] && git -C "$REMOTE" cat-file -e "$gafter^{commit}" 2>/dev/null \
      && { [[ $gquery == *"force:true"* ]] || git -C "$REMOTE" merge-base --is-ancestor "$old" "$gafter"; } \
      || ok=
    [ -n "$ok" ] || { echo "gh: Something went wrong while executing your query. (HTTP 200)" >&2; exit 1; }
    git -C "$REMOTE" update-ref "$gname" "$gafter"
    json='{"data":{"updateRefs":{"clientMutationId":null}}}' ;;
  # STUB_FORK_GONE: the update of dev fails, and after it dev cannot be read.
  "PUSH GET $refs/matching-refs/heads/"*)
    if [ -e "$T_LAG.gone" ]; then echo "gh: Server Error" >&2; exit 1; fi
    name=${path#"$refs/matching-refs/"}
    json=$(git -C "$REMOTE" for-each-ref --format='%(refname) %(objectname)' "refs/$name" \
      | jq -R 'split(" ") | {ref: .[0], object: {sha: .[1]}}' | jq -s .)
    # STUB_DEV_PUSH: a push to dev that lands right after dev was read.
    if [ "$name" = heads/dev ] && [ -n "${STUB_DEV_PUSH:-}" ]; then
      git -C "$REMOTE" update-ref refs/heads/dev "$STUB_DEV_PUSH"
    fi ;;
  "PUSH PATCH $refs/refs/heads/"*)
    ref=${path#"$refs/"}
    n=$(cat "$T_LAG" 2>/dev/null || echo 0)
    if [ "$n" -gt 0 ]; then
      echo $((n - 1)) >"$T_LAG"
      echo "gh: Object does not exist (HTTP 422)" >&2; exit 1
    fi
    if [ "$ref" = refs/heads/dev ] && [ -n "${STUB_DEV_ERR:-}" ]; then
      echo "gh: $STUB_DEV_ERR" >&2; exit 1
    fi
    old=$(git -C "$REMOTE" rev-parse -q --verify "$ref") \
      || { echo "gh: Reference does not exist (HTTP 422)" >&2; exit 1; }
    if [ "$force" != true ] && ! git -C "$REMOTE" merge-base --is-ancestor "$old" "$sha"; then
      echo "gh: Update is not a fast forward (HTTP 422)" >&2; exit 1
    fi
    git -C "$REMOTE" update-ref "$ref" "$sha"
    json='{}' ;;
  "ghtoken GET "*state=open*)
    json=${STUB_OPEN:-[]}
    if [[ $path == *"&base="* ]]; then
      b=${path#*&base=}
      json=$(jq -c --arg b "${b%%&*}" 'map(select(.base.ref == $b))' <<<"$json")
    fi ;;
  # A closed pull request with no base.ref is one into the branch that the query names.
  "ghtoken GET "*state=closed*)
    json=${STUB_CLOSED:-[]}
    if [[ $path == *"&base="* ]]; then
      b=${path#*&base=}
      json=$(jq -c --arg b "${b%%&*}" 'map(select((.base.ref // $b) == $b))' <<<"$json")
    fi
    if [[ $path == *"per_page=1" ]]; then json=$(jq -c '.[:1]' <<<"$json"); fi ;;
  *) echo "gh: Bad credentials (HTTP 401)" >&2; exit 1 ;;
esac
if [ -n "$jq" ]; then printf '%s\n' "$json" | jq -r "$jq"; else printf '%s\n' "$json"; fi
SH
  chmod +x "$T/bin/gh"
}

# dry FILE KEY=VALUE...: runs the workflow with that context (the repo root for `uses: ./DIR` is
# this repo; the steps run in $DRY_CWD, default the org work tree); sets RC and $T/out.
dry() {
  local f=$1
  shift
  jq -n --arg cwd "${DRY_CWD:-$ORGW}" --arg root "$ROOT" '$ARGS.positional | map(capture("^(?<k>[^=]+)=(?<v>.*)$")
    | {(.k): .v}) | add + {cwd: $cwd, root: $root}' --args "$@" >"$T/ctx.json"
  RC=0
  python3 -I -c "$DRY_PY" "$f" "$T/ctx.json" >"$T/out" 2>&1 || RC=$?
}

remote_ref() { git -C "$REMOTE" rev-parse -q --verify "$1" 2>/dev/null || true; }

rt_files() { find "$RT" -type f | wc -l; }

rt_files_no_artifacts() { find "$RT" -path "$RT/artifacts" -prune -o -type f -print | wc -l; }

# a remote branch with a commit of its own, from the first commit.
remote_own_commit() {
  local w=$T/other
  git clone -q "$ORGW" "$w" 2>/dev/null
  git -C "$w" checkout -q -b tmp "$C1"
  echo own >"$w/own"
  git -C "$w" add own
  git -C "$w" commit -qm own
  git -C "$w" push -q "$REMOTE" "tmp:refs/heads/$1"
}

FORK=bot/r

# ----- sync-fork.yml -----


# sync_dry BRANCH [KEY=VALUE...]: the sync-fork workflow for a push to BRANCH.
sync_dry() {
  local b=$1
  shift
  dry "$SF" "github.ref_name=$b" github.event.repository.default_branch=main \
    github.event.repository.name=r github.repository="$ORG/r" github.token=ghtoken \
    "github.sha=$(git -C "$ORGW" rev-parse HEAD)" secrets.FORK_SYNC_TOKEN=PUSH "$@"
}

# default branch push with the fork main and dev in place: dev is one commit past c1.
dev_fixture() {
  git -C "$ORGW" push -q "$REMOTE" "$C1:refs/heads/main"
  remote_own_commit dev
  DEV=$(remote_ref refs/heads/dev)
}

# ----- upstream-pr.yml -----

# upstream_dry [KEY=VALUE...]: the upstream-pr workflow for a push to dev in a fork of bot.
upstream_dry() {
  dry "$UF" github.event.repository.fork=true github.repository_owner=bot github.token=ghtoken \
    secrets.UPSTREAM_PR_TOKEN=PRTOKEN "$@"
}

# ----- upstream-pr: a dev that still holds accepted commits -----

UPSTREAM=$ORG/r

# repair_setup: dry_setup, then the world of the repair tests. ORGW is the organization repo (main:
# c1, c2); REMOTE is the fork (main and dev at c2, sharing the org objects); AG is the clone of the
# agent, on dev. The git calls of the action reach both repos through url.*.insteadOf (only local
# paths: an https request fails). No git identity is set, as on a runner. The stand-in gh answers
# only the calls of the contract (anything else is an error "no answer for"), from the real repos;
# the pull request lists come from STUB_OPEN and STUB_CLOSED (JSON; the closed query is filtered by
# its base=); compare gives the commits up to a sha that the fork still has. STUB_FAIL, a list of closed open
# fetch fetchorg fetchfork, makes that read fail. It logs "GH repo|pr|none ARGS" in
# $GHLOG (the token by name, never its value) and the pull requests it opens, one JSON line each,
# in $PRLOG. A git in $T/shim (used only by up_dry) logs "GIT token SUBCOMMAND ARGS" in $GITLOG,
# fails fetch, clone and ls-remote as STUB_FAIL says (fetchorg and fetchfork by the url), and, when
# UP_RACE is push or fetch, moves dev of the fork by one commit just before the first git call of
# that kind (the sha goes to $RACE_OUT).
repair_setup() {
  dry_setup "$FORK"
  AG=$T/agent
  CN=0
  mkdir -p "$T/work" "$T/shim"
  PRLOG=$T/prs
  GITLOG=$T/gitlog
  RACE_OUT=$T/race
  : >"$PRLOG"
  : >"$GITLOG"
  REAL_GIT=$(command -v git)
  PATCHLOG=$T/patches
  : >"$PATCHLOG"
  export DRY_CWD=$T/work GITHUB_REPOSITORY=$FORK STUB_UP=$UPSTREAM STUB_ORG=$ORGW PRLOG GITLOG \
    RACE_OUT REAL_GIT PATCHLOG
  unset STUB_OPEN STUB_CLOSED STUB_FAIL UP_RACE STUB_PR_TITLE STUB_PR_BODY STUB_PR_LAG STUB_PATCH_FAIL
  git -C "$ORGW" push -q "$REMOTE" "$C2:refs/heads/main"
  git clone -q "$ORGW" "$AG" 2>/dev/null
  git -C "$AG" switch -q -c dev "$C2"
  up_push
  cat >"$T/bin/gh" <<'SH'
#!/usr/bin/env bash
g() { "$REAL_GIT" "$@"; }
case "${GH_TOKEN:-}" in PRTOKEN) tok=pr ;; ghtoken) tok=repo ;; *) tok=none ;; esac
echo "GH $tok $*" >>"$GHLOG"
if [ "$1 ${2:-}" = "auth setup-git" ]; then
  [ "$tok" != none ] || exit 1
  exit 0
fi
if [ "$1" != api ]; then echo "gh: no answer for: $*" >&2; exit 99; fi
shift
path= jq= method=GET title= head= base= bodyf= bodyv= hasbody= hastitle= paginate= input=
while [ $# -gt 0 ]; do
  case $1 in
    --jq) jq=$2; shift ;;
    --paginate) paginate=1 ;;
    --input) input=$2; shift ;;
    -X) method=$2; shift ;;
    -f|-F)
      case $2 in
        title=*) title=${2#title=}; hastitle=1 ;; head=*) head=${2#head=} ;; base=*) base=${2#base=} ;;
        body=@*) bodyf=${2#body=@}; hasbody=1 ;;
        body=*) bodyv=${2#body=}; hasbody=1 ;;
      esac
      shift ;;
    -*) ;;
    *) [ -n "$path" ] || path=$1 ;;
  esac
  shift
done
fail() {
  [[ " ${STUB_FAIL:-} " != *" $1 "* ]] || { echo "gh: stub failure of $1 (HTTP 500)" >&2; exit 1; }
}
case "$tok $method $path" in
  "repo GET repos/$STUB_FORK") json='{"parent":{"full_name":"'"$STUB_UP"'"}}' ;;
  "pr GET repos/$STUB_UP") json='{"default_branch":"main"}' ;;
  "pr GET repos/$STUB_UP/pulls?state=open&head="*)
    fail open
    json=${STUB_OPEN:-[]}
    if [[ $path == *"&base="* ]]; then
      b=${path#*&base=}
      json=$(jq -c --arg b "${b%%&*}" 'map(select(.base.ref == $b))' <<<"$json")
    fi ;;
  "pr GET repos/$STUB_UP/pulls?state=closed"*head=*)
    fail closed
    json=${STUB_CLOSED:-[]}
    if [[ $path == *"&base="* ]]; then
      b=${path#*&base=}
      json=$(jq -c --arg b "${b%%&*}" 'map(select(.base.ref == $b))' <<<"$json")
    fi ;;
  "pr GET repos/$STUB_UP/pulls?state=closed"*) json=${STUB_CLOSED:-[]} ;;
  # The commits of an open pull request: main..dev of the fork, oldest first, in pages (30 by
  # default, or per_page; --paginate gives every page). STUB_PR_LAG=FILE holds a count: while it
  # is above 0, each read drops the last commit and lowers it (GitHub is slow to list a new push).
  "pr GET repos/$STUB_UP/pulls/"[0-9]*/commits*)
    all=$(g -C "$REMOTE" log --reverse --format='%H%x1f%P%x1f%B%x1e' \
      "$(g -C "$STUB_ORG" rev-parse refs/heads/main)..refs/heads/dev" \
      | jq -Rsc 'split("\u001e") | map(select(test("\\S")) | split("\u001f")
        | {sha: (.[0] | ltrimstr("\n")), parents: (.[1] | split(" ")),
          commit: {message: (.[2:] | join("\u001f") | sub("\n+$"; ""))}})')
    per=$(sed -n 's/.*per_page=\([0-9]*\).*/\1/p' <<<"$path")
    pg=$(sed -n 's/.*[?&]page=\([0-9]*\).*/\1/p' <<<"$path")
    per=${per:-30} pg=${pg:-1}
    if [ "$pg" = 1 ] || [ -n "$paginate" ]; then
      lag=$(cat "${STUB_PR_LAG:-/dev/null}" 2>/dev/null || echo 0)
      if [ "${lag:-0}" -gt 0 ]; then
        echo $((lag - 1)) >"$STUB_PR_LAG"
        all=$(jq -c '.[:-1]' <<<"$all")
      fi
    fi
    if [ -n "$paginate" ]; then
      pg=1
      while :; do
        json=$(jq -c --argjson p "$pg" --argjson n "$per" '.[($p - 1) * $n : $p * $n]' <<<"$all")
        [ "$json" != '[]' ] || exit 0
        if [ -n "$jq" ]; then printf '%s\n' "$json" | jq -r "$jq"; else printf '%s\n' "$json"; fi
        pg=$((pg + 1))
      done
    fi
    json=$(jq -c --argjson p "$pg" --argjson n "$per" '.[($p - 1) * $n : $p * $n]' <<<"$all") ;;
  # The commits of dev before the push, by their sha: what the fork still has, though no branch does.
  "pr GET repos/$STUB_UP/compare/main...bot:"*)
    old=${path#*...bot:}
    old=${old%%\?*}
    g -C "$REMOTE" cat-file -e "$old^{commit}" 2>/dev/null || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    json=$(g -C "$REMOTE" log --reverse --format='%H%x1f%P%x1f%B%x1e' \
      "$(g -C "$STUB_ORG" rev-parse refs/heads/main)..$old" \
      | jq -Rsc '{commits: (split("\u001e") | map(select(test("\\S")) | split("\u001f")
        | {sha: (.[0] | ltrimstr("\n")), parents: (.[1] | split(" ")),
          commit: {message: (.[2:] | join("\u001f") | sub("\n+$"; ""))}}))}') ;;
  # A pull request: its title and body come from STUB_PR_TITLE and STUB_PR_BODY (unset: null).
  "pr GET repos/$STUB_UP/pulls/"[0-9]*)
    bargs=(--argjson b null)
    [ -z "${STUB_PR_BODY+x}" ] || bargs=(--arg b "$STUB_PR_BODY")
    json=$(jq -nc --arg t "${STUB_PR_TITLE-}" "${bargs[@]}" \
      '{merged_by: {login: "maint"}, title: $t, body: $b}') ;;
  # PATCH of a pull request: one JSON line {number, title?, body?} in $PATCHLOG, whatever the
  # answer; STUB_PATCH_FAIL refuses it.
  "pr PATCH repos/$STUB_UP/pulls/"[0-9]*)
    if [ -n "$input" ]; then
      if [ "$input" = - ]; then cat; else cat "$input"; fi \
        | jq -c --argjson n "${path##*/}" '{number: $n} + .' >>"$PATCHLOG"
    else
      if [ -n "$bodyf" ]; then bodyv=$(cat "$bodyf"; echo x); bodyv=${bodyv%x}; fi
      jq -nc --argjson n "${path##*/}" --arg t "$title" --arg b "$bodyv" --arg ht "$hastitle" \
        --arg hb "$hasbody" '{number: $n} + (if $ht != "" then {title: $t} else {} end)
        + (if $hb != "" then {body: $b} else {} end)' >>"$PATCHLOG"
    fi
    [ -z "${STUB_PATCH_FAIL:-}" ] || { echo "gh: Validation Failed (HTTP 422)" >&2; exit 1; }
    json='{}' ;;
  "pr POST repos/$STUB_UP/pulls")
    n=$(($(wc -l <"$PRLOG") + 7))
    jq -nc --arg t "$title" --arg h "$head" --arg b "$base" --rawfile body "$bodyf" \
      '{title: $t, head: $h, base: $b, body: $body}' >>"$PRLOG" || exit 1
    json='{"number":'"$n"',"html_url":"https://github.com/'"$STUB_UP"'/pull/'"$n"'"}' ;;
  "pr POST repos/$STUB_UP/issues/"*/assignees) json='{"assignees":[]}' ;;
  "pr POST repos/$STUB_UP/pulls/"*/requested_reviewers) json='{"requested_reviewers":[]}' ;;
  *"GET repos/$STUB_FORK/git/matching-refs/heads/"*)
    name=${path#*/matching-refs/}
    json=$(g -C "$REMOTE" for-each-ref --format='%(refname) %(objectname)' "refs/$name" \
      | jq -R 'split(" ") | {ref: .[0], object: {sha: .[1]}}' | jq -s .) ;;
  *) echo "gh: no answer for: $tok $method $path" >&2; exit 99 ;;
esac
if [ -n "$jq" ]; then printf '%s\n' "$json" | jq -r "$jq"; else printf '%s\n' "$json"; fi
SH
  chmod +x "$T/bin/gh"
  cat >"$T/shim/git" <<'SH'
#!/usr/bin/env bash
sub=
skip=0
for a in "$@"; do
  if [ "$skip" = 1 ]; then skip=0; continue; fi
  case $a in -C|-c) skip=1 ;; -*) ;; *) sub=$a; break ;; esac
done
case "${GH_TOKEN:-}" in PRTOKEN) tok=pr ;; ghtoken) tok=repo ;; '') tok=none ;; *) tok=other ;; esac
echo "GIT $tok $sub $*" >>"$GITLOG"
case $sub in
  fetch|clone|ls-remote|pull)
    f=" ${STUB_FAIL:-} "
    if [[ $f == *" fetch "* ]] || { [[ $f == *" fetchorg "* ]] && [[ "$*" == *"github.com/$STUB_UP.git"* ]]; } \
      || { [[ $f == *" fetchfork "* ]] && [[ "$*" == *"github.com/$STUB_FORK.git"* ]]; }; then
      echo "fatal: stub cannot read" >&2
      exit 128
    fi ;;
esac
if [ "$sub" = "${UP_RACE:-none}" ] && [ ! -e "$RACE_OUT" ]; then
  d=$("$REAL_GIT" -C "$REMOTE" rev-parse refs/heads/dev)
  r=$(GIT_AUTHOR_NAME=r GIT_AUTHOR_EMAIL=r@example.org GIT_COMMITTER_NAME=r \
    GIT_COMMITTER_EMAIL=r@example.org "$REAL_GIT" -C "$REMOTE" commit-tree "$d^{tree}" -p "$d" -m race)
  "$REAL_GIT" -C "$REMOTE" update-ref refs/heads/dev "$r"
  echo "$r" >"$RACE_OUT"
fi
exec "$REAL_GIT" "$@"
SH
  chmod +x "$T/shim/git"
  export GIT_ALLOW_PROTOCOL=file GIT_CONFIG_COUNT=3 \
    GIT_CONFIG_KEY_0="url.$REMOTE.insteadOf" GIT_CONFIG_VALUE_0="https://github.com/$FORK.git" \
    GIT_CONFIG_KEY_1="url.$ORGW.insteadOf" GIT_CONFIG_VALUE_1="https://github.com/$UPSTREAM.git" \
    GIT_CONFIG_KEY_2=user.useConfigOnly GIT_CONFIG_VALUE_2=true
  unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
}

# up_dry [KEY=VALUE...]: the upstream-pr workflow with the git shim in front.
up_dry() { PATH="$T/shim:$PATH" upstream_dry "$@"; }

# with_id NAME CMD...: runs CMD as NAME, with a fixed date that rises by 1000 seconds at each call.
with_id() {
  local who=$1 e d
  shift
  CN=$((CN + 1))
  e=${who,,}@example.org
  d="$((1700000000 + CN * 1000)) +0000"
  GIT_AUTHOR_NAME=$who GIT_AUTHOR_EMAIL=$e GIT_AUTHOR_DATE=$d GIT_COMMITTER_NAME=$who \
    GIT_COMMITTER_EMAIL=$e GIT_COMMITTER_DATE=$d "$@"
}

# ucommit DIR NAME MESSAGE FILE LINE: a commit by NAME that adds LINE at the end of FILE.
ucommit() {
  mkdir -p "$(dirname "$1/$4")"
  echo "$5" >>"$1/$4"
  git -C "$1" add -A -- "$4"
  with_id "$2" git -C "$1" commit -qm "$3"
}

# up_push: the agent pushes dev to the fork (forced, a fixture).
up_push() { git -C "$AG" push -q "$REMOTE" +HEAD:refs/heads/dev; }

# closed_add NUMBER SHA yes|no [MERGE_SHA [BASE]]: puts a closed pull request of dev first in the
# list. A merged one has merged_at 2026-12-17T10:NN:00Z (NN = NUMBER, so a later number is newer),
# the merge_commit_sha MERGE_SHA, and the base BASE (main).
closed_add() {
  local m=null ms=null
  if [ "$3" = yes ]; then
    m=$(printf '"2026-12-17T10:%02d:00Z"' "$1")
    [ -z "${4:-}" ] || ms=$(printf '"%s"' "$4")
  fi
  STUB_CLOSED=$(jq -cn --argjson cur "${STUB_CLOSED:-[]}" --argjson n "$1" --arg s "$2" \
    --argjson m "$m" --argjson ms "$ms" --arg b "${5:-main}" '[{number: $n, merged_at: $m,
    merge_commit_sha: $ms, head: {sha: $s}, base: {ref: $b}}] + $cur')
  export STUB_CLOSED
}

# closed_oldest_first: reverses the closed list (a list in the wrong order).
closed_oldest_first() { STUB_CLOSED=$(jq -c reverse <<<"$STUB_CLOSED"); export STUB_CLOSED; }

# accept NUMBER [squash|ff|merge]: the agent pushes dev; the organization takes it as pull request
# NUMBER (a squash by default); sets ACC to the head of the pull request.
accept() {
  local n=$1 mode=${2:-squash}
  up_push
  ACC=$(git -C "$AG" rev-parse HEAD)
  git -C "$ORGW" fetch -q "$REMOTE" "refs/heads/dev:refs/pull/$n/head"
  case $mode in
    squash)
      with_id Maint git -C "$ORGW" merge -q --squash "refs/pull/$n/head"
      with_id Maint git -C "$ORGW" commit -qm "Squash $n" ;;
    ff) git -C "$ORGW" merge -q --ff-only "refs/pull/$n/head" ;;
    merge) with_id Maint git -C "$ORGW" merge -q --no-ff -m "Merge $n" "refs/pull/$n/head" ;;
  esac
  closed_add "$n" "$ACC" yes "$(org_main)"
}

# fork_main_follows: the fork main is the organization main (what the sync does).
fork_main_follows() { git -C "$ORGW" push -q "$REMOTE" main:refs/heads/main; }

# stale_base: two commits of the agent accepted as pull request 1 (a squash); the fork main is old.
stale_base() {
  ucommit "$AG" Ana "Add a1" a1.txt one
  ucommit "$AG" Ana "Add a2" a2.txt two
  accept 1
}

# real_case: stale_base, then one new commit "Fix B" on dev; sets OLD to dev.
real_case() {
  repair_setup
  stale_base
  ucommit "$AG" Ana "Fix B" b.txt b
  up_push
  OLD=$(up_dev)
}

up_dev() { git -C "$REMOTE" rev-parse -q --verify refs/heads/dev; }
org_main() { git -C "$ORGW" rev-parse refs/heads/main; }

# up_prs: how many pull requests the run opened.
up_prs() { wc -l <"$PRLOG" | tr -d ' '; }

# up_pr N FIELD: a field of the Nth pull request the run opened.
up_pr() { sed -n "${1}p" "$PRLOG" | jq -r ".$2"; }

# up_pushes: how many git pushes the run made.
up_pushes() { grep -c '^GIT [a-z]* push ' "$GITLOG" || true; }

# up_error WORD: the output has an ::error:: line that holds WORD.
up_error() { grep -F '::error::' "$T/out" | grep -Fqi -- "$1"; }

# up_ok: the stand-in had an answer for every call, and the run left nothing in RUNNER_TEMP.
up_ok() {
  ! grep -Fq 'no answer for' "$T/out" && [ "$(find "$RT" -mindepth 1 | wc -l)" = 0 ]
}

# up_untouched: dev is as it was (OLD), no git push, no pull request.
up_untouched() {
  req eq "$(up_dev)" "$OLD" && req eq "$(up_pushes)" 0 && req eq "$(up_prs)" 0 && req up_ok
}

# up_no_leak: the token values are in no output, call log, url, argument or file of the sandbox
# (the context file of the harness and the stand-ins themselves excepted).
up_no_leak() {
  ! grep -rFq --exclude=ctx.json --exclude-dir=bin --exclude-dir=shim -e PRTOKEN -e ghtoken "$T"
}

# ----- prumo.yml -----

# prumo_dry [KEY=VALUE...]: the dry run of the OLD action for a pull request in an org repo. It runs
# a copy of templates/workflows/prumo.yml in $T/prumo.yml, with the bot-flow action replaced by ./prumo.
prumo_dry() {
  sed -E 's#rolfsimoes/gh-bot-flow/prumo@v[0-9]+\.[0-9]+\.[0-9]+#./prumo#' \
    "$TWFDIR/prumo.yml" >"$T/prumo.yml"
  dry "$T/prumo.yml" github.event_name=pull_request github.event.pull_request.base.sha=basesha \
    "$@"
}

# prumo_check BODY: a .prumo/check with that shell body in the work tree of the dry run.
prumo_check() {
  mkdir -p "$ORGW/.prumo"
  printf '#!/bin/sh\n%s\n' "$1" >"$ORGW/.prumo/check"
  chmod +x "$ORGW/.prumo/check"
}

# ----- check.yml: the tag rule -----

# check_dry TREE_VERSION TAG [checkout]: the check.yml workflow for a release tag. The files of the
# release hold a VERSION file with the text TREE_VERSION: in the artifact mirror-tree, or, with
# `checkout`, in the work tree. python, make and shellcheck are stubs, so no network and no real
# checks; with MAKE_FAILS set, make fails. The prumo action is not run: its step is one printed line.
# Sets CHECK_WANT, the folder the prumo step must get (the tree folder, or the work tree of the run).
check_dry() {
  local ver=$1 tag=$2
  dry_setup "$FORK"
  printf '#!/bin/sh\nexit 0\n' >"$T/bin/python"
  if [ -n "${MAKE_FAILS:-}" ]; then
    printf '#!/bin/sh\necho "make $*"\nexit 1\n' >"$T/bin/make"
  else
    printf '#!/bin/sh\necho "make $*"\n' >"$T/bin/make"
  fi
  printf '#!/bin/sh\necho "shellcheck $*"\n' >"$T/bin/shellcheck"
  chmod +x "$T/bin/python" "$T/bin/make" "$T/bin/shellcheck"
  if [ "${3:-}" = checkout ]; then
    printf '%s\n' "$ver" >"$ORGW/VERSION"
    CHECK_WANT=${DRY_CWD:-$ORGW}
    dry "$CF" inputs.tree= "inputs.tag=$tag"
    return 0
  fi
  mkdir -p "$T/pk" "$RT/artifacts/mirror-tree"
  printf '%s\n' "$ver" >"$T/pk/VERSION"
  tar -C "$T/pk" -cf "$RT/artifacts/mirror-tree/tree.tar" .
  CHECK_WANT=$RT/check-tree
  dry "$CF" inputs.tree=mirror-tree "inputs.tag=$tag"
}

MTOKEN=FAKE-mirror-token-5f3a9c71
MOWNER=mowner

# ----- mirror.yml -----


# mirror_setup: dry_setup, then REMOTE is the mirror: a bare repo with no objects of its own, and
# a stub gh. The stub answers `api user` (login mowner, name Mirror Owner, email owner@example.org;
# STUB_NO_EMAIL and STUB_NO_NAME blank a field, STUB_REJECT fails; STUB_SETUP_FAIL fails setup-git) only when GH_TOKEN is set, and records
# `auth setup-git` with "token=set" or "token=unset"; it never records the token value. The URL
# of the mirror is redirected to the local bare repo. Every call is logged as "ARGV args
# token=set|". `release view` fails unless STUB_RELEASE_EXISTS is set; `release create` copies its
# --notes-file to $NOTES_OUT.
mirror_setup() {
  dry_setup "$MOWNER/r"
  rm -f "$REMOTE/objects/info/alternates"
  cat >"$T/bin/gh" <<'SH'
#!/usr/bin/env bash
echo "ARGV $* token=${GH_TOKEN:+set}" >>"$GHLOG"
case "$1 $2" in
  "api user")
    [ -n "${GH_TOKEN:-}" ] || exit 1
    [ -z "${STUB_REJECT:-}" ] || { echo "gh: Bad credentials (HTTP 401)" >&2; exit 1; }
    jq=
    shift 2
    while [ $# -gt 0 ]; do
      [ "$1" != --jq ] || jq=$2
      shift
    done
    json='{"login":"'"$STUB_OWNER"'","name":"Mirror Owner","email":"owner@example.org"}'
    [ -z "${STUB_NO_EMAIL:-}" ] || json='{"login":"'"$STUB_OWNER"'","name":"Mirror Owner","email":null}'
    [ -z "${STUB_NO_NAME:-}" ] || json=$(printf '%s' "$json" | jq -c '.name = null')
    if [ -n "$jq" ]; then printf '%s\n' "$json" | jq -r "$jq"; else printf '%s\n' "$json"; fi ;;
  # a repository: .full_name is the name asked for, or STUB_FULL_NAME (the address of a moved
  # project leads to another repository); STUB_REPO_ERR: GitHub cannot show it.
  "api repos/"*)
    [ -n "${GH_TOKEN:-}" ] || exit 1
    [ -z "${STUB_REPO_ERR:-}" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    jq=
    p=$2
    shift 2
    while [ $# -gt 0 ]; do
      [ "$1" != --jq ] || jq=$2
      shift
    done
    json=$(jq -nc --arg n "${STUB_FULL_NAME:-${p#repos/}}" '{full_name: $n}')
    if [ -n "$jq" ]; then printf '%s\n' "$json" | jq -r "$jq"; else printf '%s\n' "$json"; fi ;;
  "auth setup-git")
    [ -n "${GH_TOKEN:-}" ] || exit 1
    [ -z "${STUB_SETUP_FAIL:-}" ] || { echo "gh: setup-git failed" >&2; exit 1; } ;;
  "release view")
    [ -n "${GH_TOKEN:-}" ] || exit 1
    [ -n "${STUB_RELEASE_EXISTS:-}" ] || exit 1 ;;
  "release create")
    [ -n "${GH_TOKEN:-}" ] || exit 1
    prev=
    for a in "$@"; do
      [ "$prev" != --notes-file ] || cp "$a" "$NOTES_OUT"
      prev=$a
    done ;;
  *) exit 98 ;;
esac
SH
  chmod +x "$T/bin/gh"
  export NOTES_OUT=$T/notes-copy GITHUB_REPOSITORY=$ORG/r
  # the checkout of the real job has origin/<default branch> at the tip
  git -C "$ORGW" update-ref refs/remotes/origin/main "$C2"
  # only local paths: any https access fails at once, never reaching a real host
  export GIT_ALLOW_PROTOCOL=file
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$REMOTE.insteadOf"
  export GIT_CONFIG_VALUE_0="https://github.com/$MOWNER/r.git"
}

# mirror_dry NAME SHA [KEY=VALUE...]: the mirror workflow for a push of the tag NAME at SHA (the
# commit of the tag); default branch main.
mirror_dry() {
  local name=$1 sha=$2
  shift 2
  dry "$MF" check.result=success github.ref_type=tag "github.ref_name=$name" "github.sha=$sha" \
    github.event.repository.default_branch=main github.event.repository.name=r \
    github.repository="$ORG/r" secrets.MIRROR_TOKEN="$MTOKEN" "$@"
}

# the token value is nowhere: not in the gh calls, not in any file of the sandbox (the context
# file of the harness excepted).
no_token_leak() {
  ! grep -rFq --exclude=ctx.json -- "$MTOKEN" "$T"
}

# mirror_refs: every ref of the mirror with its object.
mirror_refs() { git -C "$REMOTE" for-each-ref --format='%(refname) %(objectname)'; }

# org_tree REV: the tree of a commit of the org work tree.
org_tree() { git -C "$ORGW" rev-parse "$1^{tree}"; }

# mirror_ident REV: author and committer of a mirror commit.
mirror_ident() { git -C "$REMOTE" log -1 --format='%an <%ae>|%cn <%ce>' "$1"; }

# no_org_commit: none of the org commits is an object of the mirror.
no_org_commit() {
  local c
  for c in "$@"; do
    ! git -C "$REMOTE" cat-file -e "$c" 2>/dev/null || return 1
  done
}

# mirror_seed BRANCH: a commit with an empty tree (no org objects) on BRANCH of the mirror; sets SEED.
mirror_seed() {
  local tr
  tr=$(git -C "$REMOTE" mktree </dev/null)
  SEED=$(git -C "$REMOTE" commit-tree "$tr" -m seed)
  git -C "$REMOTE" update-ref "refs/heads/$1" "$SEED"
}

# mirror_hook MODE: a hook in the mirror; a pre-receive hook counts its calls in $HOOK_CNT.
#   tags      an update hook (per ref) that refuses refs/tags/*; the other refs pass
#   always    refuses every push
#   once      on the first call moves $HOOK_BRANCH by one commit (a race), then refuses
#   released  on the first call writes the release itself, branch and tag v0.1.0 with the tree
#             $HOOK_TREE (an object the mirror already has), then refuses: the server took it,
#             the client saw a failure
mirror_hook() {
  export HOOK_CNT=$T/hookcount HOOK_BRANCH=main HOOK_MODE=$1
  : >"$HOOK_CNT"
  if [ "$1" = tags ]; then
    # shellcheck disable=SC2016
    printf '#!/bin/sh\ncase $1 in refs/tags/*) echo "hook: no tags" >&2; exit 1 ;; esac\nexit 0\n' \
      >"$REMOTE/hooks/update"
    chmod +x "$REMOTE/hooks/update"
    return 0
  fi
  cat >"$REMOTE/hooks/pre-receive" <<'H'
#!/bin/sh
n=$(wc -l <"$HOOK_CNT")
echo x >>"$HOOK_CNT"
case $HOOK_MODE in
  always) echo "hook: refused" >&2; exit 1 ;;
  once)
    [ "$n" -eq 0 ] || exit 0
    unset GIT_QUARANTINE_PATH GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
    tip=$(git rev-parse -q --verify "refs/heads/$HOOK_BRANCH")
    tr=$(git mktree </dev/null)
    c=$(git commit-tree "$tr" -p "$tip" -m moved)
    git update-ref "refs/heads/$HOOK_BRANCH" "$c"
    echo "hook: moved" >&2
    exit 1 ;;
  released)
    [ "$n" -eq 0 ] || exit 0
    unset GIT_QUARANTINE_PATH GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
    c=$(git commit-tree "$HOOK_TREE" -m "Release v0.1.0")
    git update-ref "refs/heads/$HOOK_BRANCH" "$c"
    git update-ref refs/tags/v0.1.0 "$c"
    echo "hook: released" >&2
    exit 1 ;;
esac
H
  chmod +x "$REMOTE/hooks/pre-receive"
}

# mirror_has_tree_of REV: the mirror gets the tree of an org commit as an unreferenced object, and
# HOOK_TREE names it. No org commit is stored.
mirror_has_tree_of() {
  local c
  c=$(git -C "$ORGW" commit-tree "$(org_tree "$1")" -m t)
  git -C "$ORGW" push -q "$REMOTE" "$c:refs/heads/tmp"
  git -C "$REMOTE" update-ref -d refs/heads/tmp
  HOOK_TREE=$(org_tree "$1")
  export HOOK_TREE
}

hook_calls() { wc -l <"$HOOK_CNT" | tr -d ' '; }

LEFT_OUT="AGENTS.md CLAUDE.md llms.txt docs/AGENTS.md sub/deep/CLAUDE.md sub/llms.txt
.github/workflows/sync-fork.yml .github/workflows/upstream-pr.yml .github/workflows/mirror.yml .github/workflows/prumo.yml
.github/dependabot.yml .prumo/prumo.toml .prumo/tests/x.py"
KEPT="README.md src/app.py NOTAGENTS.md AGENTS.md.bak docs/llms.txt.old docs/readme.md
.prumo.toml .github/workflows/release.yml .github/workflows/ci.yml .github/workflows/check.yml .github/workflows/prumo.yaml .github/workflows/prumo-x.yml ci/prumo.yml .github/dependabot.yaml agents.md claude.md LLMS.TXT pkg/.prumo/x"
LEFT_OUT_RE='(^|/)(AGENTS\.md|CLAUDE\.md|llms\.txt)$|^\.github/workflows/(sync-fork|upstream-pr|mirror|prumo)\.yml$|^\.github/dependabot\.yml$|^\.prumo/'

# ----- mirror.yml: files left out of the mirror -----


# flow_commit WHICH: a commit on main with the files of WHICH (left, kept, both), each file with
# its own content; sets C3 and moves origin/main to it.
flow_commit() {
  local which=$1 p
  if [ "$which" != kept ]; then
    for p in $LEFT_OUT; do mkdir -p "$ORGW/$(dirname "$p")"; echo "content of $p" >"$ORGW/$p"; done
  fi
  if [ "$which" != left ]; then
    for p in $KEPT; do mkdir -p "$ORGW/$(dirname "$p")"; echo "content of $p" >"$ORGW/$p"; done
  fi
  git -C "$ORGW" add -A
  git -C "$ORGW" commit -qm c3
  C3=$(git -C "$ORGW" rev-parse HEAD)
  git -C "$ORGW" update-ref refs/remotes/origin/main "$C3"
}

# mirror_files REV: the files of REV in the mirror.
mirror_files() { git -C "$REMOTE" ls-tree -r --name-only "$1"; }

# odd_commit EXCLUDED KEPT: a commit on main with these paths (one per line), each with its own
# content; sets C3 and moves origin/main to it.
odd_commit() {
  local p
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    mkdir -p "$ORGW/$(dirname "$p")"
    echo "content of $p" >"$ORGW/$p"
  done <<<"$1
$2"
  git -C "$ORGW" add -A
  git -C "$ORGW" commit -qm c3
  C3=$(git -C "$ORGW" rev-parse HEAD)
  git -C "$ORGW" update-ref refs/remotes/origin/main "$C3"
}

# odd_check EXCLUDED KEPT: the mirror of that commit has no EXCLUDED path and every KEPT path with
# its content.
odd_check() {
  dry_can_run || return 1
  mirror_setup
  odd_commit "$1" "$2"
  git -C "$ORGW" tag v0.1.0 "$C3"
  mirror_dry v0.1.0 "$C3"
  req eq "$RC" 0 || return 1
  local p
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if git -C "$REMOTE" ls-tree -r --name-only -z main | tr '\0' '\n' | grep -Fxq -- "$p"; then
      echo "# left in the mirror: $p" >&2
      return 1
    fi
  done <<<"$1"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    req eq "$(git -C "$REMOTE" show "main:$p" 2>/dev/null)" "content of $p" || return 1
  done <<<"$2"
  req no_token_leak
}

# ----- mirror.yml v7: dry runs of the three jobs -----

# job_pos NAME: the line number of "[dry] job NAME: ran" in the output.
job_pos() { grep -nF "[dry] job $1: ran" "$T/out" | head -n 1 | cut -d: -f1; }

# ----- mirror.yml v7: tree, check, mirror -----

# mirror_jobs_py CODE: runs python CODE with `d` = the parsed mirror.yml and `jobs` = its jobs.
mirror_jobs_py() {
  need_pyyaml || return 1
  python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
jobs = d["jobs"]
def needs(j):
    n = jobs[j].get("needs") or []
    return [n] if isinstance(n, str) else n
exec(sys.argv[2])' "$MF" "$1"
}

# The action folders and the templates are release files: only the left-out list is dropped.
ACTION_PATHS="sync-fork/action.yml
upstream-pr/action.yml
prumo/action.yml
mirror-tree/action.yml
mirror-push/action.yml
templates/workflows/sync-fork.yml
templates/workflows/upstream-pr.yml
templates/workflows/mirror.yml
templates/workflows/prumo.yml
templates/dependabot.yml"

# ----- mirror.yml v9: tag rule, release notes, draft release -----

# tag_case NEW EARLIER...: the org has the tags EARLIER at the first commit and NEW at the second
# (the tip of the default branch); runs the mirror workflow for NEW.
tag_case() {
  local new=$1 t
  shift
  mirror_setup
  for t in "$@"; do git -C "$ORGW" tag "$t" "$C1"; done
  git -C "$ORGW" tag "$new" "$C2"
  mirror_dry "$new" "$C2"
}

# tag_ok NEW EARLIER...: the tag is accepted and mirrored as a release.
tag_ok() {
  tag_case "$@"
  req eq "$RC" 0 && req eq "$(remote_ref "refs/tags/$1")" "$(remote_ref refs/heads/main)" \
    && req grep -Fq '[dry] job mirror: ran' "$T/out" && req no_token_leak
}

# tag_bad NEW EARLIER...: the tag is refused before anything reaches the mirror.
tag_bad() {
  tag_case "$@"
  req test "$RC" -ne 0 && req grep -Fq '::error::' "$T/out" && req eq "$(mirror_refs | wc -l)" 0 \
    && ! grep -Fq '[dry] job check: ran' "$T/out" && ! grep -Fq '[dry] job mirror: ran' "$T/out" \
    && ! grep -Fq 'release' "$GHLOG" && req test ! -e "$NOTES_OUT" && req no_token_leak
}

# git_notes_commits: main gets four commits after c2, with squash-like titles, and one merge
# whose side commit must not show in a first-parent log; origin/main moves to the tip.
notes_commits() {
  git -C "$ORGW" commit -q --allow-empty -m 'feat: add x (#7)'
  git -C "$ORGW" commit -q --allow-empty -m 'fix: y (+1 more) (#8)'
  git -C "$ORGW" commit -q --allow-empty -m 'docs: z'
  git -C "$ORGW" checkout -q -b side
  git -C "$ORGW" commit -q --allow-empty -m 'side: hidden'
  git -C "$ORGW" checkout -q main
  git -C "$ORGW" merge -q --no-ff side -m 'feat: merged (+2 more) (#9)'
  git -C "$ORGW" commit -q --allow-empty -m 'fix: a (#1) b (#10)'
  git -C "$ORGW" update-ref refs/remotes/origin/main HEAD
}

NOTES_EXPECTED='- fix: a (#1) b
- feat: merged
- docs: z
- fix: y
- feat: add x'

# check_repo DIR...: runs the script under test; sets RC and $T/out.
check_repo() {
  RC=0
  bash "$ROOT/tests/check-repo.sh" "$@" >"$T/out" 2>&1 || RC=$?
}

# repo_sample: a conforming repo in $T/repo: the callers of templates/workflows, check.yml, the template
# dependabot.yml, a root AGENTS.md with the section. Fails when a template is missing.
repo_sample() {
  R=$T/repo
  mkdir -p "$R/.github/workflows" "$R/src"
  cp "${ALL_TPL[@]}" "$R/.github/workflows/" || return 1
  printf 'name: Check\n' >"$R/.github/workflows/check.yml"
  cp "$TDEP" "$R/.github/dependabot.yml"
  # the root AGENTS.md holds the section of the template; a missing template gives a text that cannot match
  {
    printf '# Agent rules\n\n'
    cat "$ROOT/templates/agents-section.md" 2>/dev/null ||
      printf '<!-- bot-flow -->\nthe template is missing\n<!-- /bot-flow -->\n'
  } >"$R/AGENTS.md"
  echo hi >"$R/README.md"
  echo x >"$R/src/app.py"
  git -C "$R" init -q
  repo_track
}

# repo_track: adds every file of $R (ignored ones too) to the git index, so they are tracked.
repo_track() { git -C "$R" add -Af; }

# repo_tag TAG [FILE...]: every bot-flow ref of the callers FILEs (all four by default) gets the tag TAG.
repo_tag() {
  local tag=$1 f
  shift
  [ $# -gt 0 ] || set -- sync-fork.yml upstream-pr.yml mirror.yml prumo.yml
  for f in "$@"; do
    sed -i -E "s#(rolfsimoes/gh-bot-flow/[a-z-]+)@v[0-9]+\.[0-9]+\.[0-9]+#\1@v$tag#" "$R/.github/workflows/$f"
  done
}

# repo_first_line TEXT: the first line of every caller of the repo $R becomes TEXT.
repo_first_line() {
  local f
  for f in sync-fork.yml upstream-pr.yml mirror.yml prumo.yml; do
    sed -i "1s/.*/$1/" "$R/.github/workflows/$f"
  done
}

# repo_new_model [TAG [SUFFIX]]: the repo $R moves to the new model of prumo: a .prumo.toml at the top
# and a prumo.yml that calls rolfsimoes/prumo/check@TAG (default v0.12.0) in a uses: line, then SUFFIX.
# Its check.yml calls the same action.
# shellcheck disable=SC2016
repo_new_model() {
  printf 'language = "bash"\nrules = ["R18"]\n' >"$R/.prumo.toml"
  cat >"$R/.github/workflows/prumo.yml" <<EOF
name: Prumo

on:
  pull_request:

permissions:
  contents: read

jobs:
  prumo:
    runs-on: ubuntu-latest
    steps:
      - name: Run the prumo checks
        uses: rolfsimoes/prumo/check@${1:-v0.12.0}${2:-}
        with:
          base-sha: \${{ github.event.pull_request.base.sha }}
EOF
  printf '%s\n' 'name: Check' 'on:' '  workflow_call:' 'jobs:' '  check:' '    runs-on: ubuntu-latest' \
    '    steps:' '      - run: make check' '      - name: Run the prumo checks' \
    '        uses: rolfsimoes/prumo/check@v0.12.0' '        with:' '          release: true' \
    '          tag: ${{ inputs.tag }}' '      - run: echo done' >"$R/.github/workflows/check.yml"
  repo_track
}

# step_script WHICH: the run text of one step of prumo.yml: "language" (id language) or
# "check" (the step whose name has .prumo/check).
step_script() {
  python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
for s in d["runs"]["steps"]:
    if (sys.argv[2] == "language" and s.get("id") == "language") or (
        sys.argv[2] == "check" and ".prumo/check" in str(s.get("name", ""))):
        print(s["run"])
        break
else:
    sys.exit(1)' "$ACT_PF" "$1"
}

# prumo_run NAME SETUP-CMD: runs the run block of prumo.yml in a fresh dir; sets RC and $T/out.
prumo_run() {
  local d=$T/$1
  mkdir -p "$d"
  step_script check >"$T/step.sh"
  (cd "$d" && eval "$2") || return 1
  RC=0
  (cd "$d" && bash -e "$T/step.sh") >"$T/out" 2>&1 || RC=$?
}

# lang_run NAME SETUP-CMD: runs the language step in a fresh dir; sets RC, $T/out, LANG_OUT.
lang_run() {
  local d=$T/$1
  RC=1
  LANG_OUT=
  mkdir -p "$d"
  step_script language >"$T/lang.sh" || { echo "# no step with id language" >&2; return 0; }
  (cd "$d" && eval "$2") || return 1
  RC=0
  (cd "$d" && GITHUB_OUTPUT="$d/gho" && : >"$GITHUB_OUTPUT" && export GITHUB_OUTPUT \
    && bash -e "$T/lang.sh") >"$T/out" 2>&1 || RC=$?
  LANG_OUT=$(grep '^language=' "$d/gho" 2>/dev/null | tail -n 1)
  LANG_OUT=${LANG_OUT#language=}
}

# pyyaml_stub OKFLAG: a python3 stub. `import yaml` works once $T/installed exists; `-m pip install`
# is logged in $T/pip.log and creates it unless STUB_PIP_FAIL is set.
pyyaml_stub() {
  cat >"$T/bin/python3" <<'SH'
#!/bin/sh
case "$*" in
  *"import yaml"*) [ -e "$T_STATE/installed" ]; exit $? ;;
  *"-m pip"*)
    echo "$*" >>"$T_STATE/pip.log"
    [ -z "${STUB_PIP_FAIL:-}" ] || exit 1
    : >"$T_STATE/installed"
    exit 0 ;;
esac
exit 0
SH
  chmod +x "$T/bin/python3"
  export T_STATE=$T
}

# mirror_dropped: reads paths (one per line) and prints those the mirror leaves out. This is a copy
# of the case of mirror-tree/action.yml; the next test keeps the two equal.
mirror_dropped() {
  local path
  while IFS= read -r path; do
    case "$path" in
      .prumo/*) printf '%s\n' "$path"; continue ;;
    esac
    case "${path##*/}" in
      AGENTS.md|CLAUDE.md|llms.txt) printf '%s\n' "$path" ;;
      *)
        case "$path" in
          .github/workflows/sync-fork.yml|.github/workflows/upstream-pr.yml|.github/workflows/mirror.yml|.github/workflows/prumo.yml|.github/dependabot.yml) printf '%s\n' "$path" ;;
        esac
        ;;
    esac
  done
}

# tree_paths: the files of the work tree, one path per line, without .git and .worktrees.
tree_paths() {
  (cd "$ROOT" && find . \( -name .git -o -name .worktrees \) -prune -o -type f -print | sed 's|^\./||' | sort)
}

# main SUITE_FILE: runs every t_ function defined in SUITE_FILE, one subshell each, and prints TAP.
# A check that exits 77 is skipped only in a nested run (BOT_FLOW_NESTED set); otherwise it fails.
# Returns 1 when a check fails.
main() {
  local suite=$1 n=0 failed=0 f name errf rc
  errf=$(mktemp)
  local -a fns
  mapfile -t fns < <(grep -o '^t_[a-z0-9_]*' "$suite")
  for f in "${fns[@]}"; do
    n=$((n + 1))
    name=${f#t_}
    name=${name//_/ }
    rc=0
    ( set +e; "$f" ) >/dev/null 2>"$errf" || rc=$?
    if [ "$rc" -eq 0 ]; then
      echo "ok $n - $name"
    elif [ "$rc" -eq 77 ] && [ -n "${BOT_FLOW_NESTED:-}" ]; then
      echo "ok $n - $name # SKIP nested run"
    else
      echo "not ok $n - $name"
      sed 's/^/# /' "$errf" | head -n 8
      failed=$((failed + 1))
    fi
  done
  rm -f "$errf"
  echo "1..$n"
  if [ "$failed" -gt 0 ]; then
    echo "# $failed of $n failed"
    return 1
  fi
  return 0
}
