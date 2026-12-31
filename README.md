# bot-flow

**Let an AI agent work on your GitHub projects, and keep the last word.**

[![Release](https://img.shields.io/github/v/release/rolfsimoes/gh-bot-flow)](https://github.com/rolfsimoes/gh-bot-flow/releases)
[![License](https://img.shields.io/github/license/rolfsimoes/gh-bot-flow)](LICENSE)

An agent that writes code needs a place to put it. If that place is your project, one mistake can break it. With bot-flow, the agent has its own GitHub account and works in its own fork. When the work is checked, the agent pushes it, and one draft pull request appears for you. You read it, and you decide.

![The agent works in a fork, in its own account, and pushes to dev when the work is checked. A workflow in the fork opens one draft pull request in your project, in your organization, where you decide. Each version tag can be published in your account.](docs/images/overview.svg)

You can use both halves, or only one: the agent on the left, or the public repository on the right.

## Install

bot-flow is an extension of [`gh`](https://cli.github.com), the command line of GitHub:

```bash
gh extension install rolfsimoes/gh-bot-flow
```

Your project must be in a GitHub organization. If you do not have one, [creating it](https://github.com/account/organizations/new) is free.

## Let an agent work

The agent needs its own GitHub account. GitHub calls it a [machine account](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service), and allows one for free besides your own. Create it once, then run this as yourself:

```bash
gh bot-flow init my-org/my-app
```

The command asks before it changes anything. You do three steps, and it does the rest:

![You run gh bot-flow init, create a token in the browser, signed in as the agent's account, and paste it. The command gives the agent the Triage role, forks your project, saves the token in your project and in the fork, creates the branch dev, opens the first pull request and turns on Actions in the fork. You accept the pull request.](docs/images/init.svg)

You create the token yourself, because GitHub creates tokens only on its site. The command shows a link and waits. The token can do what the agent's account can do, and no more:

| Where | The token can | The token cannot |
|---|---|---|
| The fork, `my-agent/my-app` | push code and change workflows | |
| Your project, `my-org/my-app` | read, and open pull requests | push code or accept a pull request |

It reaches every repository of the agent's account, so use that account only for the agent.

At the end there is a pull request in your project. Accept it, and the agent can start. It works in its fork, not in your project. Its one rule is written in `AGENTS.md`: push to `dev` when the work is checked.

```bash
git clone --branch dev https://github.com/my-agent/my-app.git
cd my-app
# before each piece of work
git pull --rebase
# ... change the code ...
git commit -am "Fix the login page"
git push origin dev
```

Then the flow runs by itself:

1. A workflow in the fork runs your checks.
2. When they pass, one draft pull request opens in your project. New work joins it until you accept it.
3. You mark it ready in the browser, and you accept it.
4. The fork is updated, and each work branch keeps only the work that is not accepted yet.

The agent never needs permission to write to your project. This is why the organization is required: in a personal repository, every collaborator can write.

Other branches deliver too. The default list is `dev`, `hotfix/`, `fix/`, `feat/` and `perf/`. For any other branch, the agent runs `gh bot-flow deliver BRANCH`. More in [Set up an agent by hand](docs/setup.md).

## Publish a private project

Work in private, and show only the releases:

```bash
gh bot-flow mirror my-org/my-app
```

The command creates the public repository in your account, helps you to create a token, and opens a pull request with the workflow files. Accept it, and the mirror is on. From then on, a version tag is all it takes:

```bash
git switch main
git pull
git tag v1.0.0
git push origin v1.0.0
```

Your checks run first, and a failure stops the release. If they pass, the files go to the public repository as one new commit, without your private history. The release waits as a draft until you click *Publish*.

A release is made when you ask for it. Before the agent gives you the tag command, it runs `gh bot-flow release v1.0.0`, which shows the files that will be public.

### When someone contributes

Pull requests of other people arrive in the public project. Bring one into your private project by its number or its link:

```bash
gh bot-flow import 12 -R my-org/my-app
```

It opens a pull request in your project, with the author's name in the commit. You review it and accept it there. The next release thanks the author in the notes.

## Check that it works

```bash
gh bot-flow check my-org/my-app
```

It only reads. Each problem comes with what to do:

```text
my-org/my-app, seen by my-name

Agent
  ok    the workflow file is in place
  ok    the token is saved in my-org/my-app
  FAIL  updating the fork: it failed on 2026-05-03
        See why: https://github.com/my-org/my-app/actions/runs/123
        Its token may have expired: gh bot-flow init my-org/my-app --new-token
```

## Learn more

- [Set up an agent by hand](docs/setup.md): what `init` does, and the agent's daily work.
- [Reference](docs/reference.md): the cycle, the files, the tokens, the mirror, the updates, and what to do when something fails.
- [Issues](https://github.com/rolfsimoes/gh-bot-flow/issues): questions and problems.
- [Contributing](CONTRIBUTING.md): report a problem, or propose a change.

This repository is published with bot-flow. It is free software, under the [MIT License](LICENSE).
