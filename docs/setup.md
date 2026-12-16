# Set up an agent

You need your project in a GitHub organization, and a second GitHub account for the agent.

## 1. Make the copy

Give the agent's account the *Triage* role in your project, and no more. Then sign in as the agent
and fork the project. In the fork, open the *Actions* tab and enable the workflows.

## 2. Create the token

Still as the agent,
[create a token](https://github.com/settings/tokens/new?scopes=repo,workflow&description=bot-flow)
with the scopes `repo` and `workflow`. Save the same token as a secret in two places, under
*Settings > Secrets and variables > Actions*:

| Where | Signed in as | Name of the secret |
|---|---|---|
| the agent's fork | the agent | `UPSTREAM_PR_TOKEN` |
| your project | you | `FORK_SYNC_TOKEN` |

## 3. Add the workflow files

In the fork, create the branch `dev` and add these two files, with the same names, in the folder
`.github/workflows/`:

- [`upstream-pr.yml`](../templates/workflows/upstream-pr.yml)
- [`sync-fork.yml`](../templates/workflows/sync-fork.yml)

Push `dev`. A minute later, your project has its first pull request from the agent. Accept it, and
the flow is on.

## The agent's daily work

When you accept a pull request, `dev` is moved to the new state of your project. So, before new work,
the agent takes the updated `dev`. This drops local commits that were not pushed:

```bash
git fetch origin
git switch dev
git reset --hard origin/dev
```

Then it works, commits and pushes `dev`.
