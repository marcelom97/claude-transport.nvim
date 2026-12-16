local get_diagnostics = require("claude-transport.tools.get_diagnostics")
local uri_util = require("claude-transport.uri")

describe("getDiagnostics", function()
	local ns = vim.api.nvim_create_namespace("claude_transport_diagnostics_spec")
	local dir

	local function open_file(name, lines)
		local path = dir .. "/" .. name
		vim.fn.writefile(lines, path)
		vim.cmd("edit " .. vim.fn.fnameescape(path))
		local buf = vim.api.nvim_get_current_buf()
		return buf, uri_util.from_fname(vim.api.nvim_buf_get_name(buf))
	end

	-- Claude Code drops after-edit diagnostics unless the result is a single
	-- text item holding a JSON array of { uri, diagnostics }.
	local function call(params)
		local res = get_diagnostics.handler(params or {})
		assert.equals(1, #res.content)
		assert.equals("text", res.content[1].type)
		return vim.json.decode(res.content[1].text), res.content[1].text
	end

	before_each(function()
		dir = vim.fn.tempname()
		vim.fn.mkdir(dir, "p")
	end)

	after_each(function()
		vim.diagnostic.reset(ns)
		vim.cmd("silent! %bwipeout!")
		vim.fn.delete(dir, "rf")
	end)

	it("groups diagnostics by file in the VS Code shape", function()
		local a, a_uri = open_file("a b.lua", { "local x = BROKEN" })
		local b, b_uri = open_file("b.lua", { "one", "two" })
		vim.diagnostic.set(ns, a, {
			{
				lnum = 0,
				col = 10,
				end_lnum = 0,
				end_col = 16,
				severity = 1,
				message = "bad",
				source = "lint",
				code = 42,
			},
			{ lnum = 0, col = 0, end_lnum = 0, end_col = 5, severity = 2, message = "meh" },
		})
		vim.diagnostic.set(ns, b, {
			{ lnum = 1, col = 0, end_lnum = 1, end_col = 3, severity = 4, message = "hint" },
		})

		local by_uri = {}
		for _, file in ipairs((call())) do
			by_uri[file.uri] = file.diagnostics
		end

		table.sort(by_uri[a_uri], function(x, y)
			return x.message < y.message
		end)
		assert.same({
			{
				message = "bad",
				severity = "Error",
				source = "lint",
				code = "42",
				range = { start = { line = 0, character = 10 }, ["end"] = { line = 0, character = 16 } },
			},
			{
				message = "meh",
				severity = "Warning",
				range = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 5 } },
			},
		}, by_uri[a_uri])
		assert.equals(1, #by_uri[b_uri])
		assert.equals("Hint", by_uri[b_uri][1].severity)
	end)

	it("only reports the requested file", function()
		local a, a_uri = open_file("a.lua", { "x" })
		local b = open_file("b.lua", { "y" })
		vim.diagnostic.set(ns, a, { { lnum = 0, col = 0, severity = 3, message = "in a" } })
		vim.diagnostic.set(ns, b, { { lnum = 0, col = 0, severity = 3, message = "in b" } })

		local files = call({ uri = a_uri })
		assert.equals(1, #files)
		assert.equals(a_uri, files[1].uri)
		assert.equals("in a", files[1].diagnostics[1].message)
		assert.equals("Info", files[1].diagnostics[1].severity)
	end)

	it("reports columns in UTF-16 units", function()
		local buf = open_file("a.lua", { "é😀 = BROKEN" })
		-- "é😀 = " is 9 bytes but 6 UTF-16 units
		vim.diagnostic.set(ns, buf, { { lnum = 0, col = 9, end_lnum = 0, end_col = 15, message = "bad" } })
		local range = call()[1].diagnostics[1].range
		assert.equals(6, range.start.character)
		assert.equals(12, range["end"].character)
	end)

	it("returns an empty array, not an object, when there are none", function()
		local _, a_uri = open_file("a.lua", { "x" })
		local _, all_text = call()
		local _, one_text = call({ uri = a_uri })
		assert.equals("[]", all_text)
		assert.equals("[]", one_text)
	end)

	it("errors for a file that is not open", function()
		local ok, err = pcall(get_diagnostics.handler, { uri = uri_util.from_fname(dir .. "/nope.lua") })
		assert.is_false(ok)
		assert.equals(-32001, err.code)
	end)
end)
