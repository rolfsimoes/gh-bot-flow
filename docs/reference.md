# Reference

How each part works. To start, read the [README](../README.md).

The agent works in a fork. A workflow runs your checks and opens a draft pull request in your project. You mark it ready and squash it. Then the fork follows your project. Optionally, each version tag is published in a public mirror.

## The cycle

```mermaid
flowchart LR
  accTitle: The three places of bot-flow
  accDescr: The agent works in a fork, in its own account, and pushes to dev when the work is checked. A workflow in the fork runs your checks and opens one draft pull request in your project, in your organization, where you mark it ready and accept it. The fork is then updated. Optionally, each version tag is published in a public project in your account.
  subgraph agent["Agent's account"]
    fork["`🤖
**Fork**
the agent works
and pushes here`"]
  end
  subgraph org["Your organization"]
    project["`👤
**Your project**
you review
and accept`"]
  end
  subgraph mine["Your account (optional)"]
    public["`👥
**Public project**
everyone sees
your releases`"]
  end
  fork -- push to dev: draft pull request --> project
  project -. update .-> fork
  project -- version tag --> public

  style agent fill:#f3effc,stroke:#f3effc,color:#1f2328
  style org fill:#e9f3ff,stroke:#e9f3ff,color:#1f2328
  style mine fill:#eaf7ee,stroke:#1a7f37,stroke-dasharray:5 5,color:#1f2328
  style fork fill:#fff,stroke:#8250df,color:#1f2328
  style project fill:#fff,stroke:#0969da,color:#1f2328
  style public fill:#fff,stroke:#1a7f37,color:#1f2328
  linkStyle 0 stroke:#0969da,stroke-width:2px
  linkStyle 1 stroke:#6e7781,stroke-width:2px
  linkStyle 2 stroke:#1a7f37,stroke-width:2px
```

Unfinished or unchecked work stays in the agent's clone, or on a branch that is not delivered.

## Delivery

The agent pushes checked work to a branch of the list in `bot-flow-deliver.yml`. The default list is `dev`, `hotfix/`, `fix/`, `feat/` and `perf/`. Any other branch: `gh bot-flow deliver BRANCH` starts the same workflow.

```bash
git commit -am "Fix the login page"
git push origin dev
```

The workflow runs in the fork:

| Job | What it does |
|---|---|
| `ask` | `gh bot-flow deliver BRANCH --commit SHA --dry-run` changes nothing. Without work to deliver, the other jobs do not run |
| `check` | runs the project's `check.yml` in the fork |
| `deliver` | when the checks pass, moves the head to `deliver/BRANCH` and opens the pull request |

The pull request is a draft, from `deliver/BRANCH` into the main branch of your project. A pull request that waits takes the new work and becomes a draft again. On a plan of GitHub without drafts, it opens ready. Nobody is asked for a review: you mark it ready and squash it.

| | |
|---|---|
| Title | the last commit, with `(+K more)` when there are others |
| Text | one line for each commit, without the merges |

A later push replaces the title and the text only when the command wrote them.

An urgent fix (data loss, a secret, a wrong result) goes in its own pull request. The agent starts `hotfix/NAME` from the main branch of your project, with only the fix. After you accept it, the agent takes `main` into `dev`:

```bash
git pull --no-rebase https://github.com/my-org/my-app.git main
```

## Return

After a merge (squash, merge or rebase), `sync-fork.yml` in your project runs `gh bot-flow follow` and `gh bot-flow clean`:

- `main` of the fork follows `main` of your project.
- A work branch `NAME` with an accepted delivery is rebased onto `main` and keeps only the commits not accepted. No pull request opens.
- With nothing left, a branch on the `keep` list stays, equal to `main`. Any other branch is deleted. The list is the input `keep` of the `sync-fork` action, default `dev`. To change it, add a line such as `keep: dev main-work` under `with:` in your `sync-fork.yml`.
- `deliver/NAME` is deleted when it is still at the accepted head.
- A branch whose delivery was not accepted stays, except that a branch on the `keep` list with no commits of its own follows `main`.

