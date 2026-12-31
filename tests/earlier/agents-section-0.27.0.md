<!-- bot-flow -->
## How a change gets in

- Work and push on `dev` of the fork, at any time. It opens no pull request: never open one by hand.
- Never push to the project in the organization, nor to the main branch of the fork.
- When the work is finished, and another agent or person, who did not write it, has read the last commit and found nothing that must be fixed, run `gh bot-flow ready COMMIT`. The pull request that waits for the owner takes the new work.
- For an urgent fix of published work that loses data, exposes a secret or gives a wrong result, start a branch `hotfix/NAME` of the fork from the main branch of the project, with only the fix, and run `gh bot-flow ready hotfix/NAME`.
- A release is made when the owner asks for it. Before you give the tag command, run `gh bot-flow release vX.Y.Z`.
- The owner of the project reviews and squashes. Then take the updated `dev` before new work.
- More: https://github.com/rolfsimoes/gh-bot-flow/blob/main/docs/setup.md
<!-- /bot-flow -->
