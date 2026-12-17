--- Tool implementation for getting diagnostics.

local uri_util = require("claude-transport.uri")
local util = require("claude-transport.tools.util")

local schema = {
	description = "Get language diagnostics (errors, warnings) from the editor",
	inputSchema = {
		type = "object",
		properties = {
			uri = {
				type = "string",
				description = "Optional file URI to get diagnostics for. If not provided, gets diagnostics for all open files.",
			},
		},
		additionalProperties = false,
		["$schema"] = "http://json-schema.org/draft-07/schema#",
	},
}

local SEVERITY_NAMES = {
	[vim.diagnostic.severity.ERROR] = "Error",
	[vim.diagnostic.severity.WARN] = "Warning",
	[vim.diagnostic.severity.INFO] = "Info",
	[vim.diagnostic.severity.HINT] = "Hint",
}

---Convert a diagnostic position to a 0-based LSP position (UTF-16 columns).
---@param bufnr integer
---@param lnum integer 0-based line
---@param col integer 0-based byte column
---@return table position
local function lsp_position(bufnr, lnum, col)
	local line = vim.api.nvim_buf_is_loaded(bufnr) and vim.api.nvim_buf_get_lines(bufnr, lnum, lnum + 1, false)[1]
	return { line = lnum, character = line and util.utf16_col(line, col) or col }
end

---@param diagnostic table A vim.Diagnostic
---@return table vscode_diagnostic
local function to_vscode(diagnostic)
	local bufnr, lnum, col = diagnostic.bufnr, diagnostic.lnum, diagnostic.col
	return {
		message = diagnostic.message,
		severity = SEVERITY_NAMES[diagnostic.severity] or "Info",
		range = {
			start = lsp_position(bufnr, lnum, col),
			["end"] = lsp_position(bufnr, diagnostic.end_lnum or lnum, diagnostic.end_col or col),
		},
		source = diagnostic.source,
		code = diagnostic.code and tostring(diagnostic.code) or nil,
	}
end

---Handles the getDiagnostics tool invocation.
---Claude Code calls this before and after its own edits and shows the model what
---is new. It only understands the VS Code result: one text item holding a JSON
---array of { uri, diagnostics }, with 0-based ranges and named severities.
---Anything else is dropped without an error.
---@param params table The input parameters for the tool
---@return table diagnostics MCP-compliant response with diagnostics data
local function handler(params)
	local logger = require("claude-transport.logger")
	logger.debug("getDiagnostics", "Called with params: " .. vim.inspect(params))

	local bufnr
	if params.uri then
		local uri = params.uri
		local filepath = vim.startswith(uri, "file://") and uri_util.to_fname(uri) or uri
		bufnr = util.find_buffer(filepath)
		if bufnr == -1 then
			error({
				code = -32001,
				message = "File not open",
				data = "File must be open to retrieve diagnostics: " .. filepath,
			})
		end
	end

	local files, by_uri = {}, {}
	for _, diagnostic in ipairs(vim.diagnostic.get(bufnr)) do
		local path = vim.api.nvim_buf_get_name(diagnostic.bufnr)
		if path ~= "" then
			local uri = uri_util.from_fname(path)
			if not by_uri[uri] then
				by_uri[uri] = { uri = uri, diagnostics = {} }
				files[#files + 1] = by_uri[uri]
			end
			table.insert(by_uri[uri].diagnostics, to_vscode(diagnostic))
		end
	end

	return {
		content = { { type = "text", text = vim.json.encode(files) } },
	}
end

return {
	name = "getDiagnostics",
	schema = schema,
	prepare = require("claude-transport.refresh").run,
	handler = handler,
}