The return pushes the rebased branch with a mark, the ref `refs/bot-flow-return/NAME`, in one atomic push. The mark is not a branch. It makes `ask` see that the push delivers nothing, so no run starts in the fork until the agent pushes new work.

The agent takes the rebased branch before it goes on, usually with `git pull --rebase`. The log prints the exact command:

```bash
git fetch origin && git rebase --onto origin/BRANCH OLD BRANCH
```

Never push an old branch by force: it brings the accepted commits back. When the commits left need no change, a push starts no run: run `gh bot-flow deliver NAME`. A run started by hand (this command or *Run workflow*) goes past the mark and delivers them. A push does not. When the rebase cannot run, the branch stays and the log shows the commands that fix it in the clone.

## The mirror

Optional. A version tag publishes one new commit in a public repository. Your private history stays private.

```mermaid
flowchart LR
  accTitle: From a tag to a public release
  accDescr: You push a version tag. The workflow takes the public files and runs your checks on them. If the checks fail, nothing is published. If they pass, the files go to the public repository with a draft release, which you publish.
  tag["`**You push a tag**
v1.0.0`"]
  files["`**Public files**
private ones removed`"]
  check{"`**Your checks**`"}
  draft["`**Draft release**
in the public repository`"]
  done["`**You publish it**`"]
  stop["`**Nothing is published**`"]
  tag --> files --> check
  check -- pass --> draft --> done
  check -- fail --> stop

  classDef blue fill:#fff,stroke:#0969da,color:#1f2328
  classDef green fill:#fff,stroke:#1a7f37,color:#1f2328
  classDef gray fill:#f6f8fa,stroke:#6e7781,color:#1f2328
  class tag,files,check,done blue
  class draft green
  class stop gray
```

The release notes are the titles of your commits since the last tag. They are public. You can edit them before you publish.

These files are never published:

- `AGENTS.md`, `CLAUDE.md` and `llms.txt`, in any folder
- `mirror.yml`, `sync-fork.yml`, `upstream-pr.yml`, `bot-flow-deliver.yml` and `prumo.yml`
- `.github/dependabot.yml`, `.github/bot-flow.toml` (the settings file of 0.27.0) and the folder `.prumo/`

A tag must follow these rules:

- It has three numbers: `v1.2.0`, not `v1.2`.
- It is on the main branch and not lower than an earlier one.
- Push one tag at a time. GitHub ignores a push of more than three.

Before it asks for a tag, the agent runs `gh bot-flow release v1.2.0`. It changes nothing on GitHub. It refuses when `mirror.yml` calls another version of bot-flow than the extension. It makes the folder `my-app-v1.2.0` with the public files, where the agent runs the checks with the tag. Then it prints the tag line:

```bash
git switch main && git pull --ff-only && git tag v1.2.0 && git push origin v1.2.0
```

### Contributions

Someone opens the pull request 12 in the public repository:

| Step | Who | What |
|---|---|---|
| 1 | you | `gh bot-flow import 12 -R my-org/my-app` |
| 2 | the command | opens a pull request in your project, from `contribution-12` |
| 3 | you | review it and accept it there |
| 4 | you | push the next tag, and publish the draft |
| 5 | the mirror | marks the pull request 12 as *Merged* |

- Leave the public pull request open until step 5. If the author pushes more, run `import` again.
- Only what you brought is published. Read it first: its code runs in your checks. `import` refuses a change to `.github/`, because a workflow could read your secrets.

### Your checks

`check.yml` runs on `workflow_call`, with the string inputs `tree` and `tag`. Start from [templates/check.yml](../templates/check.yml).

The last step of `check.yml` holds your checks. The second line stops a release whose tag does not match the version:

```yaml
      - name: Check
        env:
          TAG: ${{ inputs.tag }}
        run: |
          make test
          test -z "$TAG" || test "$TAG" = "v$(cat VERSION)"
```

To publish a package, start its workflow on the published release, not on the tag:

```yaml
on:
  release:
    types: [published]
```

## Setup

