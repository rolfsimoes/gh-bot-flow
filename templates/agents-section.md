<!-- bot-flow -->
## How a change gets in

- Work on `dev` of the fork, or on a branch of the list in `bot-flow-deliver.yml` (by default `dev`, `hotfix/`, `fix/`, `feat/` and `perf/`). Push to them only work that is finished, and that another agent or person, who did not write it, has read and found nothing that must be fixed. Keep other work in your clone or on a branch off the list.
- A push to a branch of the list starts the workflow `bot-flow-deliver.yml` of the fork. For another branch, `gh bot-flow deliver BRANCH` starts it. When its checks pass, it opens a draft pull request in the project, or adds the work to the one that waits. Never open a pull request by hand.
- Never push to the project in the organization, to the main branch of the fork, or to a branch `deliver/NAME` of the fork.
- For an urgent fix of published work that loses data, exposes a secret or gives a wrong result, start a branch `hotfix/NAME` of the fork from the main branch of the project, with only the fix, and push it. It gets its own pull request.
- A release is made when the owner asks for it. Before you give the tag command, run `gh bot-flow release vX.Y.Z`.
- The owner of the project marks the pull request ready and squashes it. Then take the updated `dev` before new work.
- More: https://github.com/rolfsimoes/gh-bot-flow/blob/main/docs/setup.md
<!-- /bot-flow -->
