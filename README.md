# bot-flow

**Let an AI agent work on your GitHub projects, and keep the last word.**

[![Release](https://img.shields.io/github/v/release/rolfsimoes/gh-bot-flow)](https://github.com/rolfsimoes/gh-bot-flow/releases)
[![License](https://img.shields.io/github/license/rolfsimoes/gh-bot-flow)](LICENSE)

An agent that writes code needs a place to put it. If that place is your project, one mistake is
enough to break it. With bot-flow, the agent has its own GitHub account and works in its own copy.
When something is ready, a pull request appears for you. You read it, and you decide.

![The agent works in a copy, in its own account. A pull request brings the work to your project, in
your organization, where you decide. Each version tag can be published in your account.](docs/images/overview.svg)

You can use both halves, or only one: the agent on the left, or the public copy on the right.

## Install

bot-flow is an extension of [`gh`](https://cli.github.com), the command line of GitHub:

```bash
gh extension install rolfsimoes/gh-bot-flow
```

Your project must be in a GitHub organization. If you do not have one,
[creating it](https://github.com/account/organizations/new) is free.

## Publish a private project

Work in private, and show only the releases:

```bash
gh bot-flow mirror my-org/my-app
```

The command tells you what it will do and asks before it starts. It creates the public repository in
your account, helps you to create a token, and opens a pull request with the workflow files. Accept
the pull request, and the mirror is on.

From then on, a version tag is all it takes:

```bash
git tag v1.0.0
git push origin v1.0.0
```

Your own checks run first, and a failure stops the release. If they pass, the files go to the public
repository as one new commit, without your private history. The release waits as a draft until you
click *Publish*.

## Let an agent work

The agent needs its own GitHub account. GitHub calls it a
[machine account](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service), and
allows one for free besides your own.

After the setup, the agent needs one rule: **work on `dev` and push**.

- The first push opens a pull request in your project, and asks you to review it.
- More pushes update the same pull request.
- When you accept it, the agent's copy is updated and `dev` starts clean.

The agent never needs permission to write to your project. This is why the organization is required:
in a personal repository, every collaborator can write.

This half is still set up by hand: see [Set up an agent](docs/setup.md). A command for it comes next.

## Learn more

- [Set up an agent](docs/setup.md), step by step.
- [Reference](docs/reference.md): the full cycle, the secrets, the public copy and the updates.
- [Issues](https://github.com/rolfsimoes/gh-bot-flow/issues): questions and problems.

This repository is published with bot-flow. It is free software, under the [MIT License](LICENSE).
