# Contributing

Thank you for helping.

## Report a problem

Open an [issue](https://github.com/rolfsimoes/gh-bot-flow/issues) with:

- the command you ran, and what it printed
- the output of `gh bot-flow check`
- your system, and `gh --version`

Remove the names of private projects first. Never paste a token.

## Propose a change

1. Fork this repository and clone your fork.
2. Change the code, and add a test for it.
3. Run the tests: `make check`
4. Open a pull request. Keep it small.

The tests need `bash`, `git`, `jq`, `python3` with PyYAML, and
[`shellcheck`](https://www.shellcheck.net). They use a stand-in for `gh`, so nothing reaches GitHub.

When your change is accepted, it goes out in the next release. Your pull request stays open until then,
and the release marks it as merged, with your commits in the history.
