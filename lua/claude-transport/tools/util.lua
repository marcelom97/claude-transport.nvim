--- Shared helpers for MCP tool implementations.

local M = {}

---Resolve a file path (absolute, relative, or ~-prefixed) to a loaded buffer
---by exact path comparison. Avoids vim.fn.bufnr()'s file-pattern matching,
---which can resolve a substring to the wrong buffer.
---@param file_path string
---@return integer bufnr The buffer number, or -1 if no buffer has that file open
function M.find_buffer(file_path)
	if type(file_path) ~= "string" or file_path == "" then
		return -1
	end
	local target = vim.fn.fnamemodify(file_path, ":p")
	-- Buffer names hold resolved paths (e.g. /var -> /private/var on macOS)
	local resolved = vim.loop.fs_realpath(target) or target
	for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_loaded(bufnr) then
			local name = vim.api.nvim_buf_get_name(bufnr)
			if name == target or name == resolved then
				return bufnr
			end
		end
	end
	return -1
end

---Convert a 0-based byte column to a 0-based UTF-16 code-unit offset (LSP semantics).
---@param line string|nil The line the column refers to
---@param byte_col number 0-based byte offset into the line
---@return number utf16_col
function M.utf16_col(line, byte_col)
	if not line or byte_col <= 0 then
		return 0
	end
	local idx = math.min(byte_col, #line)
	-- Neovim 0.11+ signature
	local ok, res = pcall(vim.str_utfindex, line, "utf-16", idx, false)
	if ok and type(res) == "number" then
		return res
	end
	-- Neovim 0.10 signature: returns (utf32, utf16)
	local ok2, _, u16 = pcall(vim.str_utfindex, line, idx)
	if ok2 and type(u16) == "number" then
		return u16
	end
	return byte_col
end

return M
