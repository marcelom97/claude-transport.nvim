local transport = require("claude-transport")

describe("send_at_mention", function()
	it("fails gracefully when the server is not running", function()
		local ok, err = transport.send_at_mention(1, 2)
		assert.is_false(ok)
		assert.is_string(err)
	end)
end)

describe("setup", function()
	local function warnings_from(opts)
		local original, seen = vim.notify, {}
		vim.notify = function(message, level)
			seen[#seen + 1] = { message = message, level = level }
		end
		local ok, err = pcall(transport.setup, opts)
		vim.notify = original
		assert.is_true(ok, err)
		return seen
	end

	it("warns once about options it does not know", function()
		local seen = warnings_from({ autostart = true, log_level = "error", pingInterval = 5 })
		assert.equals(1, #seen)
		assert.equals(vim.log.levels.WARN, seen[1].level)
		assert.matches("autostart, pingInterval", seen[1].message, 1, true)
		assert.matches("auto_start", seen[1].message, 1, true) -- lists the valid names
	end)

	it("stays silent for valid options", function()
		assert.same({}, warnings_from(vim.deepcopy(require("claude-transport.config").defaults)))
		assert.same({}, warnings_from({ port_range = { 20000, 30000 } }))
		assert.same({}, warnings_from(nil))
		assert.same({}, warnings_from({}))
	end)
end)

describe("lifecycle", function()
	local lockfile = require("claude-transport.lockfile")
	local tmp

	before_each(function()
		tmp = vim.fn.tempname()
		vim.fn.mkdir(tmp, "p")
		lockfile.lock_dir = tmp
	end)

	after_each(function()
		pcall(transport.stop)
		vim.fn.delete(tmp, "rf")
	end)

	local function read_lock(port)
		return vim.json.decode(table.concat(vim.fn.readfile(tmp .. "/" .. port .. ".lock"), "\n"))
	end

	it("keeps the lock file's workspace in step with the working directory", function()
		local original = vim.fn.getcwd()
		local other = vim.loop.fs_realpath(tmp) .. "/other project"
		vim.fn.mkdir(other, "p")
		transport.setup({})
		local ok, port = transport.start()
		assert.is_true(ok)
		local before = read_lock(port)
		assert.equals(original, before.workspaceFolders[1])

		vim.cmd("cd " .. vim.fn.fnameescape(other))
		local after = read_lock(port)
		vim.cmd("cd " .. vim.fn.fnameescape(original))

		assert.equals(other, after.workspaceFolders[1])
		-- A new token here would lock out every client: the server keeps the old one.
		assert.equals(before.authToken, after.authToken)
		assert.equals(original, read_lock(port).workspaceFolders[1])
	end)

	it("does not recreate the lock file when the directory changes after stop", function()
		local original = vim.fn.getcwd()
		transport.setup({})
		local ok, port = transport.start()
		assert.is_true(ok)
		transport.stop()
		vim.cmd("cd " .. vim.fn.fnameescape(tmp))
		vim.cmd("cd " .. vim.fn.fnameescape(original))
		assert.equals(0, vim.fn.filereadable(tmp .. "/" .. port .. ".lock"))
	end)

	it("clears its autocmds on stop", function()
		transport.setup({})
		local ok = transport.start()
		assert.is_true(ok)
		transport.stop()

		local got, autocmds = pcall(vim.api.nvim_get_autocmds, { group = "ClaudeTransport" })
		assert.is_true(not got or #autocmds == 0)
	end)
end)
