# bot-flow

**Let an AI agent work on your GitHub projects, and keep the last word.**

[![Release](https://img.shields.io/github/v/release/rolfsimoes/gh-bot-flow)](https://github.com/rolfsimoes/gh-bot-flow/releases)
[![License](https://img.shields.io/github/license/rolfsimoes/gh-bot-flow)](LICENSE)

An agent that writes code needs a place to put it. If that place is your project, one mistake is
enough to break it. With bot-flow, the agent has its own GitHub account and works in its own fork.
When the agent's work is checked, one pull request appears for you. You read it, and you decide.

![The agent works in a fork, in its own account, and pushes at any time. When the work is checked, it runs gh bot-flow ready, which opens one pull request in your project, in your organization, where you decide. Each version tag can be published in your account.](docs/images/overview.svg)

You can use both halves, or only one: the agent on the left, or the public repository on the right.

## Install

bot-flow is an extension of [`gh`](https://cli.github.com), the command line of GitHub:

```bash
gh extension install rolfsimoes/gh-bot-flow
```

Your project must be in a GitHub organization. If you do not have one,
[creating it](https://github.com/account/organizations/new) is free.

## Let an agent work

The agent needs its own GitHub account. GitHub calls it a
[machine account](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service), and
allows one for free besides your own.

You create that account once, like any other. Then run this in your terminal, as yourself:

```bash
gh bot-flow init my-org/my-app
```

You do three steps, and the command does the rest:

![You run gh bot-flow init, create a token in the browser, signed in as the agent's account, and paste it. The command gives the agent the Triage role, forks your project, saves the token in your project, creates the branch dev and opens the first pull request, which you accept.](docs/images/init.svg)

**Who creates the token?** You do. GitHub creates tokens only on its site, so the command stops, shows
you a link and waits. Open the link signed in as the agent's account, create the token and paste it. The
agent does nothing in the setup.

**What can the token do?** The same as the agent's account, and no more:

| Where | The token can | The token cannot |
|---|---|---|
| The fork, `my-agent/my-app` | push code and change workflows | |
| Your project, `my-org/my-app` | read, and open pull requests | push code or accept a pull request |

It reaches every repository of the agent's account, so use that account only for the agent.

The command shows what it will do, and asks before it changes anything. At the end there is a pull
request in your project. Accept it, and the agent can start. It clones its fork, not your project:

```bash
git clone --branch dev https://github.com/my-agent/my-app.git
```

From then on, the agent has two rules: **work and push on `dev`**, then **run `ready`**. The first pull request also writes these rules in `AGENTS.md`, where the agent reads them. The agent needs the extension in its own `gh`, signed in as the agent:

```bash
gh extension install rolfsimoes/gh-bot-flow
```

Then each piece of work goes like this:

```bash
git pull --rebase
# ... change the code ...
git commit -am "Fix the login page"
git push origin dev
# when the work is checked:
gh bot-flow ready $(git rev-parse HEAD)
```

- `git pull --rebase` takes what you accepted since the last time.
- A push can come at any time. It opens nothing in your project.
- When the work is checked by someone who did not write it, the agent runs `gh bot-flow ready COMMIT`.
- You get one pull request that is ready. New work joins it until you accept it.
- When you accept it, the agent's fork is updated and `dev` keeps only the work that is not accepted yet.

The agent never needs permission to write to your project. This is why the organization is required:
in a personal repository, every collaborator can write.

## Publish a private project

Work in private, and show only the releases:

```bash
gh bot-flow mirror my-org/my-app
```

The command tells you what it will do and asks before it starts. It creates the public repository in
your account, helps you to create a token, and opens a pull request with the workflow files. Accept
the pull request, and the mirror is on.

From then on, a version tag is all it takes. In a clone of your private project:

```bash
git clone https://github.com/my-org/my-app.git
cd my-app
git tag v1.0.0
git push origin v1.0.0
```

Your own checks run first, and a failure stops the release. If they pass, the files go to the public
repository as one new commit, without your private history. The release waits as a draft until you
click *Publish*.

A release is made when you ask for it. Before the agent gives you the tag command, it runs `gh bot-flow release v1.0.0`, which shows the files that will be public.

For the next version, update the clone first:

```bash
git switch main
git pull
git tag v1.1.0
git push origin v1.1.0
```

### When someone contributes

People see the public project, so their pull requests arrive there. Bring one into your private
project by its number:

```bash
gh bot-flow import 12 -R my-org/my-app
```

Its link works too. It shows what changes, asks, and opens a pull request in your project, with the author's name in the
commit. You review it and accept it there. The next release marks the public pull request as
**Merged**, and thanks its author in the notes.

## Check that it works

Something stopped, or you just want to be sure:

```bash
gh bot-flow check my-org/my-app
```

It only reads. Each problem comes with what to do:

```text
my-org/my-app, seen by my-name

Agent
  ok    the workflow files are in place
  ok    the token is saved in my-org/my-app
  FAIL  updating the fork: it failed on 2026-05-03
        See why: https://github.com/my-org/my-app/actions/runs/123
        Its token may have expired: gh bot-flow init my-org/my-app --new-token
```

## Learn more

- [Set up an agent by hand](docs/setup.md): what `init` does, and the agent's daily work.
- [Reference](docs/reference.md): the cycle, the settings, the files, the tokens, the mirror, the updates, and what to do when something fails.
- [Issues](https://github.com/rolfsimoes/gh-bot-flow/issues): questions and problems.
- [Contributing](CONTRIBUTING.md): report a problem, or propose a change.

This repository is published with bot-flow. It is free software, under the [MIT License](LICENSE).
