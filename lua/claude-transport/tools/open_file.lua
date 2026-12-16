--- Tool implementation for opening a file.

local schema = {
	description = "Open a file in the editor and optionally select a range of text",
	inputSchema = {
		type = "object",
		properties = {
			filePath = {
				type = "string",
				description = "Path to the file to open",
			},
			preview = {
				type = "boolean",
				description = "Whether to open the file in preview mode",
				default = false,
			},
			startLine = {
				type = "integer",
				description = "Optional: Line number to start selection",
			},
			endLine = {
				type = "integer",
				description = "Optional: Line number to end selection",
			},
			startText = {
				type = "string",
				description = "Text pattern to find the start of the selection range. Selects from the beginning of this match.",
			},
			endText = {
				type = "string",
				description = "Text pattern to find the end of the selection range. Selects up to the end of this match. If not provided, only the startText match will be selected.",
			},
			selectToEndOfLine = {
				type = "boolean",
				description = "If true, selection will extend to the end of the line containing the endText match.",
				default = false,
			},
			makeFrontmost = {
				type = "boolean",
				description = "Whether to make the file the active editor tab. If false, the file will be opened in the background without changing focus.",
				default = true,
			},
		},
		required = { "filePath" },
		additionalProperties = false,
		["$schema"] = "http://json-schema.org/draft-07/schema#",
	},
}

---Finds a suitable main editor window to open files in.
---Excludes terminals, sidebars, and floating windows.
---@return integer? win_id Window ID of the main editor window, or nil if not found
local function find_main_editor_window()
	local windows = vim.api.nvim_list_wins()

	for _, win in ipairs(windows) do
		local buf = vim.api.nvim_win_get_buf(win)
		local buftype = vim.api.nvim_get_option_value("buftype", { buf = buf })
		local filetype = vim.api.nvim_get_option_value("filetype", { buf = buf })
		local win_config = vim.api.nvim_win_get_config(win)

		-- Check if this is a suitable window
		local is_suitable = true

		-- Skip floating windows
		if win_config.relative and win_config.relative ~= "" then
			is_suitable = false
		end

		-- Skip special buffer types
		if is_suitable and (buftype == "terminal" or buftype == "nofile" or buftype == "prompt") then
			is_suitable = false
		end

		-- Skip known sidebar filetypes
		if
			is_suitable
			and (
				filetype == "neo-tree"
				or filetype == "neo-tree-popup"
				or filetype == "NvimTree"
				or filetype == "oil"
				or filetype == "minifiles"
				or filetype == "netrw"
				or filetype == "aerial"
				or filetype == "tagbar"
			)
		then
			is_suitable = false
		end

		-- This looks like a main editor window
		if is_suitable then
			return win
		end
	end

	return nil
end

