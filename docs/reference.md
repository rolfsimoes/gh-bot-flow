# Reference

How bot-flow works in detail. To start, read the [README](../README.md).

The canonical copy of the fork/PR flow of the org repos. The code is in composite actions, one
folder each, released by tag. The setup is the workflow files and one token, saved as two secrets
(an optional mirror adds one more). The flow itself runs only in GitHub Actions.

The repository is `gh-bot-flow`, since `gh` installs only extensions whose repository name starts
with `gh-`. The `gh bot-flow` command is the file `gh-bot-flow`. It only does the setup: no repo
needs it after that.

Two GitHub accounts take part:

- the **bot account** owns the forks, works in them and opens the PRs (through Actions);
- the **user account** belongs to the person who admins the org repos, reviews the PRs and
  squashes them.

## The cycle

1. The bot account works in its fork and pushes to `dev`.
2. `upstream-pr.yml` (runs in the fork, through the `upstream-pr` action) opens or updates the PR
   `bot:dev` into the org default branch and asks the user account to review.
3. The user account squashes the PR.
4. `sync-fork.yml` (runs in the org repo, through the `sync-fork` action) moves the same branch of
   the fork to the pushed commit, without force, through the API: a fork shares the commits of
   its upstream, so the action does no checkout. After a squash it resets the fork `dev` to the
   default branch when `dev` is the head of the merged PR and no PR is open; this is the only
   forced update. A fork branch with commits
   of its own is refused, never merged.

Each of the four flow workflows starts with the line `# bot-flow`, with no version. The version is
in `VERSION` and in the tag of the `uses:` lines of `templates/workflows/`. They reach
`.github/workflows/` of an org repo through the normal PR, as copies of `templates/workflows/`; the
fork gets them by the sync. The workflows run only where they belong: org repos (owner type
`Organization`, not a fork) or the fork of the bot account.

`prumo.yml` runs `.prumo/check` on every pull request and on every push to `main`. Without a
`.prumo` folder it prints `no .prumo: not a prumo repo` and passes. With a `.prumo` folder whose
`check` is missing or not executable, it fails with an error line. Otherwise it fails when
`.prumo/check` exits with a non-zero code.
It checks out the full history and tags, and gives `.prumo/check` the base sha in
`PRUMO_BASE_SHA`: the base of the pull request, or the sha before the push.
It reads the `language` of `.prumo/prumo.toml` and, for `javascript`, sets up Node (the current LTS)
before `.prumo/check`. For `r`, it sets up R and installs the package dependencies, their system
libraries, lintr and pkgload.

The code of the flow is in the action folders of this repo: `sync-fork/`, `upstream-pr/`, `prumo/`,
`mirror-tree/` and `mirror-push/`. Each holds an `action.yml`, a composite action. The callers that
bot-flow runs on itself are in its `.github/workflows/`; they call the actions with
`uses: ./<action>`. The callers for the other repos are in `templates/workflows/`; they call the
actions of the public mirror of this repo by tag, `uses: <mirror owner>/bot-flow/<action>@vX.Y.Z`.
Its `check.yml` runs the checks of this repo and is not copied to other repos. Its tests are in
`tests/` (public: they read only files the mirror keeps, and the prumo checks in `tests/prumo/`)
and in `.prumo/tests/` (private: `test_flow.sh`, which reads the callers, `dependabot.yml` and
AGENTS.md; the mirror leaves it out). The prumo files are in `.prumo/`, and `.prumo/check` runs
the public and the private tests.

## Public mirror

`mirror.yml` (runs in the org repo) is optional. It keeps a public copy of a private org repo under
the user account, for example `<org>/hub-client` to `<user>/hub-client`. The mirror is updated only
by a `v*` tag whose commit is on the default branch; a push to a branch mirrors nothing. Each
release is one commit on the default branch of the mirror, made by the mirror owner, with the files
of the tagged commit and a tag of the same name; branch and tag move together in one push. The
branch of the mirror shows the last mirrored release. The org history never reaches the mirror. The
commit takes the name and email of the owner's GitHub profile, so the profile needs a public email.
Nothing is forced: the mirror's history only grows, and a mirror tag with other files fails the
job. The push uses a token of the mirror owner, so it starts the workflows of the mirror. The
package's release workflow must run only on a published release (see below). GitHub sends no push
event when more than three tags are pushed at once, so push release tags one by one, and in order,
since the branch shows the last mirrored release. Without the secret `MIRROR_TOKEN` the job prints
`no mirror` and does nothing, but only when `check.yml` exists (see below).

Before the push, the job builds the mirror tree: the tagged files, without the files left out
below. It then runs the repo's own checks on that tree, through `.github/workflows/check.yml`.
The push happens only when the checks pass. A failed check leaves the mirror unchanged. The fix
goes through a normal PR; then the user account deletes the tag and tags again. The checks run
only for a tag, never for a push to a branch.

