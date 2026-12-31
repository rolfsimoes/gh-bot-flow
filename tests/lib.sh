#!/usr/bin/env bash
# Shared code of the suites: paths, helpers, dry-run harness, runner.
# tests/run.sh and .prumo/tests/test_flow.sh source it. It runs nothing.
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
# UF is gone: a test says so.
ALL_WF=("$SF" "$MF" "$PF")
# The actions: one folder each. The workflows above are the callers.
ACT_SF=$ROOT/sync-fork/action.yml
ACT_MT=$ROOT/mirror-tree/action.yml
ACT_MP=$ROOT/mirror-push/action.yml
ACT_DL=$ROOT/deliver/action.yml
# The commands follow and clean, run by the action sync-fork.
BK=$ROOT/commands/back.sh
ALL_ACT=("$ACT_SF" "$ACT_MT" "$ACT_MP" "$ACT_DL")
# The caller of deliver in this repo. It runs in the fork.
DLF=$WFDIR/bot-flow-deliver.yml
# The callers for other repos.
TWFDIR=$ROOT/templates/workflows
ALL_TPL=(
  "$TWFDIR/sync-fork.yml"
  "$TWFDIR/mirror.yml"
  "$TWFDIR/bot-flow-deliver.yml"
)
DEP=$ROOT/.github/dependabot.yml
TDEP=$ROOT/templates/dependabot.yml

VERSION=$(tr -d '[:space:]' <"$ROOT/VERSION")
ORG=acme-org

# ensure_pyyaml: installs a pinned PyYAML when python3 cannot import it.
# Fails when it still cannot. Installs nothing when the import works.
ensure_pyyaml() {
  python3 -c 'import yaml' 2>/dev/null && return 0
  python3 -m pip install --quiet PyYAML==6.0.2 >&2 || true
  python3 -c 'import yaml' 2>/dev/null && return 0
  echo "PyYAML is missing and could not be installed:" \
    "python3 -m pip install PyYAML==6.0.2 failed" >&2
  return 1
}

# ---------- helpers ----------

# Fresh sandbox per check. Runs inside the check's subshell.
setup() {
  # a second setup drops the earlier sandbox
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

# job_if_lines FILE: the indented `if:` lines (job or step level). A value
# folded with `>-` is joined into one line, as YAML reads it.
job_if_lines() {
  awk '
    function indent(s) { match(s, /^ */); return RLENGTH }
    blk && indent($0) > bi { line = line " " substr($0, indent($0) + 1)
      next }
    blk { print line; blk = 0 }
    /^[[:space:]]+if:[[:space:]]*>-?[[:space:]]*$/ { blk = 1
      bi = indent($0); line = substr($0, 1, bi) "if:"; next }
    /^[[:space:]]+if:/ { print }
    END { if (blk) print line }' "$1"
}

# join_lines: joins each line that ends with a backslash to the next one,
# as bash reads it: with one space, or with none when the next line starts
# at column 0 (a string that goes on).
join_lines() {
  awk '{
    while (/\\$/ && (getline nxt) > 0) {
      sub(/\\$/, "")
      if (nxt ~ /^[[:space:]]/) {
        sub(/[[:space:]]+$/, ""); sub(/^[[:space:]]+/, "", nxt)
        $0 = $0 " " nxt
      } else $0 = $0 nxt
    }
    print
  }'
}

# run_blocks FILE: the text of every `run:` (a block or a one-line value).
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
    }' "$1" | join_lines
}

# top_permissions FILE: the lines under `permissions:`, without spaces.
top_permissions() {
  awk '/^permissions:/ { on = 1; next }
    on && /^[[:space:]]+[^[:space:]]/ { print; next }
    on { exit }' "$1" | tr -d ' '
}

# acts_exist: the action files exist.
acts_exist() {
  local f
  for f in "${ALL_ACT[@]}"; do
    req test -f "$f" || return 1
  done
}

# tpls_exist: the templates of the callers exist.
tpls_exist() {
  local f
  for f in "${ALL_TPL[@]}"; do
    req test -f "$f" || return 1
  done
}

# mir_runs: the left-out script, then the run blocks of the mirror actions.
mir_runs() {
  [ ! -f "$ROOT/mirror-tree/public-files.sh" ] \
    || join_lines <"$ROOT/mirror-tree/public-files.sh"
  run_blocks "$ACT_MT"
  run_blocks "$ACT_MP"
}

# yaml_py FILE CODE [ARG...]: runs python CODE with `d` = the parsed FILE.
# The ARGs are sys.argv[3:]. Fails when PyYAML is missing.
yaml_py() {
  need_pyyaml || return 1
  python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
exec(sys.argv[2])' "$@"
}

# ---------- dry runs of the workflow run blocks ----------

# DRY_PY runs the jobs of a workflow in `needs` order, the steps in order.
# `${{ }}` and `if:` go through a small evaluator over a JSON context.
# Context keys are dotted names, for example secrets.X.
# Also read: steps.ID.outputs.NAME (current scope), inputs.NAME (workflow
# or running action), needs.JOB.outputs.NAME, needs.JOB.result.
# A context key needs.JOB.outputs.NAME replaces the real output.
# A job is skipped when a needed job did not succeed (unless its `if:` has
# always()) or its `if:` is false.
# A job with `uses:` is a stub: its result is the key JOB.result
# (default success).
# A failed step stops the job, except steps with always().
# A step `uses: ./DIR` runs DIR/action.yml from the context key root:
# `with:` and the defaults make the inputs, its steps run in a scope of
# their own, its `outputs:` become the outputs of the calling step.
# Artifact actions use folders in $RUNNER_TEMP/artifacts/NAME.
# Other `uses:` steps are skipped. One of another repository prints
# "[dry] uses NAME@REF with KEY=VALUE ..." (values evaluated; `env.NAME`
# comes from GITHUB_ENV).
# GITHUB_OUTPUT and GITHUB_ENV work per step.
# The exit code is the first failure.
# Each job prints "[dry] job NAME: ran" or "skipped".
# Each local action prints "[dry] action ./DIR: ran".
read -r -d '' DRY_PY <<'PY'
import glob, json, os, re, shutil, subprocess, sys, tempfile
import yaml
wf, ctxp = sys.argv[1], sys.argv[2]
ctx = json.load(open(ctxp))
doc = yaml.safe_load(open(wf))
jobs = doc['jobs']
RT = os.environ['RUNNER_TEMP']
ROOT = ctx.get('root') or os.path.dirname(
    os.path.dirname(os.path.dirname(os.path.abspath(wf))))
