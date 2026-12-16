.PHONY: check

check:
	shellcheck gh-bot-flow tests/*.sh tests/fake/gh tests/prumo/*.sh
	bash tests/run.sh
