local M = {}

local logger = require("claude-transport.logger")
local api = require("claude-transport.api")

M.state = {
	config = require("claude-transport.config").defaults,
	server = nil,
	port = nil,
	auth_token = nil,
	initialized = false,
}

function M.setup(opts)
	opts = opts or {}

	local config = require("claude-transport.config")
	M.state.config = config.apply(opts)

	logger.setup(M.state.config)

	local unknown = config.unknown_options(opts)
	if #unknown > 0 then
		local valid = vim.tbl_keys(config.defaults)
		table.sort(valid)
		vim.notify(
			string.format(
				"Claude transport: ignoring unknown option(s): %s. Valid options: %s",
				table.concat(unknown, ", "),
				table.concat(valid, ", ")
			),
			vim.log.levels.WARN
		)
	end

	vim.api.nvim_create_user_command("ClaudeTransportStart", function()
		local ok, err = M.start()
		if not ok then
			logger.error("init", "Start failed: " .. tostring(err))
		end
	end, { desc = "Start Claude transport server" })

	vim.api.nvim_create_user_command("ClaudeTransportStop", function()
		local ok, err = M.stop()
		if not ok then
			logger.error("init", "Stop failed: " .. tostring(err))
		end
	end, { desc = "Stop Claude transport server" })

	vim.api.nvim_create_user_command("ClaudeTransportStatus", function()
		if M.is_running() then
			local port = M.get_port()
			local connected = M.is_connected()
			vim.notify(
				string.format(
					"Claude transport: running on port %d (%s)",
					port,
					connected and "connected" or "no clients"
				),
				vim.log.levels.INFO
			)
		else
			vim.notify("Claude transport: not running", vim.log.levels.INFO)
		end
	end, { desc = "Show Claude transport server status" })

	vim.api.nvim_create_user_command("ClaudeTransportSend", function(args)
		local ok, err = M.send_at_mention(args.line1, args.line2)
		if not ok then
			vim.notify("Claude transport: " .. tostring(err), vim.log.levels.WARN)
		end
	end, { range = true, desc = "Send the current selection to Claude as an @-mention" })

	if M.state.config.auto_start then
		M.start()
	end

	M.state.initialized = true
	return M
end

function M.start()
	if M.state.server then
		logger.warn("init", "Already running on port " .. tostring(M.state.port))
		return false, "Already running"
	end

	local server = require("claude-transport.server.init")
	local lockfile = require("claude-transport.lockfile")
	local tools = require("claude-transport.tools.init")

	if M.state.config.register_default_tools then
		tools.register_defaults()
	end

	local auth_token
	local auth_success, auth_result = pcall(function()
		return lockfile.generate_auth_token()
	end)

	if not auth_success then
		logger.error("init", "Failed to generate auth token: " .. tostring(auth_result))
		return false, auth_result
	end
	auth_token = auth_result

	local success, result = server.start(M.state.config, auth_token)
	if not success then
		logger.error("init", "Failed to start server: " .. tostring(result))
		return false, result
	end

	M.state.server = server
	M.state.port = tonumber(result)
	M.state.auth_token = auth_token

	pcall(lockfile.cleanup_stale)

	local lock_success, lock_result = lockfile.create(M.state.port, auth_token)
	if not lock_success then
		server.stop()
		M.state.server = nil
		M.state.port = nil
		M.state.auth_token = nil
		logger.error("init", "Failed to create lock file: " .. tostring(lock_result))
		return false, lock_result
	end

	local group = vim.api.nvim_create_augroup("ClaudeTransport", { clear = true })
	-- Claude Code picks an editor by comparing its directory with the lock file's
	-- workspace folders. Window-local and 'autochdir' changes are ignored, or the
	-- workspace would follow every buffer switch.
	vim.api.nvim_create_autocmd("DirChanged", {
		group = group,
		pattern = { "global", "tabpage" },
		callback = function()
			-- Same token as the running server; create() replaces the file atomically.
			local ok, err = lockfile.create(M.state.port, M.state.auth_token)
			if not ok then
				logger.warn("init", "Failed to update lock file: " .. tostring(err))
			end
		end,
	})
	require("claude-transport.refresh").enable(group)
	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = group,
		callback = function()
			if M.state.server then
				M.stop()
			end
		end,
	})

	local selection = require("claude-transport.selection")
	selection.enable(M.state.server, 50)

	logger.info("init", "Claude transport started on port " .. tostring(M.state.port))
	return true, M.state.port
end

function M.stop()
	if not M.state.server then
		return false, "Not running"
	end

	local selection = require("claude-transport.selection")
	selection.disable()

	pcall(vim.api.nvim_del_augroup_by_name, "ClaudeTransport")

	local lockfile = require("claude-transport.lockfile")
	lockfile.remove(M.state.port)

	M.state.server.stop()

	M.state.server = nil
	M.state.port = nil
	M.state.auth_token = nil

	logger.info("init", "Claude transport stopped")
	return true
end

function M.is_running()
	return M.state.server ~= nil
end

function M.get_port()
	return M.state.port
end

function M.get_connections()
	if not M.state.server then
		return {}
	end
	local server_module = require("claude-transport.server.init")
	return vim.tbl_filter(function(client)
		return client.handshake_complete
	end, server_module.get_status().clients or {})
end

function M.is_connected()
	return #M.get_connections() > 0
end

function M.broadcast(method, params)
	if not M.state.server then
		return false
	end
	return M.state.server.broadcast(method, params)
end

---Send a notification to one client.
---@return boolean ok Whether the message was handed to a connected client
---@return string? error
function M.send(connection_id, method, params)
	if not M.state.server then
		return false, "server not running"
	end
	return M.state.server.send({ id = connection_id }, method, params)
end

---Send a wire-format mention; omit line bounds to mention the whole file.
---@param file_path string
---@param start_line? number 0-based inclusive first line
---@param end_line? number 0-based inclusive last line
function M.notify_at_mention(file_path, start_line, end_line)
	return M.broadcast("at_mentioned", {
		filePath = file_path,
		lineStart = start_line,
		lineEnd = end_line,
	})
end

---Send the given line range of the current buffer to Claude as an @-mention.
---@param start_line number 1-based first line
---@param end_line number 1-based last line
---@return boolean ok
---@return string? error
function M.send_at_mention(start_line, end_line)
	if not M.is_running() then
		return false, "server not running"
	end
	if not M.is_connected() then
		return false, "no Claude client connected"
	end
	local file_path = vim.api.nvim_buf_get_name(0)
	if not file_path or file_path == "" then
		return false, "current buffer is not backed by a file"
	end
	-- Neovim ranges are 1-based; Claude's at_mentioned bounds are 0-based and inclusive.
	M.notify_at_mention(file_path, start_line - 1, end_line - 1)
	return true
end

function M.register_tool(name, schema, handler)
	local tools = require("claude-transport.tools.init")
	tools.register_tool(name, schema, handler)
end

function M.unregister_tool(name)
	local tools = require("claude-transport.tools.init")
	tools.unregister_tool(name)
end

function M.get_registered_tools()
	local tools = require("claude-transport.tools.init")
	return tools.get_tool_list()
end

---Listen to an event. Listeners stay registered across stop() and start().
function M.on(event, callback)
	api.on(event, callback)
end

---Remove a listener added with on().
function M.off(event, callback)
	api.off(event, callback)
end

return M