---Byte column (0-based) of the first byte of the character containing the
---1-based byte position `col` in `line_text`. A mark set on a continuation
---byte of a multibyte character lands mid-character.
---@param line_text string
---@param col number 1-based byte position of the selection's last byte
---@return number mark_col 0-based column suitable for nvim_buf_set_mark
local function mark_col(line_text, col)
	col = math.min(col, #line_text)
	if col <= 0 then
		return 0
	end
	local ok, offset = pcall(vim.str_utf_start, line_text, col)
	if ok and type(offset) == "number" then
		col = col + offset
	end
	return col - 1
end

---Window in the current tabpage showing the `:pedit` preview.
---@return integer? win_id
local function find_preview_window()
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		if vim.wo[win].previewwindow then
			return win
		end
	end
end

--- Handles the openFile tool invocation.
--- Opens a file in the editor with optional selection.
---@param params table The input parameters for the tool
---@return table MCP-compliant response with content array
local function handler(params)
	if not params.filePath then
		error({ code = -32602, message = "Invalid params", data = "Missing filePath parameter" })
	end

	-- fnamemodify(":p") resolves relative paths and "~" without expand()'s
	-- special treatment of "%", "#", and wildcards, which are valid in filenames.
	local file_path = vim.fn.fnamemodify(params.filePath, ":p")

	if vim.fn.filereadable(file_path) == 0 then
		-- Using a generic error code for tool-specific operational errors
		error({ code = -32000, message = "File operation error", data = "File not found: " .. file_path })
	end

	-- Set default values for optional parameters
	local preview = params.preview or false
	local make_frontmost = params.makeFrontmost ~= false -- default true
	local select_to_end_of_line = params.selectToEndOfLine or false
	-- An empty string matches everywhere; treat it as not provided.
	local start_text = params.startText ~= "" and params.startText or nil
	local end_text = params.endText ~= "" and params.endText or nil

	local message = "Opened file: " .. file_path

	local user_win = vim.api.nvim_get_current_win()
	local target_win = find_main_editor_window()

	if target_win then
		-- Open file in the target window
		vim.api.nvim_win_call(target_win, function()
			if preview then
				vim.cmd("pedit " .. vim.fn.fnameescape(file_path))
			else
				vim.cmd("edit " .. vim.fn.fnameescape(file_path))
			end
		end)
	else
		-- Fallback: Create a new window if no suitable window found
		-- Try to move to a better position
		vim.cmd("wincmd t") -- Go to top-left
		vim.cmd("wincmd l") -- Move right (to middle if layout is left|middle|right)

		-- If we're still in a special window, create a new split
		local buf = vim.api.nvim_win_get_buf(vim.api.nvim_get_current_win())
		local buftype = vim.api.nvim_get_option_value("buftype", { buf = buf })

		if buftype == "terminal" or buftype == "nofile" then
			vim.cmd("vsplit")
		end

		if preview then
			vim.cmd("pedit " .. vim.fn.fnameescape(file_path))
		else
			vim.cmd("edit " .. vim.fn.fnameescape(file_path))
		end
		target_win = vim.api.nvim_get_current_win()
	end

	-- Everything below works on the window showing the file, which is not the
	-- current one when makeFrontmost is false.
	local file_win = preview and find_preview_window() or target_win
	local file_buf = vim.api.nvim_win_get_buf(file_win)
	vim.api.nvim_set_current_win(make_frontmost and file_win or user_win)

	-- Select from (1-based line, 0-based column) to the same, inclusive. Visual
	-- mode always belongs to the focused window, so a background file only gets
	-- its cursor and '< '> marks set; `gv` there selects the range.
	local function select_range(start_line, start_col, end_line, end_col)
		vim.api.nvim_buf_set_mark(file_buf, "<", start_line, start_col, {})
		vim.api.nvim_buf_set_mark(file_buf, ">", end_line, end_col, {})
		vim.api.nvim_win_set_cursor(file_win, { start_line, start_col })
		if make_frontmost then
			vim.cmd("normal! gv")
		end
	end

	-- Handle text selection by line numbers
	if params.startLine or params.endLine then
		local line_count = vim.api.nvim_buf_line_count(file_buf)
		local start_line = math.max(1, math.min(params.startLine or 1, line_count))
		local end_line = math.max(start_line, math.min(params.endLine or start_line, line_count))

		-- Marks are (1,0)-indexed: 1-based line, 0-based column
		local end_line_text = vim.api.nvim_buf_get_lines(file_buf, end_line - 1, end_line, false)[1] or ""
		select_range(start_line, 0, end_line, mark_col(end_line_text, #end_line_text))

		message = "Opened file and selected lines " .. start_line .. " to " .. end_line
	end

	-- Handle text pattern selection
	if start_text then
		local lines = vim.api.nvim_buf_get_lines(file_buf, 0, -1, false)
		local start_line_idx, start_col_idx
		local end_line_idx, end_col_idx

		-- Find start text
		for line_idx, line in ipairs(lines) do
			local col_idx = string.find(line, start_text, 1, true) -- plain text search
			if col_idx then
				start_line_idx = line_idx - 1 -- Convert to 0-based
				start_col_idx = col_idx - 1 -- Convert to 0-based
				break
			end
		end

		if start_line_idx then
			-- Find end text if provided
			if end_text then
				-- lines is 1-based, start_line_idx is 0-based, so this loop begins
				-- on the start line itself; search after the startText match there.
				for line_idx = start_line_idx + 1, #lines do
					local line = lines[line_idx]
					if line then
						local init = 1
						if line_idx == start_line_idx + 1 then
							init = start_col_idx + string.len(start_text) + 1
						end
						local col_idx = string.find(line, end_text, init, true)
						if col_idx then
							end_line_idx = line_idx
							end_col_idx = col_idx + string.len(end_text) - 1
							if select_to_end_of_line then
								end_col_idx = string.len(line)
							end
							break
						end
					end
				end

				if end_line_idx then
					message = 'Opened file and selected text from "' .. start_text .. '" to "' .. end_text .. '"'
				else
					-- End text not found, select only start text
					end_line_idx = start_line_idx + 1
					end_col_idx = start_col_idx + string.len(start_text)
					message = 'Opened file and positioned at "'
						.. start_text
						.. '" (end text "'
						.. end_text
						.. '" not found)'
				end
			else
				-- Only start text provided
				end_line_idx = start_line_idx + 1
				end_col_idx = start_col_idx + string.len(start_text)
				message = 'Opened file and selected text "' .. start_text .. '"'
			end

			-- Apply the selection; marks are (1,0)-indexed. end_line_idx is
			-- 1-based and end_col_idx is the 1-based byte position of the
			-- selection's last byte in every branch above.
			select_range(
				start_line_idx + 1,
				start_col_idx,
				end_line_idx,
				mark_col(lines[end_line_idx] or "", end_col_idx)
			)
			-- Center the selection in the window
			if make_frontmost then
				vim.cmd("normal! zz")
			else
				vim.api.nvim_win_call(file_win, function()
					vim.cmd("normal! zz")
				end)
			end
		else
			message = 'Opened file, but text "' .. start_text .. '" not found'
		end
	end

	-- Return format based on makeFrontmost parameter
	if make_frontmost then
		-- Simple message format when makeFrontmost=true
		return {
			content = {
				{
					type = "text",
					text = message,
				},
			},
		}
	else
		-- Detailed JSON format when makeFrontmost=false
		local detailed_info = {
			success = true,
			filePath = file_path,
			languageId = vim.api.nvim_get_option_value("filetype", { buf = file_buf }),
			lineCount = vim.api.nvim_buf_line_count(file_buf),
		}

		return {
			content = {
				{
					type = "text",
					text = vim.json.encode(detailed_info),
				},
			},
		}
	end
end

return {
	name = "openFile",
	schema = schema,
	handler = handler,
}
