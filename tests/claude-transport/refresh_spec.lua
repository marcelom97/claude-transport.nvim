local server = require("claude-transport.server.init")
local tools = require("claude-transport.tools.init")
local refresh = require("claude-transport.refresh")
local uri_util = require("claude-transport.uri")
require("claude-transport.tools.get_diagnostics")
require("claude-transport.logger")

local function now()
	return vim.loop.hrtime() / 1e6
end

describe("diagnostics after an outside edit", function()
	local dir, path, buf, group, client_id
	local original_send, responses

	-- In-process language server that flags lines containing BROKEN. `publish`
	-- decides when and how often it answers a change.
	local function start_lsp(publish)
		local function diagnostics_for(text)
			local result = {}
			for i, line in ipairs(vim.split(text, "\n")) do
				local col = line:find("BROKEN", 1, true)
				if col then
					result[#result + 1] = {
						range = {
							start = { line = i - 1, character = col - 1 },
							["end"] = { line = i - 1, character = col + 5 },
						},
						severity = 1,
						message = "BROKEN is not allowed",
					}
				end
			end
			return result
		end
		client_id = vim.lsp.start({
			name = "fake",
			root_dir = dir,
			cmd = function(dispatchers)
				local closing = false
				return {
					request = function(method, _, callback)
						callback(nil, method == "initialize" and { capabilities = { textDocumentSync = 1 } } or nil)
						return true, 1
					end,
					notify = function(method, params)
						local text = method == "textDocument/didOpen" and params.textDocument.text
							or method == "textDocument/didChange" and params.contentChanges[1].text
						if text then
							publish(function(override)
								dispatchers.notification("textDocument/publishDiagnostics", {
									uri = params.textDocument.uri,
									diagnostics = override or diagnostics_for(text),
								})
							end)
						end
						return true
					end,
					is_closing = function()
						return closing
					end,
					terminate = function()
						closing = true
					end,
				}
			end,
		}, {
			-- Neovim 0.10 would hand back the stopped server of an earlier test.
			reuse_client = function()
				return false
			end,
		})
		vim.wait(1000, function()
			return #vim.lsp.get_clients({ bufnr = buf }) > 0
		end, 10)
		vim.wait(400) -- let the initial publish settle
	end

	local function write_outside(lines)
		local f = assert(io.open(path, "w"))
		f:write(table.concat(lines, "\n") .. "\n")
		f:close()
	end

	local function request(arguments)
		responses = {}
		server._handle_request({ id = "test" }, {
			id = 1,
			method = "tools/call",
			params = { name = "getDiagnostics", arguments = arguments or {} },
		})
	end

	-- Returns the messages in the answer and how long it took.
	local function ask(arguments)
		local started = now()
		request(arguments)
		vim.wait(5000, function()
			return #responses > 0
		end, 5)
		local elapsed = now() - started
		assert.equals(1, #responses)
		local messages = {}
		for _, file in ipairs(vim.json.decode(responses[1].result.content[1].text)) do
			for _, diagnostic in ipairs(file.diagnostics) do
				messages[#messages + 1] = diagnostic.message
			end
		end
		return messages, elapsed
	end

	before_each(function()
		dir = vim.loop.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) .. "/refresh"
		vim.fn.mkdir(dir, "p")
		path = dir .. "/a.txt"
		write_outside({ "fine" })
		vim.cmd("edit " .. vim.fn.fnameescape(path))
		buf = vim.api.nvim_get_current_buf()
		group = vim.api.nvim_create_augroup("claude_transport_refresh_spec", { clear = true })
		refresh.enable(group)
		server.register_handlers()
		tools.register_defaults()
		original_send = server.send_response
		server.send_response = function(_, id, result, err)
			responses[#responses + 1] = { id = id, result = result, err = err }
		end
	end)

	after_each(function()
		server.send_response = original_send
		vim.api.nvim_del_augroup_by_id(group)
		if client_id then
			local client = vim.lsp.get_client_by_id(client_id)
			if client and vim.fn.has("nvim-0.11") == 1 then
				client:stop(true)
			elseif client then
				client.stop(true)
			end
			client_id = nil
		end
		vim.cmd("silent! %bwipeout!")
		vim.fn.delete(dir, "rf")
	end)

	local function publish_after(ms)
		return function(publish)
			vim.defer_fn(publish, ms)
		end
	end

	it("reports an error written just before the request", function()
		start_lsp(publish_after(100))
		write_outside({ "BROKEN" })
		local messages, elapsed = ask()
		assert.same({ "BROKEN is not allowed" }, messages)
		assert.is_true(elapsed < 1200, "took " .. elapsed)
	end)

	it("stops reporting an error that was just fixed", function()
		write_outside({ "BROKEN" })
		vim.cmd("checktime " .. buf)
		start_lsp(publish_after(100))
		write_outside({ "fine again" })
		assert.same({}, (ask({ uri = uri_util.from_fname(path) })))
	end)

	it("waits for the last publish of a burst", function()
		start_lsp(function(publish)
			vim.defer_fn(function()
				publish({})
			end, 20)
			vim.defer_fn(publish, 140)
		end)
		write_outside({ "BROKEN" })
		assert.same({ "BROKEN is not allowed" }, (ask()))
	end)

	it("also waits when Neovim had already reloaded the file", function()
		start_lsp(publish_after(200))
		write_outside({ "BROKEN" })
		vim.cmd("checktime " .. buf)
		assert.same({ "BROKEN is not allowed" }, (ask()))
	end)

	it("answers before Claude Code gives up when the server stays silent", function()
		local silent = false
		start_lsp(function(publish)
			if not silent then
				publish()
			end
		end)
		silent = true
		write_outside({ "BROKEN" })
		local messages, elapsed = ask()
		assert.same({}, messages)
		assert.is_true(elapsed >= 1300 and elapsed < 2000, "took " .. elapsed)
	end)

	it("does not block the editor while waiting", function()
		start_lsp(publish_after(200))
		write_outside({ "BROKEN" })
		request()
		assert.equals(0, #responses)
		assert.same({ "BROKEN" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
		vim.wait(3000, function()
			return #responses > 0
		end, 5)
		assert.equals(1, #responses)
	end)

	it("answers at once when no file changed", function()
		start_lsp(publish_after(10))
		request()
		assert.equals(1, #responses)
	end)

	it("reloads but does not wait when no language server is attached", function()
		write_outside({ "changed" })
		request()
		assert.equals(1, #responses)
		assert.same({ "changed" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
	end)

	it("never touches a buffer with unsaved changes", function()
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "unsaved work" })
		write_outside({ "changed on disk" })
		request()
		assert.equals(1, #responses)
		assert.same({ "unsaved work" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
		assert.is_true(vim.bo[buf].modified)
	end)

	it("respects 'noautoread'", function()
		vim.bo[buf].autoread = false
		write_outside({ "changed on disk" })
		request()
		assert.equals(1, #responses)
		assert.same({ "fine" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
	end)
end)