`check.yml` is a file of the repo, written for that repo's own checks, so it is in the mirror tree.
bot-flow knows no package content. `templates/check.yml` is only a start: `gh bot-flow mirror` adds it
to a repo that has no `check.yml`, and the repo puts its own checks there. It is a reusable workflow (`on:
workflow_call`) with an optional string input `tree`, the name of an artifact that holds one file,
`tree.tar`. With `tree`, it downloads that artifact, extracts `tree.tar` into an empty folder and
runs the full checks there. The tree is a git work tree whose index lists the release files, with no
commit, so the checks list files with git as in a checkout. Without `tree`, it checks out the repo
and runs them. It fails when any check fails. It has a second optional string input `tag`, the
release tag. When `tag` is set, its checks must fail unless the package version equals the tag
without its leading `v`. A repo's `check.yml` must declare `tag`: GitHub rejects a call with an
input the called workflow does not declare. It gets no secrets and needs no more `GITHUB_TOKEN`
permissions than `contents: read`: a called workflow cannot ask for more than the caller grants, and
downloading an artifact of the same run needs nothing more. Without `check.yml` the whole Mirror
workflow fails at startup on every `v*` tag push, even without `MIRROR_TOKEN`: the run is red and
nothing is published.

Left out of the mirror, each only when present: `AGENTS.md`, `CLAUDE.md` and `llms.txt` at any
depth, `.github/workflows/sync-fork.yml`, `.github/workflows/upstream-pr.yml`,
`.github/workflows/mirror.yml`, `.github/workflows/prumo.yml` (the prumo workflow, which runs
the private prumo checks), `.github/dependabot.yml` and the folder `.prumo/` at the repo top, with
everything in it (the repo's private prumo files, plain files only: a submodule there would put its
URL in the mirror). The list is the same for every repo. `check.yml` is not left out, and
the checks it runs on the mirror tree must not need any left-out file, that folder included.

Most tests of bot-flow read its flow workflows, which the mirror leaves out, so those tests are
private (`.prumo/tests/test_flow.sh`). On the mirror tree and on a checkout, `check.yml` runs
`make check` (shellcheck and `tests/run.sh`), then `tests/prumo/test_*.sh` with the tag as
`RELEASE_TAG`. On each pull request, `prumo.yml` runs the full check, `.prumo/check`.

The tag must be `vMAJOR.MINOR.PATCH`, and not lower than the highest earlier tag of that form. The
mirror takes any first tag of that form. The version step is checked on each PR by prumo (rule
R16). The checks of `check.yml` fail when the tag differs from the package version (prumo rule
R15). A refused tag reaches nothing. The user account then deletes that tag and tags again with the
right version. The agent computes the version (see AGENTS.md).

At a tag, the mirror workflow writes the release notes from the squash titles since the previous
tag: one line per PR, with the PR numbers and any "(+N more)" removed. The first release says
"First release." The workflow then creates the release in the mirror as a draft. Squash titles are
public text, so keep PR titles short and plain.

The user account reviews the draft on the Releases page of the mirror. It may edit the notes there,
then clicks "Publish release". Nothing is published before that click.

The package's own release workflow runs on `release: published`, not on the tag. So the package is
published only after the user account publishes the draft.

The public mirror of bot-flow works by the same mechanism. It keeps the action folders, so the
other repos can call them by tag. It leaves out the files of the list above, so bot-flow's callers
are not in it. The user account creates the public mirror of bot-flow and turns on release
immutability there, so a published tag cannot move. To release `vX.Y.Z`, the user account tags
it on `main` of bot-flow, with `X.Y.Z` equal to `VERSION`. `check.yml` fails when the tag
differs from `v` + `VERSION`. The mirror then gets the commit and a draft release, which the user
account publishes.

## Secrets

| Secret | Kept in | Token |
|---|---|---|
| `FORK_SYNC_TOKEN` | org repo | a classic token of the bot account, scopes `repo` and `workflow` |
| `UPSTREAM_PR_TOKEN` | bot fork | the same token |
| `MIRROR_TOKEN` | org repo | a fine-grained token of the mirror owner, only the mirror repo, Contents and Workflows read and write |

A token can do only what its account can do: the bot token reaches the repos of the bot account and
the org repos it was invited to. The user account keeps the value in a password manager and pastes
the same value in each repo.

The fork is `<account of FORK_SYNC_TOKEN>/<repo name>` and the mirror is
`<account of MIRROR_TOKEN>/<repo name>`. No variables.

Opening a PR is an API call from the fork, so the fork needs a token. A Claude project session sees
only the fork, so the PR must come from Actions in the fork.

## Setup of a repo

1. The bot account forks the org repo.
2. The user account pastes `FORK_SYNC_TOKEN` in the org repo and `UPSTREAM_PR_TOKEN` in the fork
   (Settings, Secrets and variables, Actions), and gives the bot account the Triage role in the org
   repo, so the PR can be assigned to the user account with a review request. If the fork's
   Actions tab asks to enable workflows, the user account enables them. For `prumo.yml` to run on
   the PRs from the fork, the org repo must allow workflows from fork pull requests (Settings,
   Actions, General); without it, `prumo.yml` runs only on the push to `main` after the squash.