results, jouts, genv = {}, {}, {}
SC = {'steps': {}, 'inputs': None, 'apath': ''}
first = [0]
cur_ok = [True]
DEFAULTS = {'github.event.repository.owner.type': 'Organization'}

def val(name):
    m = re.fullmatch(r"needs\.([\w-]+)\.outputs\.([\w-]+)", name)
    if m:
        if name in ctx:
            return ctx[name]
        return jouts.get((m.group(1), m.group(2)), '')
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
    return {'always': True, 'success': cur_ok[0],
            'failure': not cur_ok[0], 'cancelled': False}[name]

TOK = re.compile(
    r"\s*(?:('[^']*')|(&&)|(\|\|)|(==)|(!=)|(!)|([()])"
    r"|([A-Za-z_]\w*)\(\)|([A-Za-z_][\w.\-]*))")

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
    return re.sub(r"\$\{\{(.*?)\}\}",
                  lambda m: tostr(ev(m.group(1))), tostr(v))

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
            pat = p if os.path.isabs(p) else os.path.join(ctx['cwd'], p)
            for g in glob.glob(pat):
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
    ins = {k: sub((v or {}).get('default', ''))
           for k, v in (act.get('inputs') or {}).items()}
    ins.update(w)
    saved = dict(SC)
    SC.update(steps={}, inputs=ins, apath=os.path.dirname(path))
    print('[dry] action %s: ran' % u)
    rc = run_steps(act['runs']['steps'], {})
    outs = {k: sub((v or {}).get('value', ''))
            for k, v in (act.get('outputs') or {}).items()}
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
            elif u.startswith(('actions/upload-artifact@',
                               'actions/download-artifact@')):
                r = artifact(step, w)
            else:
                r = 0
                if not u.startswith('./'):
                    kv = ' '.join('%s=%s' % x for x in w.items())
                    print('[dry] uses ' + u + (' with ' + kv if w else ''))
            failed = failed or r
            continue
        if 'run' not in step:
            continue
        # The dry run has its own work tree and no CHECK_DIR.
        env = {k: v for k, v in os.environ.items() if k != 'CHECK_DIR'}
        env['GITHUB_WORKSPACE'] = ctx['cwd']
        if SC['apath']:
            env['GITHUB_ACTION_PATH'] = SC['apath']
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
        r = subprocess.run(
            ['bash', '--noprofile', '--norc', '-eo', 'pipefail', '-c',
             step['run']],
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
    ok = all(results.get(n) == 'success' for n in needs)
    if not cond(job.get('if'), ok):
        results[name] = 'skipped'
        print('[dry] job %s: skipped' % name)
        return
    SC.update(steps={}, inputs=None)
    genv.clear()
    if 'uses' in job:
        w = {k: sub(v) for k, v in (job.get('with') or {}).items()}
        results[name] = ctx.get(name + '.result', 'success')
        print('[dry] job %s: ran uses %s with %s' % (
            name, job['uses'], ' '.join('%s=%s' % kv for kv in w.items())))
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

# need_pyyaml: fails, with a message, when python3 cannot import PyYAML.
# A check that needs it fails then. It never passes without running.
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

# dry_setup OWNER/NAME: sets up the world of a dry run.
#   - ORGW: the org work tree (main: c1, c2).
#   - REMOTE: an empty bare repo, the fork. It shares the org objects.
#   - a stub gh and a fresh RUNNER_TEMP.
# The stub logs "GH fork|repo|none|other ARGS" in $GHLOG, never a token.
# For the token PUSH (logged "fork") it answers: `api user`, the fork
# refs (matching-refs, PATCH, GraphQL updateRefs), `auth setup-git`.
# For PUSH and ghtoken (logged "repo") it answers the pull request lists.
# A list is filtered by the head= and base= of its query: an entry with no
# head.ref is from dev, one with no base.ref is into the base asked for.
# STUB_OPEN and STUB_CLOSED are the lists (JSON).
# STUB_FAIL (open closed readdev) makes that read fail. readdev is the
# read of the fork branch dev.
# A call with no answer fails with "no answer for".
dry_setup() {
  setup
  unset GIT_CONFIG_COUNT
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t
  export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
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
  export RUNNER_TEMP=$RT STUB_OWNER=${1%%/*} STUB_FORK=$1 REMOTE
  export T_LAG=$T/lag
  # shellcheck disable=SC2016
  printf '#!/bin/sh\necho "SLEEP $*" >>"$GHLOG"\n' >"$T/bin/sleep"
  chmod +x "$T/bin/sleep"
  GHLOG=$T/ghlog
  : >"$GHLOG"
  export GHLOG
  cat >"$T/bin/gh" <<'SH'
#!/usr/bin/env bash
case "${GH_TOKEN:-}" in
  PUSH) tok=fork ;;
  ghtoken) tok=repo ;;
  '') tok=none ;;
  *) tok=other ;;
esac
echo "GH $tok $*" >>"$GHLOG"
if [ "$1 ${2:-}" = "auth setup-git" ]; then
  [ "$tok" != none ] || exit 1
  exit 0
fi
[ "$1" = api ] || exit 98
shift
path= jq= method=GET sha= force= gquery= gid= gname= gbefore= gafter=
zero=0000000000000000000000000000000000000000
while [ $# -gt 0 ]; do
  case $1 in
    --jq) jq=$2; shift ;;
    -X) method=$2; shift ;;
    -f|-F)
      case $2 in
        sha=*) sha=${2#sha=} ;;
        force=*) force=${2#force=} ;;
        query=*) gquery=${2#query=} ;;
        id=*) gid=${2#id=} ;;
        name=*) gname=${2#name=} ;;
        before=*) gbefore=${2#before=} ;;
        after=*) gafter=${2#after=} ;;
      esac
      shift ;;
    -*) ;;
    *) [ -n "$path" ] || path=$1 ;;
  esac
  shift
done
refs="repos/$STUB_FORK/git"
# filt JSON: the pull requests that the head= and base= of the query keep.
filt() {
  local j=$1 h b
  h=$(sed -n 's/.*[?&]head=\([^&]*\).*/\1/p' <<<"$path")
  b=$(sed -n 's/.*[?&]base=\([^&]*\).*/\1/p' <<<"$path")
  h=${h//%3A/:}
  if [ -n "$h" ]; then
    j=$(jq -c --arg h "${h#*:}" \
      'map(select((.head.ref // "deliver/dev") == $h))' <<<"$j")
  fi
  if [ -n "$b" ]; then
    j=$(jq -c --arg b "$b" 'map(select((.base.ref // $b) == $b))' <<<"$j")
  fi
  printf '%s\n' "$j"
}
fail() {
  [[ " ${STUB_FAIL:-} " != *" $1 "* ]] || {
    echo "gh: stub failure of $1 (HTTP 500)" >&2
    exit 1
  }
}
gqlfail() {
  echo "gh: Something went wrong while executing your query." \
    "(HTTP 200)" >&2
  exit 1
}
gqlok() {
  printf '%s\n' '{"data":{"updateRefs":{"clientMutationId":null}}}'
}
case "$tok $method $path" in
  "fork GET user") json='{"login":"'"$STUB_OWNER"'"}' ;;
  "fork GET repos/$STUB_FORK") json='{"node_id":"R_kgDOstub"}' ;;
  # GraphQL updateRefs: moves the ref only when it is at `before`.
  # A commit the fork lacks, or a rewind without force, is an error.
  # STUB_DEV_AT_UPDATE: a push to dev that lands when the update is asked.
  # STUB_DEV_ERR: the update of dev is refused.
  "fork "*" graphql")
    if [ "$gname" = refs/heads/dev ] && [ -n "${STUB_DEV_AT_UPDATE:-}" ]
    then
      git -C "$REMOTE" update-ref refs/heads/dev "$STUB_DEV_AT_UPDATE"
    fi
    if [ -n "${STUB_FORK_GONE:-}" ]; then
      touch "$T_LAG.gone"
      echo "gh: Server Error" >&2
      exit 1
    fi
    if [ "$gname" = refs/heads/dev ] && [ -n "${STUB_DEV_ERR:-}" ]; then
      echo "gh: $STUB_DEV_ERR" >&2; exit 1
    fi
    old=$(git -C "$REMOTE" rev-parse -q --verify "$gname" 2>/dev/null) \
      || old=
    # The mark refs/bot-flow-return/NAME: STUB_FAIL marker refuses it.
    # A new one is made from zeros.
    if [[ $gname == refs/bot-flow-return/* ]]; then
      [[ " ${STUB_FAIL:-} " != *" marker "* ]] || gqlfail
      if [ -z "$old" ] && [ "$gbefore" = "$zero" ]; then
        git -C "$REMOTE" update-ref "$gname" "$gafter"
        gqlok
        exit 0
      fi
    fi
    ok=1
    # An afterOid of zeros deletes the ref, only when it is at `before`.
    if [[ $gquery == *updateRefs* ]] && [ "$gafter" = "$zero" ]; then
      [ "$gid" = R_kgDOstub ] && [ -n "$old" ] && [ "$old" = "$gbefore" ] \
        && { [[ $gname == refs/heads/* ]] \
          || [[ $gname == refs/bot-flow-return/* ]]; } \
        && [ "$gname" != refs/heads/main ] \
        || gqlfail
      git -C "$REMOTE" update-ref -d "$gname"
      gqlok
      exit 0
    fi
    [[ $gquery == *updateRefs* ]] && [ "$gid" = R_kgDOstub ] \
      && [ -n "$old" ] && [ "$old" = "$gbefore" ] \
      && git -C "$REMOTE" cat-file -e "$gafter^{commit}" 2>/dev/null \
      && { [[ $gquery == *"force:true"* ]] \
        || git -C "$REMOTE" merge-base --is-ancestor "$old" "$gafter"; } \
      || ok=
    [ -n "$ok" ] || gqlfail
    git -C "$REMOTE" update-ref "$gname" "$gafter"
    json='{"data":{"updateRefs":{"clientMutationId":null}}}' ;;
  # STUB_FORK_GONE: the update of dev fails, then dev cannot be read.
  "fork GET $refs/matching-refs/"*)
    if [ -e "$T_LAG.gone" ]; then echo "gh: Server Error" >&2; exit 1; fi
    name=${path#"$refs/matching-refs/"}
    [ "$name" != heads/dev ] || fail readdev
    json=$(git -C "$REMOTE" for-each-ref \
      --format='%(refname) %(objectname)' "refs/$name" \
      | jq -R 'split(" ") | {ref: .[0], object: {sha: .[1]}}' | jq -s .)
    # STUB_DEV_PUSH: a push to dev that lands right after dev was read.
    if [ "$name" = heads/dev ] && [ -n "${STUB_DEV_PUSH:-}" ]; then
      git -C "$REMOTE" update-ref refs/heads/dev "$STUB_DEV_PUSH"
    fi ;;
  "fork PATCH $refs/refs/heads/"*)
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
    if [ "$force" != true ] \
      && ! git -C "$REMOTE" merge-base --is-ancestor "$old" "$sha"; then
      echo "gh: Update is not a fast forward (HTTP 422)" >&2; exit 1
    fi
    git -C "$REMOTE" update-ref "$ref" "$sha"
    json='{}' ;;
  "repo GET "*state=open*|"fork GET "*state=open*)
    fail open
    json=$(filt "${STUB_OPEN:-[]}") ;;
  "repo GET "*state=closed*|"fork GET "*state=closed*)
    fail closed
    json=$(filt "${STUB_CLOSED:-[]}")
    if [[ $path == *"per_page=1" ]]; then
      json=$(jq -c '.[:1]' <<<"$json")
    fi ;;
  *) echo "gh: Bad credentials (HTTP 401):" \
       "no answer for $tok $method $path" >&2
     exit 1 ;;
esac
if [ -n "$jq" ]; then
  printf '%s\n' "$json" | jq -r "$jq"
else
  printf '%s\n' "$json"
fi
SH
  chmod +x "$T/bin/gh"
}

# dry FILE KEY=VALUE...: runs the workflow with that context.
# The repo root for `uses: ./DIR` is this repo. The steps run in $DRY_CWD,
# default the org work tree. Sets RC and $T/out.
dry() {
  local f=$1
  shift
  jq -n --arg cwd "${DRY_CWD:-$ORGW}" --arg root "$ROOT" \
    '$ARGS.positional
    | map(capture("^(?<k>[^=]+)=(?<v>.*)$") | {(.k): .v})
    | add + {cwd: $cwd, root: $root}' --args "$@" >"$T/ctx.json"
  RC=0
  python3 -I -c "$DRY_PY" "$f" "$T/ctx.json" >"$T/out" 2>&1 || RC=$?
}

remote_ref() {
  git -C "$REMOTE" rev-parse -q --verify "$1" 2>/dev/null || true
}

rt_files() { find "$RT" -type f | wc -l; }

rt_files_no_artifacts() {
  find "$RT" -path "$RT/artifacts" -prune -o -type f -print | wc -l
}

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
  # git reaches the local repos only (the replay tests set their own)
  if [ -z "${GIT_CONFIG_COUNT:-}" ]; then
    export GIT_ALLOW_PROTOCOL=file GIT_CONFIG_COUNT=2
    export GIT_CONFIG_KEY_0="url.$REMOTE.insteadOf"
    export GIT_CONFIG_VALUE_0="https://github.com/$FORK.git"
    export GIT_CONFIG_KEY_1="url.$ORGW.insteadOf"
    export GIT_CONFIG_VALUE_1="https://github.com/$ORG/r.git"
  fi
  dry "$SF" "github.ref_name=$b" github.event.repository.default_branch=main \
    github.event.repository.name=r github.repository="$ORG/r" \
    github.token=ghtoken "github.sha=$(git -C "$ORGW" rev-parse HEAD)" \
    secrets.FORK_SYNC_TOKEN=PUSH "$@"
}

# default branch push, fork main and dev in place: dev is one commit past c1.
dev_fixture() {
  git -C "$ORGW" push -q "$REMOTE" "$C1:refs/heads/main"
  remote_own_commit dev
  DEV=$(remote_ref refs/heads/dev)
}

# ----- sync-fork: a dev that still holds accepted commits -----

UPSTREAM=$ORG/r

# repair_setup: dry_setup, then the world of the replay tests.
#   - ORGW: the org repo (main: c1, c2).
#   - REMOTE: the fork (main and dev at c2, sharing the org objects).
#   - AG: the clone of the agent, on dev.
# git reaches both repos through url.*.insteadOf (local paths only).
# No git identity is set, as on a runner. gh is the stub of dry_setup.
# STUB_FAIL, a list of closed open fetch fetchorg fetchfork, makes that
# read fail (the last three through the git shim).
# The shim in $T/shim (used only by up_dry) logs "GIT token SUBCOMMAND ARGS"
# in $GITLOG (the token by name, never its value). It fails fetch, clone
# and ls-remote as STUB_FAIL says (fetchorg and fetchfork by the url).
# When UP_RACE is push or fetch, it moves dev of the fork by one commit
# before the first git call of that kind (the sha goes to $RACE_OUT).
repair_setup() {
  dry_setup "$FORK"
  AG=$T/agent
  CN=0
  mkdir -p "$T/work" "$T/shim"
  GITLOG=$T/gitlog
  RACE_OUT=$T/race
  : >"$GITLOG"
  REAL_GIT=$(command -v git)
  export DRY_CWD=$T/work GITLOG RACE_OUT REAL_GIT
  unset STUB_OPEN STUB_CLOSED STUB_FAIL UP_RACE
  git -C "$ORGW" push -q "$REMOTE" "$C2:refs/heads/main"
  git clone -q "$ORGW" "$AG" 2>/dev/null
  git -C "$AG" switch -q -c dev "$C2"
  up_push
  cat >"$T/shim/git" <<'SH'
#!/usr/bin/env bash
sub=
skip=0
for a in "$@"; do
  if [ "$skip" = 1 ]; then skip=0; continue; fi
  case $a in -C|-c) skip=1 ;; -*) ;; *) sub=$a; break ;; esac
done
case "${GH_TOKEN:-}" in
  PUSH) tok=fork ;;
  ghtoken) tok=repo ;;
  '') tok=none ;;
  *) tok=other ;;
esac
echo "GIT $tok $sub $*" >>"$GITLOG"
case $sub in
  fetch|clone|ls-remote|pull)
    f=" ${STUB_FAIL:-} "
    if [[ $f == *" fetch "* ]] \
      || { [[ $f == *" fetchorg "* ]] \
        && [[ "$*" == *"github.com/$UPSTREAM.git"* ]]; } \
      || { [[ $f == *" fetchfork "* ]] \
        && [[ "$*" == *"github.com/$FORK.git"* ]]; }; then
      echo "fatal: stub cannot read" >&2
      exit 128
    fi ;;
esac
if [ "$sub" = "${UP_RACE:-none}" ] && [ ! -e "$RACE_OUT" ]; then
  d=$("$REAL_GIT" -C "$REMOTE" rev-parse refs/heads/dev)
  r=$(GIT_AUTHOR_NAME=r GIT_AUTHOR_EMAIL=r@example.org \
    GIT_COMMITTER_NAME=r GIT_COMMITTER_EMAIL=r@example.org \
    "$REAL_GIT" -C "$REMOTE" commit-tree "$d^{tree}" -p "$d" -m race)
  "$REAL_GIT" -C "$REMOTE" update-ref refs/heads/dev "$r"
  echo "$r" >"$RACE_OUT"
fi
exec "$REAL_GIT" "$@"
SH
  chmod +x "$T/shim/git"
  export UPSTREAM FORK
  export GIT_ALLOW_PROTOCOL=file GIT_CONFIG_COUNT=3
  export GIT_CONFIG_KEY_0="url.$REMOTE.insteadOf"
  export GIT_CONFIG_VALUE_0="https://github.com/$FORK.git"
  export GIT_CONFIG_KEY_1="url.$ORGW.insteadOf"
  export GIT_CONFIG_VALUE_1="https://github.com/$UPSTREAM.git"
  export GIT_CONFIG_KEY_2=user.useConfigOnly GIT_CONFIG_VALUE_2=true
  unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL
  unset GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
}

# up_dry [KEY=VALUE...]: the sync-fork workflow for a push to main, with
# the git shim in front.
up_dry() { PATH="$T/shim:$PATH" sync_dry main "$@"; }

# with_id NAME CMD...: runs CMD as NAME, with a fixed date that rises by
# 1000 seconds at each call.
with_id() {
  local who=$1 e d
  shift
  CN=$((CN + 1))
  e=${who,,}@example.org
  d="$((1700000000 + CN * 1000)) +0000"
  GIT_AUTHOR_NAME=$who GIT_AUTHOR_EMAIL=$e GIT_AUTHOR_DATE=$d \
    GIT_COMMITTER_NAME=$who GIT_COMMITTER_EMAIL=$e GIT_COMMITTER_DATE=$d "$@"
}

# ucommit DIR NAME MESSAGE FILE LINE: a commit by NAME that adds LINE at
# the end of FILE.
ucommit() {
  mkdir -p "$(dirname "$1/$4")"
  echo "$5" >>"$1/$4"
  git -C "$1" add -A -- "$4"
  with_id "$2" git -C "$1" commit -qm "$3"
}

# up_push: the agent pushes dev to the fork (forced, a fixture).
up_push() { git -C "$AG" push -q "$REMOTE" +HEAD:refs/heads/dev; }

# closed_add NUMBER SHA yes|no [MERGE_SHA [BASE [REF]]]: puts a closed pull
# request first in the list.
# A merged one has merged_at 2026-12-17T10:NN:00Z (NN = NUMBER, so a later
# number is newer), merge_commit_sha MERGE_SHA, base BASE (main) and head
# branch REF (deliver/dev).
closed_add() {
  local m=null ms=null
  if [ "$3" = yes ]; then
    m=$(printf '"2026-12-17T10:%02d:00Z"' "$1")
    [ -z "${4:-}" ] || ms=$(printf '"%s"' "$4")
  fi
  STUB_CLOSED=$(jq -cn --argjson cur "${STUB_CLOSED:-[]}" --argjson n "$1" \
    --arg s "$2" --argjson m "$m" --argjson ms "$ms" \
    --arg b "${5:-main}" --arg r "${6:-deliver/dev}" \
    '[{number: $n, merged_at: $m, merge_commit_sha: $ms,
    head: {sha: $s, ref: $r}, base: {ref: $b}}] + $cur')
  export STUB_CLOSED
}

# open_add NUMBER REF [BASE]: puts an open pull request from the branch REF
# into BASE (main) first.
open_add() {
  STUB_OPEN=$(jq -cn --argjson cur "${STUB_OPEN:-[]}" --argjson n "$1" \
    --arg r "$2" --arg b "${3:-main}" \
    '[{number: $n, head: {ref: $r}, base: {ref: $b}}] + $cur')
  export STUB_OPEN
}

# closed_oldest_first: reverses the closed list (a list in the wrong order).
closed_oldest_first() {
  STUB_CLOSED=$(jq -c reverse <<<"$STUB_CLOSED")
  export STUB_CLOSED
}

# accept NUMBER [squash|ff|merge [REF]]: the agent pushes dev. The org takes
# it as pull request NUMBER from the branch REF (deliver/dev), a squash by
# default. Sets ACC to its head.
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
    merge)
      with_id Maint git -C "$ORGW" merge -q --no-ff -m "Merge $n" \
        "refs/pull/$n/head" ;;
  esac
  closed_add "$n" "$ACC" yes "$(org_main)" main "${3:-deliver/dev}"
}

# fork_main_follows: the fork main is the org main (what the sync does).
fork_main_follows() { git -C "$ORGW" push -q "$REMOTE" main:refs/heads/main; }

# stale_base [REF]: two commits of the agent accepted as pull request 1 (a
# squash) from the branch REF (dev). The fork main is old.
stale_base() {
  ucommit "$AG" Ana "Add a1" a1.txt one
  ucommit "$AG" Ana "Add a2" a2.txt two
  accept 1 squash "${1:-deliver/dev}"
}

# real_case [REF]: stale_base, then one new commit "Fix B" on dev.
# Sets OLD to dev.
real_case() {
  repair_setup
  stale_base "${1:-deliver/dev}"
  ucommit "$AG" Ana "Fix B" b.txt b
  up_push
  OLD=$(up_dev)
}

up_dev() { git -C "$REMOTE" rev-parse -q --verify refs/heads/dev; }
org_main() { git -C "$ORGW" rev-parse refs/heads/main; }

# main_synced: the main branch of the fork is the main branch of the org.
main_synced() { [ "$(remote_ref refs/heads/main)" = "$(org_main)" ]; }

# up_pushes: how many git pushes the run made.
up_pushes() { grep -c '^GIT [a-z]* push ' "$GITLOG" || true; }

# up_error WORD: the output has an ::error:: line that holds WORD.
up_error() { grep -F '::error::' "$T/out" | grep -Fqi -- "$1"; }

# up_warned WORD: the output has the ::warning:: of a dev that was not
# changed, with WORD in it.
up_warned() {
  grep -F '::warning::dev holds accepted commits, and ' "$T/out" \
    | grep -Fq -- "$1" \
    && grep -F '::warning::' "$T/out" | grep -Fq 'It was not changed.'
}

# up_ok: the stub had an answer for every call, and the run left nothing
# in RUNNER_TEMP.
up_ok() {
  ! grep -Fq 'no answer for' "$T/out" \
    && [ "$(find "$RT" -mindepth 1 | wc -l)" = 0 ]
}

# up_untouched: dev is as it was (OLD), no git push, the fork main follows
# the org.
up_untouched() {
  req eq "$(up_dev)" "$OLD" && req eq "$(up_pushes)" 0 \
    && req main_synced && req up_ok
}

# up_no_leak: the token values are in no output, call log, url, argument
# or file of the sandbox (the context file and the stubs excepted).
up_no_leak() {
  ! grep -rFqw --exclude=ctx.json --exclude-dir=bin --exclude-dir=shim \
    --exclude-dir=hooks -e PUSH -e ghtoken "$T"
}

# ----- check.yml: the tag rule -----

# check_dry TREE_VERSION TAG [checkout]: the check.yml workflow for a
# release tag.
# The release files hold a VERSION file with the text TREE_VERSION: in the
# artifact mirror-tree or, with `checkout`, in the work tree.
# python, make and shellcheck are stubs: no network, no real checks.
# With MAKE_FAILS set, make fails.
# The prumo action does not run: its step is one printed line.
# Sets CHECK_WANT, the folder the prumo step must get (the tree folder, or
# the work tree of the run).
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

# mirror_setup: dry_setup, then REMOTE is the mirror: a bare repo with no
# objects of its own, and a stub gh.
# The stub answers `api user` (login mowner, name Mirror Owner, email
# owner@example.org) only when GH_TOKEN is set.
#   STUB_NO_EMAIL, STUB_NO_NAME  blank a field
#   STUB_REJECT                  `api user` fails
#   STUB_SETUP_FAIL              `auth setup-git` fails
# It records `auth setup-git` with "token=set" or "token=unset", never the
# token value.
# The URL of the mirror is redirected to the local bare repo.
# Every call is logged as "ARGV args token=set|".
# `release view` fails unless STUB_RELEASE_EXISTS is set.
# `release create` copies its --notes-file to $NOTES_OUT.
mirror_setup() {
  dry_setup "$MOWNER/r"
  rm -f "$REMOTE/objects/info/alternates"
  cat >"$T/bin/gh" <<'SH'
#!/usr/bin/env bash
echo "ARGV $* token=${GH_TOKEN:+set}" >>"$GHLOG"
case "$1 $2" in
  "api user")
    [ -n "${GH_TOKEN:-}" ] || exit 1
    [ -z "${STUB_REJECT:-}" ] || {
      echo "gh: Bad credentials (HTTP 401)" >&2
      exit 1
    }
    jq=
    shift 2
    while [ $# -gt 0 ]; do
      [ "$1" != --jq ] || jq=$2
      shift
    done
    json='{"login":"'"$STUB_OWNER"'","name":"Mirror Owner",'
    json=$json'"email":"owner@example.org"}'
    [ -z "${STUB_NO_EMAIL:-}" ] || {
      json='{"login":"'"$STUB_OWNER"'","name":"Mirror Owner",'
      json=$json'"email":null}'
    }
    [ -z "${STUB_NO_NAME:-}" ] \
      || json=$(printf '%s' "$json" | jq -c '.name = null')
    if [ -n "$jq" ]; then
      printf '%s\n' "$json" | jq -r "$jq"
    else
      printf '%s\n' "$json"
    fi ;;
  # a repository: .full_name is the name asked for, or STUB_FULL_NAME (the
  # address of a moved project leads to another repository).
  # STUB_REPO_ERR: GitHub cannot show it.
  "api repos/"*)
    [ -n "${GH_TOKEN:-}" ] || exit 1
    [ -z "${STUB_REPO_ERR:-}" ] || {
      echo "gh: Not Found (HTTP 404)" >&2
      exit 1
    }
    jq=
    p=$2
    shift 2
    while [ $# -gt 0 ]; do
      [ "$1" != --jq ] || jq=$2
      shift
    done
    json=$(jq -nc --arg n "${STUB_FULL_NAME:-${p#repos/}}" \
      '{full_name: $n}')
    if [ -n "$jq" ]; then
      printf '%s\n' "$json" | jq -r "$jq"
    else
      printf '%s\n' "$json"
    fi ;;
  "auth setup-git")
    [ -n "${GH_TOKEN:-}" ] || exit 1
    [ -z "${STUB_SETUP_FAIL:-}" ] || {
      echo "gh: setup-git failed" >&2
      exit 1
    } ;;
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
  # the real job has origin/<default branch> at the tip
  git -C "$ORGW" update-ref refs/remotes/origin/main "$C2"
  # local paths only: any https access fails at once
  export GIT_ALLOW_PROTOCOL=file
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$REMOTE.insteadOf"
  export GIT_CONFIG_VALUE_0="https://github.com/$MOWNER/r.git"
}

# mirror_dry NAME SHA [KEY=VALUE...]: the mirror workflow for a push of the
# tag NAME at SHA (the commit of the tag). Default branch main.
mirror_dry() {
  local name=$1 sha=$2
  shift 2
  dry "$MF" check.result=success github.ref_type=tag \
    "github.ref_name=$name" "github.sha=$sha" \
    github.event.repository.default_branch=main \
    github.event.repository.name=r github.repository="$ORG/r" \
    secrets.MIRROR_TOKEN="$MTOKEN" "$@"
}

# the token value is nowhere: not in the gh calls, not in any file of the
# sandbox (the context file excepted).
no_token_leak() {
  ! grep -rFq --exclude=ctx.json -- "$MTOKEN" "$T"
}

# mirror_refs: every ref of the mirror with its object.
mirror_refs() {
  git -C "$REMOTE" for-each-ref --format='%(refname) %(objectname)'
}

# org_tree REV: the tree of a commit of the org work tree.
org_tree() { git -C "$ORGW" rev-parse "$1^{tree}"; }

# mirror_ident REV: author and committer of a mirror commit.
mirror_ident() {
  git -C "$REMOTE" log -1 --format='%an <%ae>|%cn <%ce>' "$1"
}

# no_org_commit: none of the org commits is an object of the mirror.
no_org_commit() {
  local c
  for c in "$@"; do
    ! git -C "$REMOTE" cat-file -e "$c" 2>/dev/null || return 1
  done
}

# mirror_seed BRANCH: a commit with an empty tree (no org objects) on
# BRANCH of the mirror. Sets SEED.
mirror_seed() {
  local tr
  tr=$(git -C "$REMOTE" mktree </dev/null)
  SEED=$(git -C "$REMOTE" commit-tree "$tr" -m seed)
  git -C "$REMOTE" update-ref "refs/heads/$1" "$SEED"
}

# mirror_hook MODE: a hook in the mirror. A pre-receive hook counts its
# calls in $HOOK_CNT.
#   tags      an update hook (per ref) that refuses refs/tags/*
#   always    refuses every push
#   once      on the first call moves $HOOK_BRANCH by one commit (a
#             race), then refuses
#   released  on the first call writes the release itself, branch and
#             tag v0.1.0 with the tree $HOOK_TREE (an object the mirror
#             already has), then refuses: the server took it, the client
#             saw a failure
mirror_hook() {
  export HOOK_CNT=$T/hookcount HOOK_BRANCH=main HOOK_MODE=$1
  : >"$HOOK_CNT"
  if [ "$1" = tags ]; then
    # shellcheck disable=SC2016
    printf '%s\n' '#!/bin/sh' \
      'case $1 in refs/tags/*) echo "hook: no tags" >&2; exit 1 ;; esac' \
      'exit 0' >"$REMOTE/hooks/update"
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
    unset GIT_QUARANTINE_PATH GIT_OBJECT_DIRECTORY
    unset GIT_ALTERNATE_OBJECT_DIRECTORIES
    tip=$(git rev-parse -q --verify "refs/heads/$HOOK_BRANCH")
    tr=$(git mktree </dev/null)
    c=$(git commit-tree "$tr" -p "$tip" -m moved)
    git update-ref "refs/heads/$HOOK_BRANCH" "$c"
    echo "hook: moved" >&2
    exit 1 ;;
  released)
    [ "$n" -eq 0 ] || exit 0
    unset GIT_QUARANTINE_PATH GIT_OBJECT_DIRECTORY
    unset GIT_ALTERNATE_OBJECT_DIRECTORIES
    c=$(git commit-tree "$HOOK_TREE" -m "Release v0.1.0")
    git update-ref "refs/heads/$HOOK_BRANCH" "$c"
    git update-ref refs/tags/v0.1.0 "$c"
    echo "hook: released" >&2
    exit 1 ;;
esac
H
  chmod +x "$REMOTE/hooks/pre-receive"
}

# mirror_has_tree_of REV: the mirror gets the tree of an org commit as an
# unreferenced object, and HOOK_TREE names it. No org commit is stored.
mirror_has_tree_of() {
  local c
  c=$(git -C "$ORGW" commit-tree "$(org_tree "$1")" -m t)
  git -C "$ORGW" push -q "$REMOTE" "$c:refs/heads/tmp"
  git -C "$REMOTE" update-ref -d refs/heads/tmp
  HOOK_TREE=$(org_tree "$1")
  export HOOK_TREE
}

hook_calls() { wc -l <"$HOOK_CNT" | tr -d ' '; }

LEFT_OUT="AGENTS.md CLAUDE.md llms.txt docs/AGENTS.md sub/deep/CLAUDE.md
sub/llms.txt
.github/workflows/sync-fork.yml .github/workflows/upstream-pr.yml
.github/workflows/mirror.yml .github/workflows/prumo.yml
.github/dependabot.yml .github/bot-flow.toml .prumo/prumo.toml
.prumo/tests/x.py"
KEPT="README.md src/app.py NOTAGENTS.md AGENTS.md.bak docs/llms.txt.old
docs/readme.md .prumo.toml .github/workflows/release.yml
.github/workflows/ci.yml .github/workflows/check.yml
.github/workflows/prumo.yaml .github/workflows/prumo-x.yml ci/prumo.yml
.github/dependabot.yaml agents.md claude.md LLMS.TXT pkg/.prumo/x
sub/.github/bot-flow.toml defaults.toml"
LEFT_OUT_RE='(^|/)(AGENTS\.md|CLAUDE\.md|llms\.txt)$'
LEFT_OUT_RE=$LEFT_OUT_RE'|^\.github/workflows/'
LEFT_OUT_RE=$LEFT_OUT_RE'(sync-fork|upstream-pr|mirror|prumo)\.yml$'
LEFT_OUT_RE=$LEFT_OUT_RE'|^\.github/dependabot\.yml$'
LEFT_OUT_RE=$LEFT_OUT_RE'|^\.github/bot-flow\.toml$|^\.prumo/'

# ----- mirror.yml: files left out of the mirror -----

# flow_commit WHICH: a commit on main with the files of WHICH (left, kept,
# both), each file with its own content. Sets C3 and moves origin/main to it.
flow_commit() {
  local which=$1 p
  if [ "$which" != kept ]; then
    for p in $LEFT_OUT; do
      mkdir -p "$ORGW/$(dirname "$p")"
      echo "content of $p" >"$ORGW/$p"
    done
  fi
  if [ "$which" != left ]; then
    for p in $KEPT; do
      mkdir -p "$ORGW/$(dirname "$p")"
      echo "content of $p" >"$ORGW/$p"
    done
  fi
  git -C "$ORGW" add -A
  git -C "$ORGW" commit -qm c3
  C3=$(git -C "$ORGW" rev-parse HEAD)
  git -C "$ORGW" update-ref refs/remotes/origin/main "$C3"
}

# mirror_files REV: the files of REV in the mirror.
mirror_files() { git -C "$REMOTE" ls-tree -r --name-only "$1"; }

# odd_commit EXCLUDED KEPT: a commit on main with these paths (one per
# line), each with its own content. Sets C3 and moves origin/main to it.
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

# odd_check EXCLUDED KEPT: the mirror of that commit has no EXCLUDED path
# and every KEPT path with its content.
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
    if git -C "$REMOTE" ls-tree -r --name-only -z main \
      | tr '\0' '\n' | grep -Fxq -- "$p"; then
      echo "# left in the mirror: $p" >&2
      return 1
    fi
  done <<<"$1"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    req eq "$(git -C "$REMOTE" show "main:$p" 2>/dev/null)" \
      "content of $p" || return 1
  done <<<"$2"
  req no_token_leak
}

# ----- mirror.yml v7: dry runs of the three jobs -----

# job_pos NAME: the line number of "[dry] job NAME: ran" in the output.
job_pos() {
  grep -nF "[dry] job $1: ran" "$T/out" | head -n 1 | cut -d: -f1
}

# ----- mirror.yml v7: tree, check, mirror -----

# mirror_jobs_py CODE: runs python CODE with `d` = the parsed mirror.yml
# and `jobs` = its jobs.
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

# The action folders and the templates are release files: only the
# left-out list is dropped.
ACTION_PATHS="sync-fork/action.yml
upstream-pr/action.yml
prumo/action.yml
mirror-tree/action.yml
mirror-push/action.yml
deliver/action.yml
templates/workflows/sync-fork.yml
templates/workflows/mirror.yml
templates/workflows/prumo.yml
templates/workflows/bot-flow-deliver.yml
templates/dependabot.yml
mirror-tree/public-files.sh"

# ----- mirror.yml v9: tag rule, release notes, draft release -----

# tag_case NEW EARLIER...: the org has the tags EARLIER at the first commit
# and NEW at the second (the tip of the default branch). Runs the mirror
# workflow for NEW.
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
  req eq "$RC" 0 \
    && req eq "$(remote_ref "refs/tags/$1")" "$(remote_ref refs/heads/main)" \
    && req grep -Fq '[dry] job mirror: ran' "$T/out" && req no_token_leak
}

# tag_bad NEW EARLIER...: the tag is refused before anything reaches the
# mirror.
tag_bad() {
  tag_case "$@"
  req test "$RC" -ne 0 && req grep -Fq '::error::' "$T/out" \
    && req eq "$(mirror_refs | wc -l)" 0 \
    && ! grep -Fq '[dry] job check: ran' "$T/out" \
    && ! grep -Fq '[dry] job mirror: ran' "$T/out" \
    && ! grep -Fq 'release' "$GHLOG" && req test ! -e "$NOTES_OUT" \
    && req no_token_leak
}

# notes_commits: main gets four commits after c2, with squash-like titles,
# and one merge whose side commit must not show in a first-parent log.
# origin/main moves to the tip.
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

# check_repo DIR...: runs the script under test. Sets RC and $T/out.
check_repo() {
  RC=0
  bash "$ROOT/tests/check-repo.sh" "$@" >"$T/out" 2>&1 || RC=$?
}

# repo_sample: a conforming repo in $T/repo: the callers of
# templates/workflows, check.yml, the template dependabot.yml, a root
# AGENTS.md with the section. Fails when a template is missing.
repo_sample() {
  R=$T/repo
  mkdir -p "$R/.github/workflows" "$R/src"
  cp "${ALL_TPL[@]}" "$R/.github/workflows/" || return 1
  printf 'name: Check\n' >"$R/.github/workflows/check.yml"
  cp "$TDEP" "$R/.github/dependabot.yml"
  # the root AGENTS.md holds the template section. A missing template
  # gives a text that cannot match.
  {
    printf '# Agent rules\n\n'
    cat "$ROOT/templates/agents-section.md" 2>/dev/null \
      || printf '%s\n' '<!-- bot-flow -->' 'the template is missing' \
        '<!-- /bot-flow -->'
  } >"$R/AGENTS.md"
  echo hi >"$R/README.md"
  echo x >"$R/src/app.py"
  git -C "$R" init -q
  repo_track
}

# repo_track: adds every file of $R (ignored ones too) to the git index.
repo_track() { git -C "$R" add -Af; }

# repo_tag TAG [FILE...]: every bot-flow ref of the callers FILEs (all
# three by default) gets the tag TAG.
repo_tag() {
  local tag=$1 f pat
  shift
  [ $# -gt 0 ] || set -- sync-fork.yml mirror.yml bot-flow-deliver.yml
  pat='(rolfsimoes/gh-bot-flow/[a-z-]+)@v[0-9]+\.[0-9]+\.[0-9]+'
  for f in "$@"; do
    sed -i -E "s#$pat#\1@v$tag#" "$R/.github/workflows/$f"
  done
}

# repo_first_line TEXT: the first line of every caller of $R becomes TEXT.
repo_first_line() {
  local f
  for f in sync-fork.yml mirror.yml bot-flow-deliver.yml; do
    sed -i "1s/.*/$1/" "$R/.github/workflows/$f"
  done
}

# repo_new_model [TAG [SUFFIX]]: the repo $R moves to the new model of
# prumo: a .prumo.toml at the top and a prumo.yml that calls
# rolfsimoes/prumo/check@TAG (default v0.12.0) in a uses: line, then
# SUFFIX. Its check.yml calls the same action.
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
  printf '%s\n' 'name: Check' 'on:' '  workflow_call:' 'jobs:' \
    '  check:' '    runs-on: ubuntu-latest' \
    '    steps:' '      - run: make check' \
    '      - name: Run the prumo checks' \
    '        uses: rolfsimoes/prumo/check@v0.12.0' '        with:' \
    '          release: true' '          tag: ${{ inputs.tag }}' \
    '      - run: echo done' >"$R/.github/workflows/check.yml"
  repo_track
}

