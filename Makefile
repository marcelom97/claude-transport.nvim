.PHONY: test lint format smoke

test:
	nvim --headless --noplugin -u tests/minimal_init.lua -c "PlenaryBustedDirectory tests/ {minimal_init='tests/minimal_init.lua',sequential=true}"

lint:
	luacheck lua tests
	stylua --check lua/ tests/ scripts/

format:
	stylua lua/ tests/ scripts/

smoke:
	nvim --headless --noplugin -u scripts/smoke.lua