`init` opens the first pull request from `deliver/dev`, which it moves to the head of `dev`, never forced. After its merge, the return resets `dev`. When a pull request from `deliver/dev` already waits and `dev` moved on, `init` starts the delivery workflow for `dev` instead: the checks run first. See [setup](setup.md).

| File | Runs in | What it does |
|---|---|---|
| `sync-fork.yml` | your project | updates the fork after a merge |
| `bot-flow-deliver.yml` | the fork | runs your checks and opens the pull request |
| `mirror.yml` | your project | publishes a release |
| `check.yml` | your project and the fork | your checks |
| `prumo.yml` | your project | prumo's checks, written by `python3 -m prumo init`; a project with prumo has a `.prumo.toml` |
| `.github/dependabot.yml` | your project | keeps the action tags up to date |

`init` adds the first two, `mirror` adds `mirror.yml`, and each adds `check.yml` when there is none.

`init` writes a section in `AGENTS.md` between `<!-- bot-flow -->` and `<!-- /bot-flow -->`, and changes only what is between them. It creates `AGENTS.md` when missing, and `CLAUDE.md` with `@AGENTS.md`. It adds an `AGENTS.md` link to an `llms.txt` without one, and prints a note when a `CLAUDE.md` has other text.

| Secret | Saved in | Belongs to |
|---|---|---|
| `FORK_SYNC_TOKEN` | your project | the agent's account |
| `UPSTREAM_PR_TOKEN` | the fork | the agent's account |
| `MIRROR_TOKEN` | your project | you |

The agent's token has the scopes `repo` and `workflow`. `MIRROR_TOKEN` is fine-grained, with access to the mirror only. A token expires: run the command again with `--new-token`.

```bash
gh bot-flow init my-org/my-app --new-token
gh bot-flow mirror my-org/my-app --new-token
```

## Updates

The workflow files call bot-flow by version, and Dependabot moves the tag:

```yaml
uses: rolfsimoes/gh-bot-flow/sync-fork@v0.28.0
```

In `.github/dependabot.yml`:

```yaml
version: 2
updates:
  - package-ecosystem: github-actions
    directory: /
    schedule:
      interval: weekly
    cooldown:
      default-days: 3
      exclude: ["rolfsimoes/*"]
    open-pull-requests-limit: 1
    groups:
      actions:
        patterns: ["*"]
```

A release that changes the files the workflows hold (like 0.23.0 and 0.28.0) also needs one pull request that copies them. A Dependabot bump to 0.28.0 before it fails its checks.

To move to 0.28.0 from any version since 0.23.0, in one pull request per project:

1. Accept or close any open pull request of the agent from `dev`, `bot-flow-pr` or `bot-flow-hotfix/NAME`. `deliver` does not look at those and would open a second pull request.
2. The update holds:
   - the new tag in the callers,
   - [`bot-flow-deliver.yml`](../templates/workflows/bot-flow-deliver.yml), added,
   - `.github/workflows/upstream-pr.yml` and `.github/bot-flow.toml`, removed when present,
   - the new section of `AGENTS.md`, a copy of [`agents-section.md`](../templates/agents-section.md),
   - for a project without `.prumo.toml`, `python3 -m prumo init`, because its old `prumo.yml` called an action that is gone.
3. The fork needs the secret `UPSTREAM_PR_TOKEN` and its workflows on. A fork set up before 0.27.0 usually has both; one set up by 0.27.0 has neither.
   - When it lacks them, put the update on `dev` and run `gh bot-flow init my-org/my-app --new-token`, as yourself. It adds the callers and the `AGENTS.md` files, opens the pull request from `deliver/dev`, saves the token and turns on Actions in the fork. It does not remove files or run `prumo init`.
   - Otherwise the agent pushes the update to `dev`, and `deliver` opens the pull request.

When the text of the section changes, run `gh bot-flow init my-org/my-app` again, as yourself. It asks for no token and opens one pull request, from `bot-flow-agents`.

## When something fails

```bash
gh bot-flow check my-org/my-app
```