# pyyaml_stub OKFLAG: a python3 stub. `import yaml` works once
# $T/installed exists. `-m pip install` is logged in $T/pip.log and
# creates it unless STUB_PIP_FAIL is set.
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

# mirror_dropped: reads paths (one per line) and prints those the mirror
# leaves out. A copy of the case of mirror-tree/public-files.sh: a test
# keeps the two equal.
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
          .github/workflows/sync-fork.yml|\
.github/workflows/upstream-pr.yml|\
.github/workflows/mirror.yml|\
.github/workflows/prumo.yml|\
.github/workflows/bot-flow-deliver.yml|\
.github/dependabot.yml|\
.github/bot-flow.toml) printf '%s\n' "$path" ;;
        esac
        ;;
    esac
  done
}

# tree_paths: the files of the work tree, one path per line, without .git
# and .worktrees.
tree_paths() {
  (cd "$ROOT" \
    && find . \( -name .git -o -name .worktrees \) -prune -o -type f -print \
    | sed 's|^\./||' | sort)
}

# kill_tree PID: stops a process and every process under it, the parent
# first.
kill_tree() {
  local c kids
  kids=$(pgrep -P "$1" 2>/dev/null)
  kill "$1" 2>/dev/null
  for c in $kids; do kill_tree "$c"; done
}

