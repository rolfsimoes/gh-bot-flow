.PHONY: check

check:
	shellcheck gh-bot-flow tests/*.sh tests/fake/gh
	bash tests/run.sh
