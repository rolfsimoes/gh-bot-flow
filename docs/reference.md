# Reference

How each part works. To start, read the [README](../README.md).

## The cycle

```mermaid
flowchart LR
  accTitle: The three places of bot-flow
  accDescr: The agent works in a fork, in its own account. A pull request brings the work to your project, in your organization, where you review and accept it. The fork is then updated. Optionally, each version tag is published in a public project in your account.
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
  fork -- pull request --> project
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

The agent works on `dev` in its fork:

```bash
git commit -am "Fix the login page"
git push origin dev
```

Your project gets a pull request:

| | |
|---|---|
| Title | `Fix the login page`, from the last commit |
| Text | the list of commits, without the merges |
| Reviewer | whoever merged the last pull request |

The title and the text follow the next pushes, until someone changes them.

You merge it. Squash is the usual choice: one pull request, one commit. Then the fork is updated:

- `main` of the fork follows `main` of your project.
- `dev` starts again from `main`. When the pull request came from another branch, `dev` follows
  `main` only if it has no commits of its own.

`dev` is updated by force in two cases. After the merge, `dev` starts again from `main`. Before a
pull request, when `dev` still holds commits that were accepted, `upstream-pr` puts only the new
commits on top of `main` and updates `dev`. Work that is not accepted yet is kept. The old commits stay
in the pull request where they were accepted, also if you reverted it later.

In both cases the agent takes the new `dev` before it goes on, with `git pull --rebase`. It never
pushes an old `dev` by force: that brings the accepted commits back.

## The files

Each workflow is a short file in `.github/workflows/`:

| File | Runs in | What it does |
|---|---|---|
| `upstream-pr.yml` | the fork | opens the pull request |
| `sync-fork.yml` | your project | updates the fork |
| `mirror.yml` | your project | publishes a release |
| `check.yml` | your project | runs your checks before a release |

`init` adds the first two. `mirror` adds the other two.

`init` also writes a section in `AGENTS.md`, the notes that the agent reads. The section sits between the lines `<!-- bot-flow -->` and `<!-- /bot-flow -->`. The command changes only what is between them; the rest of the file is the project's. When `init` writes the section, it also creates `AGENTS.md` or `CLAUDE.md` if the project has none, and adds a link to `AGENTS.md` in an `llms.txt` without one. A `CLAUDE.md` with other text is not changed; the command says what to add.

## The tokens

| Secret | Saved in | Belongs to |
|---|---|---|
| `UPSTREAM_PR_TOKEN` | the fork | the agent's account |
| `FORK_SYNC_TOKEN` | your project | the agent's account, the same token |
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
- `.github/dependabot.yml` and the folder `.prumo/`

A tag must follow these rules:

- It has three numbers: `v1.2.0`, not `v1.2`.
- It is on the main branch.
- It is not lower than an earlier one.
- Push one tag at a time. GitHub ignores a push of more than three.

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
uses: rolfsimoes/gh-bot-flow/sync-fork@v0.26.0
```

Dependabot opens one pull request for all the action updates, and keeps at most one such pull request open. Add `.github/dependabot.yml`:

```yaml
version: 2
updates:
  - package-ecosystem: github-actions
    directory: /
    schedule:
      interval: weekly
    open-pull-requests-limit: 1
    groups:
      actions:
        patterns: ["*"]
```

A release that changes the files the workflows hold, like 0.23.0, does not come by Dependabot. It comes once, in one pull request that copies the changed files and moves the tag. A release that changes only the tag comes by Dependabot.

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
| A push to `dev` opens no pull request | Open the *Actions* tab of the fork, as the agent, and enable the workflows |
| `Secret UPSTREAM_PR_TOKEN is not set` | `gh bot-flow init my-org/my-app --new-token` |
| The fork "has commits of its own" | Someone pushed to `main` of the fork. Move those commits to `dev` |
| Your checks do not run on the agent's pull requests | In a private project, go to *Settings > Actions > General* and allow workflows from fork pull requests |
| The mirror fails after some months | The token expired: `gh bot-flow mirror my-org/my-app --new-token` |
| `Open the pull request` fails and says that `dev` holds accepted commits | Run the command that its log shows, in the agent's clone |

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
