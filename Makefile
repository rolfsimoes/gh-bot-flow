.PHONY: check

check:
	shellcheck gh-bot-flow commands/*.sh tests/*.sh tests/fake/gh \
		tests/fake-commands/gh
	bash tests/parallel.sh tests/run.sh tests/extension.sh tests/commands.sh
