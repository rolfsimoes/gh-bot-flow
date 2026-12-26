# Set up an agent by hand

`gh bot-flow init OWNER/REPO` does all of this page, except the agent's daily work at the end. Use the steps below to do it without the command, or to find what is missing.

You need your project in a GitHub organization, and a second GitHub account for the agent.

## What the command does

```mermaid
sequenceDiagram
  accTitle: What gh bot-flow init does, step by step
  accDescr: You run the command and it gives you a link. You create the token in the browser, signed in as the agent's account, and paste it. The command gives the agent the Triage role, forks your project, saves the token in your project, creates the branch dev with the workflow, and opens the first pull request, which you accept.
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
  init->>fork: create dev with the workflow
  fork->>project: first pull request
  you->>project: accept
```

## 1. Make the fork

Give the agent's account the *Triage* role in your project, and no more. Then sign in as the agent and fork the project.

## 2. Create the token

Still as the agent, [create a token](https://github.com/settings/tokens/new?scopes=repo,workflow&description=bot-flow) with the scopes `repo` and `workflow`. Save it as a secret in your project, under *Settings > Secrets and variables > Actions*:

| Where | Signed in as | Name of the secret |
|---|---|---|
| your project | you | `FORK_SYNC_TOKEN` |

## 3. Add the workflow files

In the fork, create the branch `dev` and add this file, with the same name, in the folder `.github/workflows/`:

- [`sync-fork.yml`](../templates/workflows/sync-fork.yml)

Add the section of [`agents-section.md`](../templates/agents-section.md) at the end of `AGENTS.md`, at the
top of the project. If the project has no `AGENTS.md`, create it. A `CLAUDE.md` with the line
`@AGENTS.md` makes Claude Code read the same file.

Push `dev`, and open the first pull request from it. Accept it, and the flow is on.

## The agent's daily work

The agent needs the extension in its own `gh`, signed in as the agent:

```bash
gh extension install rolfsimoes/gh-bot-flow
```

`init` runs as you. `ready` and `release` run as the agent.

When you accept a pull request, `dev` is moved to the new state of your project. So, before new work,
the agent takes the updated `dev`. Commits that were not pushed are kept:

```bash
git switch dev
git pull --rebase
```

Then it works, commits and pushes `dev`, at any time. A push opens no pull request. When another agent or person, who did not write the work, has read the last commit and found nothing to fix, the agent hands it over:

```bash
gh bot-flow ready $(git rev-parse HEAD)
```

You get one pull request that is ready, and new work joins it until you accept it. For an urgent fix, the agent uses a branch `hotfix/NAME` instead. When you ask for a release, the agent runs `gh bot-flow release v1.2.0` before it gives you the tag command. The [reference](reference.md) says what each command checks.
