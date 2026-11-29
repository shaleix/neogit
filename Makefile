# Git config isolation for the suite goes through a throwaway HOME rather
# than GIT_CONFIG_GLOBAL/GIT_CONFIG_SYSTEM: those variables select the
# `git rev-parse` discovery fallback (see lua/neogit/lib/git/cli.lua), so
# setting them would take every open-flow test off the in-process path.
test:
	@test_home=$$(mktemp -d); \
	TEMP_DIR=$$TEMP_DIR TEST_FILES=$$TEST_FILES HOME=$$test_home XDG_CONFIG_HOME=$$test_home/.config NVIM_APPNAME=neogit-test nvim --headless -S "./tests/init.lua"

lint:
	selene --config selene/config.toml lua
	typos
	stylua --check --glob '!lua/neogit/lib/vendor/**' --glob '**/*.lua' lua tests

format:
	stylua --glob '!lua/neogit/lib/vendor/**' --glob '**/*.lua' lua tests

typecheck:
	llscheck --checklevel Error lua/

.PHONY: format lint typecheck
