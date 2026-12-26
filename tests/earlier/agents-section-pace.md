<!-- bot-flow -->
## How a change gets in

- Work on `dev` of the fork. A push to it opens or updates the pull request: never open one by hand.
- Never push to the project in the organization, nor to the main branch of the fork.
- Push to `dev` only when the work is finished and 24 hours have passed since the last merge into the main branch of the project. Until then, keep the commits in the clone, or on another branch of the fork.
- After each push to `dev`, if the pull request is not a draft, make it one: `gh pr ready NUMBER --undo -R OWNER/REPO`.
- Mark it as ready, with `gh pr ready NUMBER -R OWNER/REPO`, only when the checks on GitHub pass and another agent or person, who did not write the change, has read the last commit and found nothing that must be fixed. This holds for docs too.
- Give the link of the pull request to the owner of the project only when it is ready.
- Ask for a release tag only when 3 days have passed since the last release.
- A fault found after a merge waits for the next pull request, and a fault found after a release waits for the next release. It is no reason for an earlier one.
- Only the owner of the project makes an exception to these times, for one case at a time. Ask for one only when published work loses data or exposes a secret.
- The owner of the project reviews and squashes. Then take the updated `dev` before new work.
- More: https://github.com/rolfsimoes/gh-bot-flow/blob/main/docs/setup.md
<!-- /bot-flow -->
