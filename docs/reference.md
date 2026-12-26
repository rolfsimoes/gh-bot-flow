# Reference

How each part works. To start, read the [README](../README.md).

## The cycle

```mermaid
flowchart LR
  accTitle: The three places of bot-flow
  accDescr: The agent works in a fork, in its own account, and pushes at any time. When the work is checked, the agent runs gh bot-flow ready, which opens one pull request in your project, in your organization, where you review and accept it. The fork is then updated. Optionally, each version tag is published in a public project in your account.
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
  fork -- gh bot-flow ready --> project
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

The agent works on `dev` in its fork, at any time. A push opens no pull request, so nothing reaches you:

```bash
git commit -am "Fix the login page"
git push origin dev
```

When another agent or person, who did not write the work, has read the last commit and found nothing to fix, the agent hands it over:

```bash
gh bot-flow ready $(git rev-parse HEAD)
```

Your project gets one pull request, and it is ready:

| | |
|---|---|
| Title | the last commit, with `(+K more)` when there are others |
| Text | one line for each commit, without the merges |
| Reviewer | whoever merged the last pull request |

The agent runs `ready` signed in as itself, with the extension in its own `gh`: `gh extension install rolfsimoes/gh-bot-flow`. It asks no question.

### What `ready` checks

`ready` goes through these steps, in this order. When it has to stop, it says why and changes nothing more:

1. The commit is in the fork, and the fork is a fork of your project. No other run of `ready` goes on for the fork: one run at a time.
2. The commit lacks nothing of the main branch, and has something that the main branch lacks.
3. When a pull request of the agent waits for you, it takes the new commit.
4. The commit is on the branch `bot-flow-pr` of the fork, and the pull request is open, as a draft when the plan of GitHub has drafts. A commit that someone pushed to that branch, and that the new commit lacks, stops it: nothing leaves the branch.
5. The checks of the commit end, and all pass. Then it waits `seconds_for_late_checks` more, for a check that starts late. A project with no checks says so in its settings file. It also waits, within `minutes_for_checks`, for each check that ran on the last pull request you accepted; one that does not come gives a note.
6. Nothing changed meanwhile: the pull request has no conflict.
7. The pull request becomes ready, and the reviewer is asked.

A draft is a pull request that is not ready for you. It stays a draft while a check fails or does not end, and you can leave it for later. Run the same command again: it goes on from where it stopped, with no second pull request and no second comment.

There is no waiting time. One pull request waits for you, and it gathers the work: each new `ready` makes it a draft, puts the new commit on it, waits for the checks and makes it ready again. You are asked for the review once.

### A hotfix

An urgent fix of published work, that loses data, exposes a secret or gives a wrong result, goes in a pull request of its own, beside the one that waits. The agent starts a branch `hotfix/NAME` of the fork from the main branch of your project, with only the fix, pushes it, and runs:

```bash
gh bot-flow ready hotfix/NAME
```

`ready` copies the agent's branch to `bot-flow-hotfix/NAME`, a branch that only `ready` moves, and the pull request comes from that copy, through the same steps. A later push to `hotfix/NAME` does not reach the pull request until the agent runs `ready hotfix/NAME` again. After you accept it, `sync-fork` moves `main` of the fork, and deletes `bot-flow-hotfix/NAME` and `hotfix/NAME` when each is still at the commit you accepted; a branch with newer commits stays, with a warning in its log. The pull request that waits does not have the fix yet: the next `ready` of the agent asks for the main branch by a merge, and then it has the fix.

You merge it. Squash is the usual choice: one pull request, one commit. Then the fork is updated by `sync-fork`:

- `main` of the fork follows `main` of your project.
- `dev` keeps only the work that is not accepted yet, on top of `main`. When `dev` has no commits of its own, it follows `main`.

`dev` is updated by force in two cases, both in `sync-fork`, and only when it is still at the commit that the job read. After the merge, when `dev` is at the accepted commit, it starts again from `main`. When `dev` holds accepted commits and newer ones, only the newer ones are put on top of `main`. The old commits stay in the pull request where they were accepted, also if you reverted it later. With a conflict, `dev` stays as it is, and the log shows the command that fixes it in the clone.

In both cases the agent takes the new `dev` before it goes on, with `git pull --rebase`. It never pushes an old `dev` by force: that brings the accepted commits back. The branch `bot-flow-pr` is only moved by `ready`, and it stops when someone pushed a commit there that `dev` lacks.

## The settings

The limits are in the file `.github/bot-flow.toml` of your project. The file is optional. These are the keys, with their defaults:

```toml
minutes_for_checks = 20
needs_checks = true
seconds_for_late_checks = 60
```

- A key left out keeps its default. A number is whole and not negative. `0` means no limit, and for `seconds_for_late_checks` no wait. `needs_checks` is `true` or `false`.
- The file counts only from the main branch, so a pull request cannot change a limit for itself.
- A line that is wrong stops the command, and the message names the line.
- The mirror leaves the file out.

## The files

Each workflow is a short file in `.github/workflows/`:

| File | Runs in | What it does |
|---|---|---|
| `sync-fork.yml` | your project | updates the fork |
| `mirror.yml` | your project | publishes a release |
| `check.yml` | your project | runs your checks before a release |

`init` adds the first one. `mirror` adds the other two.

`init` also writes a section in `AGENTS.md`, the notes that the agent reads. The section sits between the lines `<!-- bot-flow -->` and `<!-- /bot-flow -->`. The command changes only what is between them; the rest of the file is the project's. When `init` writes the section, it also creates `AGENTS.md` or `CLAUDE.md` if the project has none, and adds a link to `AGENTS.md` in an `llms.txt` without one. A `CLAUDE.md` with other text is not changed; the command says what to add.

## The tokens

| Secret | Saved in | Belongs to |
|---|---|---|
| `FORK_SYNC_TOKEN` | your project | the agent's account |
| `MIRROR_TOKEN` | your project | you |

A token expires. To replace it, run the command again:

```bash
gh bot-flow init my-org/my-app --new-token
gh bot-flow mirror my-org/my-app --new-token
```

## The mirror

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

Each release is one new commit. Your private history stays private:

| `my-org/my-app`, private | `my-name/my-app`, public |
|---|---|
| 40 commits, then the tag `v1.0.0` | 1 commit, `v1.0.0` |
| 25 commits, then the tag `v1.1.0` | 1 commit, `v1.1.0` |

The release notes are the titles of your commits since the last tag. They are public, so write them
for your readers. You can edit the notes before you publish.

These files are never published:

- `AGENTS.md`, `CLAUDE.md` and `llms.txt`, in any folder
- `mirror.yml`, `sync-fork.yml`, `upstream-pr.yml` and `prumo.yml`
- `.github/dependabot.yml`, `.github/bot-flow.toml` and the folder `.prumo/`

A tag must follow these rules:

- It has three numbers: `v1.2.0`, not `v1.2`.
- It is on the main branch.
- It is not lower than an earlier one.
- Push one tag at a time. GitHub ignores a push of more than three.

### Before a tag

The agent runs `release` before it asks you for a tag:

```bash
gh bot-flow release v1.2.0
```

The command changes nothing on GitHub. It refuses when the project's `mirror.yml` calls another version of bot-flow than the installed extension, and says which one to update. It checks the tag as the mirror does. Then it makes the folder `my-app-v1.2.0` with the files that will be public. There the agent runs the checks of `check.yml` with the tag. When all of them pass, it gives you the line that the command printed:

```bash
git switch main && git pull --ff-only && git tag v1.2.0 && git push origin v1.2.0
```

A release is made when you ask for it: the command does not judge the date.

## Contributions

Someone opens the pull request 12 in the public repository:

| Step | Who | What |
|---|---|---|
| 1 | you | `gh bot-flow import 12 -R my-org/my-app` |
| 2 | the command | opens a pull request in your project, from the branch `contribution-12` |
| 3 | you | review it and accept it there |
| 4 | you | push the next version tag, and publish the draft |
| 5 | the mirror | marks the pull request 12 as *Merged* |

- The number can also be `'#12'`, in quotes, or the link of the pull request.
- Give the private repository with `-R`, or run it in its clone. In a clone of the public one, it asks for the private one.
- Leave the public pull request open until then.
- If the author pushes more commits, run `import` again. It adds only what is new.
- Only what you brought is published. A later push stays out until you bring it.
- The author's commits stay in the public history.

Read the change before you bring it: its code runs in your checks, inside the private project. `import`
refuses a pull request that changes files in `.github/`, because a workflow could read your secrets.

**From a version before 0.22.0?** Replace `mirror.yml` with the
[new one](../templates/workflows/mirror.yml), once. It has two more lines: the permission to read pull
requests, and the token that uses it. Without them the release works, but the pull request stays open.

## Your checks

Put your own checks in the last step of `check.yml`:

```yaml
      - name: Check
        env:
          TAG: ${{ inputs.tag }}
        run: |
          make test
          test -z "$TAG" || test "$TAG" = "v$(cat VERSION)"