| Line | Meaning |
|---|---|
| `ok` | It works |
| `FAIL` | A problem, with what to do |
| `note` | Good to know, for example a pull request that waits for you |
| `?` | Your account cannot see it: run `check` with the other account too |

`check` cannot see secrets, so it looks at the last time each part ran. In a script, it ends with 1 on a problem.

| What you see | What to do |
|---|---|
| A push opens no pull request | The branch may not be on the list: run `gh bot-flow deliver BRANCH`. Otherwise read the run in the fork: Actions off, `UPSTREAM_PR_TOKEN` missing or expired, or `check.yml` failed |
| The run stops with a conflict | Take the new main into the branch and push again |
| `#N comes from deliver/BRANCH and goes into X, not into MAIN` | Close that pull request, then push again |
| The run stops at `deliver/BRANCH` | A commit there is missing in the new one, or a branch `deliver` exists. Take the commits into the branch, or delete `deliver` |
| `release`: `publishes with bot-flow vA, and this extension is vB` | Update the extension or the project, as the line says |
| `release`: `calls mirror-tree at more than one version` | Use one version in every `mirror-tree` line of `mirror.yml` |
| The fork "has commits of its own" | Someone pushed to `main` of the fork. Move those commits to `dev` |
| `init`: `could not put deliver/dev ... at the head of dev` | Delete `deliver/dev` of the fork, then run `init` again |
| `check`: `bot-flow-deliver.yml` or `check.yml` is missing | Run `gh bot-flow init my-org/my-app`, or add a `check.yml` |
| Your checks do not run on the agent's pull requests | In a private project, allow workflows from fork pull requests in *Settings > Actions > General* |
| The mirror fails after some months | The token expired: `gh bot-flow mirror my-org/my-app --new-token` |
| `Sync the fork branch` says that a branch was not changed | Run the command that its log shows, in the agent's clone |

If the project moved to an organization, the old address still leads to it, and `mirror` creates the public repository there. From then on, a clone with the old address pushes to the public repository. Before `mirror`, in each clone: `git remote set-url origin https://github.com/my-org/my-app.git`.

When a release fails, fix it in a pull request, delete the tag and create it again:

```bash
git push origin --delete v1.0.0
git tag -d v1.0.0
git switch main
git pull
git tag v1.0.0
git push origin v1.0.0
```

## Details

Delivery:

- `ask` ends with 0 when there is work to deliver and with 10 when not: the branch is gone, the push is no longer the head, the return wrote the head, or `main` has it all.
- `deliver` moves `deliver/BRANCH` only from where the branch was read. It stops on a commit there that the new one lacks, on a branch named `deliver`, and on a conflict with `main`.

Return:

- When a person runs `follow` and `clean` without the variable `FORK_TOKEN`, the account in `gh` makes both kinds of calls, to the project and to the fork, so it must own the fork.
- `follow` moves the main branch of the fork by default and never forces it.
- Accepted heads are the heads of the merged pull requests from `deliver/K`. A branch `K` with an open pull request from `deliver/K`, or with its own commits and no accepted head, stays.
- The rebase is the only step that needs git. It moves the branch only if it is still at the commit the job read.
- `K` stays, with a warning that gives the fix, on a conflict, a merge commit in the new work, other files after the replay, or an update the fork refused. A failed read or fetch stops the command before any `K` changes.
- A mark that cannot be deleted is only a warning.

Mirror:

- The release commit has the files of the tagged commit. Its author and committer is the mirror owner, with name and email from the public profile, which needs a public email. If the mirror branch moved meanwhile, the commit is made again on the new tip. A mirror tag with other files fails the job, and so does a wrong tag, before anything reaches the mirror.
- The notes are the first-parent commit titles, without the `(#N)` and `(+N more)` marks. The first release gets "First release."
- With `tag`, the checks fail unless the package version equals the tag without `v` (prumo R15).
- A push made with `MIRROR_TOKEN` starts the workflows of the mirror.
- Only pull requests that `import` brought in and that were merged since the previous tag count as merged, and only the commit that was brought is linked. `repo-token` needs `pull-requests: read`.
