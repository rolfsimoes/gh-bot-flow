# Set up an agent by hand

`gh bot-flow init OWNER/REPO` does all of this page, except the agent's daily work at the end. It runs as you. Use the steps below to do it without the command, or to find what is missing.

You need your project in a GitHub organization, and a second GitHub account for the agent.

## What the command does

```mermaid
sequenceDiagram
  accTitle: What gh bot-flow init does, step by step
  accDescr: You run the command and it gives you a link. You create the token in the browser, signed in as the agent's account, and paste it. The command gives the agent the Triage role, forks your project, saves the token in your project and in the fork, creates the branch dev with the workflows, opens the first pull request, and then turns on Actions in the fork. You accept the pull request.
  autonumber
  actor you as You, the human
  participant init as gh bot-flow init
  box rgba(130,80,223,0.12) Agent's account
    participant fork as my-agent/my-app<br/>(fork)
  end
  box rgba(9,105,218,0.12) Your organization
    participant project as my-org/my-app<br/>(your project)
  end
  you->>init: run it, as yourself
  init-->>you: link to create the token
  you->>you: create the token in the browser,<br/>signed in as the agent's account
  you->>init: paste the token
  init->>project: give the agent the Triage role
  project->>fork: fork
  init->>project: save the token
  init->>fork: save the token
  init->>fork: create dev with the workflows
  fork->>project: first pull request
  init->>fork: turn on Actions
  you->>project: accept
```

## 1. Make the fork

Give the agent's account the *Triage* role in your project, and no more. The agent accepts the invitation. In a private project, allow forks in the settings of the project. Then sign in as the agent and fork the project.

In a private project, also choose *Run workflows from fork pull requests* under *Settings > Actions > General*, so that your checks run on the agent's pull requests.

## 2. Create the token

Still as the agent, [create a token](https://github.com/settings/tokens/new?scopes=repo,workflow&description=bot-flow) with the scopes `repo` and `workflow`. Save it as a secret, under *Settings > Secrets and variables > Actions*:

| Where | Signed in as | Name of the secret |
|---|---|---|
| your project | you | `FORK_SYNC_TOKEN` |
| the fork | the agent | `UPSTREAM_PR_TOKEN` |

In the fork, Actions are off at first. Turn them on after step 3, so that your first push starts no delivery.

## 3. Add the workflow files

In the fork, create the branch `dev` and add these files, with the same names, in `.github/workflows/`:

- [`sync-fork.yml`](../templates/workflows/sync-fork.yml)
- [`bot-flow-deliver.yml`](../templates/workflows/bot-flow-deliver.yml)
- [`check.yml`](../templates/check.yml), only when the project has none. A `check.yml` of the project stays as it is.

Add the section of [`agents-section.md`](../templates/agents-section.md) at the end of `AGENTS.md`, at the top of the project. If there is no `AGENTS.md`, create it. A `CLAUDE.md` with the line `@AGENTS.md` makes Claude Code read the same file.

Push `dev`, then push the same head to `deliver/dev` of the fork (this one time; after it, only the workflow moves `deliver/dev`), and open the first pull request from `deliver/dev`. Then turn on Actions in the fork, under *Settings > Actions > General*. Accept the pull request, and the flow is on.

## The agent's daily work

To deliver `dev` or a branch of the list, the agent needs no extension: the workflows do the steps. `gh bot-flow deliver BRANCH` and `gh bot-flow release` need it. The agent installs it in its own `gh`, signed in as the agent:

```bash
gh extension install rolfsimoes/gh-bot-flow
```

Before new work, the agent takes the updated `dev`. Commits that were not pushed are kept:

```bash
git switch dev
git pull --rebase
```

Then it works and commits. Work that is not finished or not checked stays in the clone, or goes to another branch. When the work is checked:

```bash
git push origin dev
```

The workflow `bot-flow-deliver.yml` runs your checks and opens the draft pull request. After you accept it, see [Return](reference.md#return).

### Which branches deliver

A push to a branch of the `branches:` list of `bot-flow-deliver.yml` delivers. The default list is `dev`, `hotfix/`, `fix/`, `feat/` and `perf/`. For an urgent fix, the agent pushes a branch `hotfix/NAME`.

Any other branch delivers with the same checks through a command. It starts the workflow of the fork, which opens or updates the draft pull request:

```bash
gh bot-flow deliver BRANCH
```

To write another list, run `init` with `--deliver`. `fix/` means every branch that starts with `fix/`; `init` writes it as `'fix/**'`:

```bash
gh bot-flow init my-org/my-app --deliver "dev fix/"
```

When the project already has `bot-flow-deliver.yml`, `init` leaves it and says where the list is. The project edits that line.

### Release

When you ask for a release, the agent runs `gh bot-flow release v1.2.0` before it gives you the tag command. The [reference](reference.md) says what each part does.