# main_stop CODE: stops the running tests of main. Its jobs ignore SIGINT,
# as every background job of a script does.
main_stop() {
  local p
  for p in $(jobs -p); do kill_tree "$p"; done
  rm -rf "$dir"
  exit "$1"
}

# main SUITE_FILE: runs every t_ function defined in SUITE_FILE, one
# subshell each, BOT_FLOW_JOBS at a time (the number of cores by default).
# Prints TAP in the order of the file, with the errors of a failed test
# under it. Each test works in folders of its own (setup).
# Returns 1 when a check fails.
main() {
  local suite=$1 n=0 failed=0 f name dir running=0 jobs
  jobs=${BOT_FLOW_JOBS:-$(nproc 2>/dev/null || echo 2)}
  dir=$(mktemp -d)
  trap 'main_stop 130' INT
  trap 'main_stop 143' TERM
  local -a fns
  mapfile -t fns < <(grep -o '^t_[a-z0-9_]*' "$suite")
  for f in "${fns[@]}"; do
    n=$((n + 1))
    (
      rc=0
      ( set +e; "$f" ) >/dev/null 2>"$dir/$n.err" || rc=$?
      echo "$rc" >"$dir/$n.rc"
    ) &
    running=$((running + 1))
    if [ "$running" -ge "$jobs" ]; then
      wait -n || true
      running=$((running - 1))
    fi
  done
  wait
  trap - INT TERM
  n=0
  for f in "${fns[@]}"; do
    n=$((n + 1))
    name=${f#t_}
    name=${name//_/ }
    if [ "$(cat "$dir/$n.rc" 2>/dev/null)" = 0 ]; then
      echo "ok $n - $name"
    else
      echo "not ok $n - $name"
      sed 's/^/# /' "$dir/$n.err" | head -n 8
      failed=$((failed + 1))
    fi
  done
  rm -rf "$dir"
  echo "1..$n"
  if [ "$failed" -gt 0 ]; then
    echo "# $failed of $n failed"
    return 1
  fi
  return 0
}
