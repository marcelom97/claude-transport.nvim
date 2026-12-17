--- Brings diagnostics up to date with files changed outside Neovim.
--- Claude Code asks for diagnostics within milliseconds of writing a file, before
--- Neovim has reloaded it and the language server has answered. Errors missing
--- from that answer are never shown: the next request treats them as old.

local M = {}

-- Servers publish in bursts (gopls: about 100 ms apart), so wait for a pause.
local QUIET_MS = 200
-- Claude Code 2.1.350 used answers that took 1.5 s and ignored those that took 3 s.
local MAX_WAIT_MS = 1500
local POLL_MS = 25

---Reloaded buffers whose diagnostics may still be on their way.
---@type table<integer, { reloaded: number, published: number? }>
local pending = {}

local function now()
	return vim.loop.hrtime() / 1e6
end

---Track reloads and diagnostics.
---@param group integer|string Autocommand group that owns the tracking
function M.enable(group)
	pending = {}
	vim.api.nvim_create_autocmd("FileChangedShellPost", {
		group = group,
		callback = function(args)
			pending[args.buf] = { reloaded = now() }
		end,
	})
	vim.api.nvim_create_autocmd("DiagnosticChanged", {
		group = group,
		callback = function(args)
			if pending[args.buf] then
				pending[args.buf].published = now()
			end
		end,
	})
end

---Reload buffers whose file changed on disk. Skips those where `:checktime`
---would ask the user what to do: unsaved changes or 'noautoread'.
local function reload_changed()
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" and not vim.bo[buf].modified then
			local autoread = vim.bo[buf].autoread
			if autoread == nil then
				autoread = vim.go.autoread
			end
			if autoread and vim.api.nvim_buf_get_name(buf) ~= "" then
				pcall(vim.cmd, "checktime " .. buf)
			end
		end
	end
end

local function is_settled()
	for buf, state in pairs(pending) do
		local waiting = vim.api.nvim_buf_is_loaded(buf) and #vim.lsp.get_clients({ bufnr = buf }) > 0
		if waiting and state.published then
			waiting = now() - state.published < QUIET_MS
		elseif waiting then
			waiting = now() - state.reloaded < MAX_WAIT_MS
		end
		if not waiting then
			pending[buf] = nil
		end
	end
	return next(pending) == nil
end

---Reload changed files, then call `done` once their diagnostics have settled.
---Calls it right away when there is nothing to wait for, and never later than
---MAX_WAIT_MS. Does not block the editor.
---@param done fun()
function M.run(done)
	local started = now()
	reload_changed()
	if is_settled() then
		return done()
	end

	local timer = assert(vim.loop.new_timer())
	timer:start(
		POLL_MS,
		POLL_MS,
		vim.schedule_wrap(function()
			if timer:is_closing() then
				return
			end
			if is_settled() or now() - started >= MAX_WAIT_MS then
				timer:stop()
				timer:close()
				done()
			end
		end)
	)
end

return M