3. The bot account copies `sync-fork.yml`, `upstream-pr.yml`, `mirror.yml` and `prumo.yml` from
   `templates/workflows/` of bot-flow to `.github/workflows/` on its `dev`, and
   `templates/dependabot.yml` of bot-flow to `.github/dependabot.yml`. It pushes; the push opens
   the PR. `check.yml` is not copied: the repo writes its own.
4. The user account squashes the PR. From then on the fork follows the org repo.

A mirror also needs `.github/workflows/check.yml` in the org repo; without it the whole Mirror
workflow fails at startup on every `v*` tag push, even without `MIRROR_TOKEN`. For a mirror, the
user account also creates an empty public repo with the same name under its own account, and
pastes `MIRROR_TOKEN` in the org repo. On GitHub Free an org secret is not visible to private
repos, so paste it at repo level. Each release commit in the mirror takes the name and email of
the mirror owner's GitHub profile, so the mirror owner sets a public email in the account's
profile settings. The token expires (at most one year); then the mirror job fails until a new
token is pasted.

## The bot account's clone

An agent that works as the bot account keeps its own clone and its own login, never those of the
user account.

- Login: `gh auth login --hostname github.com --git-protocol https --web`, in a browser signed in
  as the bot account. Answer no when it asks to authenticate Git. Then check that
  `gh api user --jq .login` prints the bot account, and log out at once if it does not. Then
  `gh auth setup-git`.
- The login needs a working system keyring. If gh says it stored the token in plain text, log out.
- Each agent logs in on its own; `gh auth logout` there ends only that agent's login.
- Clone: `origin` is the bot's fork, where the agent pushes; `upstream` is the org repo, read only.
  With `git config checkout.defaultRemote origin`, `git switch dev` takes the fork's `dev`.

## Checks

`make check`: shellcheck, then `tests/run.sh`, the public suite. It holds the static checks of the
workflow and action files, the dry runs of each caller through its action (against a local git
repo with a stub of the GitHub API), and the prumo checks in `tests/prumo/`. `.prumo/check` is the
full check: `tests/run.sh`, then the private tests in `.prumo/tests/`. The tests need python3, jq
and PyYAML. When PyYAML is missing, they install a pinned version with pip, and they fail if it
still cannot be imported.

`tests/check-repo.sh DIR` checks a repo where the flow is installed. `DIR` is the top
of its git work tree. It checks that the four workflow copies in `DIR/.github/workflows/` equal the
ones in `templates/workflows/` of this repo, where the version in `@vX.Y.Z` may differ. It checks
that all bot-flow refs in the repo use one tag, that `DIR/.github/dependabot.yml` equals
`templates/dependabot.yml`, that `check.yml` exists, and that no tracked `AGENTS.md`, `CLAUDE.md`
or `llms.txt` is below the root (untracked folders, such as worktrees, do not count). The agent runs
it when it installs the flow, before the push.

## Action updates

Updating a repo is Dependabot only. On each new bot-flow release, Dependabot opens one PR per repo.
The PR moves the bot-flow tag in the repo's callers (`@vX.Y.Z`) to the new version (to be confirmed
in the first repo that moves to 0.18.0). The repo's CI runs on it, and the user account squashes it.
This is not a batch update: each repo gets its own PR, and nothing enters a repo without it.

The callers do not change, except their tag. A fix goes into the actions (the action folders), never
into the callers. A change in what a caller must hold is a MAJOR release, decided with the user
account, and only for a change that could not be foreseen. While the version is 0.x, it is a MINOR
release. In 0.19.0 the repository changed its name from `bot-flow` to `gh-bot-flow`, so the callers
call `rolfsimoes/gh-bot-flow`. Dependabot does not make that change; the bot account does it once in
each repo.

Dependabot is also meant to keep the pinned shas of the external actions current, in the action
files of bot-flow (to be confirmed with the first release). For each action it opens a PR that moves
the sha and its `# vX.Y.Z` comment to the new release. This repo has `.github/dependabot.yml`, which
watches its workflows and the action folders.

A package repo copies `templates/dependabot.yml` to `.github/dependabot.yml`. The template does not
exclude the four callers, so that Dependabot can move their bot-flow tag. So in a package,
Dependabot updates the package's own workflows, such as `release.yml` and `check.yml`, and the
bot-flow tag. The mirror leaves out `.github/dependabot.yml`, because that file names the flow
files.

The owner can start Dependabot at any time: on the repo page, Insights, Dependency graph,
Dependabot, "Check for updates". On a private repo, the dependency graph must be turned on first,
once, by the user account: `https://github.com/OWNER/REPO/settings/security_analysis` (the page
GitHub calls "Advanced Security" or "Code security").

A Dependabot security update in a package may change a caller in a way that is not a tag move; then
`tests/check-repo.sh` reports it as different. Report it to the user account. A fix goes into the
actions, not into the callers.

bot-flow itself is to be mirrored (see "Public mirror"), so the other repos can call its action
folders by tag.

Dependabot PRs are reviewed and squashed by the user account, like any other PR. They come from
Dependabot, not from the fork. A sha update in an action folder reaches the repos only through a new
release, so it bumps `VERSION` as a PATCH. A sha update only in bot-flow's own callers changes only
bot-flow and needs no release.