```

The second line stops a release whose tag does not match the version of the project.

To publish a package, start its workflow when you publish the release, and not on the tag:

```yaml
on:
  release:
    types: [published]
```

## Updates

The workflow files call bot-flow by version:

```yaml
uses: rolfsimoes/gh-bot-flow/sync-fork@v0.27.0
```

Dependabot opens one pull request for all the action updates, and keeps at most one such pull request open. Add `.github/dependabot.yml`:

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

The cooldown makes Dependabot wait 3 days after a release of an action, except for the actions of `rolfsimoes`, whose tags move at once.

Dependabot moves only the tag. A release that changes the files the workflows hold, like 0.23.0 and 0.27.0, also needs one pull request that copies the changed files. A release that changes only the tag needs nothing more.

To move to 0.27.0, the agent makes one pull request, with `gh bot-flow ready`. It:

- takes the new tag in the callers,
- removes `.github/workflows/upstream-pr.yml`,
- takes the new section of `AGENTS.md`, a copy of [`agents-section.md`](../templates/agents-section.md),
- takes the new [`dependabot.yml`](../templates/dependabot.yml).

The project takes 0.27.0 before its agent uses `ready` and `release`. After that, the secret `UPSTREAM_PR_TOKEN` of the fork can be deleted. With the old `upstream-pr.yml` still there, nothing breaks: its job only prints a line that says to use `gh bot-flow ready`.

A project that joined before 0.24.0 has no section in `AGENTS.md` yet. To add it, run `gh bot-flow init my-org/my-app` again, as yourself. It asks for no token. It shows which files it will change, asks, and opens one pull request, from the branch `bot-flow-agents`. The next time the text of the section changes, run it again.

## When something fails

Start here:

```bash
gh bot-flow check my-org/my-app
```

| Line | Meaning |
|---|---|
| `ok` | It works |
| `FAIL` | A problem, with what to do |
| `note` | Good to know, for example a pull request that waits for you |
| `?` | Your account cannot see it |

The agent's account sees the fork, and yours sees the project. If there is a `?`, run `check` with the
other account too. GitHub does not tell when a saved token expires, so `check` looks at the last time each
part ran.

In a script, `check` ends with 1 when there is a problem.

Other cases:

| What you see | What to do |
|---|---|
| A push to `dev` opens no pull request | This is the flow. The agent runs `gh bot-flow ready COMMIT` when the work is checked |
| `ready`: `SHORT lacks N commits of main` | Take them, check the result again, and run `ready` for the new commit |
| `ready`: `bot-flow-pr of ... has commits that ... lacks` | Someone pushed to the pull request. Take those commits into `dev` with the line it shows, or close the pull request when they are old versions of commits of `dev` |
| `ready`: `a check did not pass` or `no check ran` | The pull request stays a draft. Fix the check and run `ready` again. A project with no checks sets `needs_checks = false` |
| `ready`: `the checks still run after N minutes` | Run the same command again |
| `release`: `my-org/my-app publishes with bot-flow vA, and this extension is vB` | Update the extension, or move the project to the version of the extension first, as the line says |
| `.github/bot-flow.toml of my-org/my-app, line N` | A wrong line in the settings file. Fix it on the main branch |
| The fork "has commits of its own" | Someone pushed to `main` of the fork. Move those commits to `dev` |
| `check` says that `upstream-pr.yml` is no longer needed | Remove it in the next pull request |
| Your checks do not run on the agent's pull requests | In a private project, go to *Settings > Actions > General* and allow workflows from fork pull requests |
| The mirror fails after some months | The token expired: `gh bot-flow mirror my-org/my-app --new-token` |
| `Sync the fork branch` says that `dev` holds accepted commits and was not changed | Run the command that its log shows, in the agent's clone |

**Did the project move from your account to the organization?** GitHub still leads the old address to it. `mirror` creates the public repository at that address. From then on, a clone with the old address pushes to the public repository. `git remote -v` shows the address of a clone. Before `mirror`, run this in each such clone, with the name of its remote: `git remote set-url origin https://github.com/my-org/my-app.git`.

When a release fails, fix the problem in a pull request. Then delete the tag and create it again:

```bash
git push origin --delete v1.0.0
git tag -d v1.0.0
git switch main
git pull
git tag v1.0.0
git push origin v1.0.0
```
