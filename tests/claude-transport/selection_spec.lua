local selection = require("claude-transport.selection")

local function scratch_buffer(lines)
	vim.cmd("enew!")
	local buf = vim.api.nvim_get_current_buf()
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	return buf
end

describe("selection", function()
	after_each(function()
		-- Leave any lingering visual mode and clean up timers
		vim.cmd("normal! \27")
		if selection.state.debounce_timer then
			pcall(function()
				selection.state.debounce_timer:stop()
				selection.state.debounce_timer:close()
			end)
			selection.state.debounce_timer = nil
		end
		selection.state.latest_selection = nil
	end)

	describe("get_visual_selection", function()
		it("extracts a rectangular block in visual block mode", function()
			scratch_buffer({ "abcd", "efgh", "ijkl" })
			vim.api.nvim_win_set_cursor(0, { 1, 0 })
			vim.cmd("normal! \22jl")
			local sel = selection.get_visual_selection()
			assert.is_table(sel)
			assert.equals("ab\nef", sel.text)
		end)

		it("reports UTF-16 character offsets for multibyte charwise selections", function()
			scratch_buffer({ "αβcd" })
			vim.api.nvim_win_set_cursor(0, { 1, 0 })
			vim.cmd("normal! v2l")
			local sel = selection.get_visual_selection()
			assert.is_table(sel)
			assert.equals("αβc", sel.text)
			-- α and β are 2 bytes but 1 UTF-16 unit each; selection ends after "c"
			assert.equals(0, sel.selection.start.character)
			assert.equals(3, sel.selection["end"].character)
		end)

		local function select_keys(lines, cursor, keys)
			scratch_buffer(lines)
			vim.api.nvim_win_set_cursor(0, cursor)
			vim.cmd("normal! " .. keys)
			local sel = selection.get_visual_selection()
			assert.is_table(sel)
			assert.is_true(require("claude-transport.server.utils").is_valid_utf8(sel.text))
			return sel
		end

		it("includes the whole last character when it is multibyte", function()
			local sel = select_keys({ "un café noir" }, { 1, 0 }, "v6l")
			assert.equals("un café", sel.text)
			assert.equals(0, sel.selection.start.character)
			assert.equals(7, sel.selection["end"].character)
		end)

		it("includes a multibyte character when selecting backwards from it", function()
			local sel = select_keys({ "un café noir" }, { 1, 6 }, "v3h")
			assert.equals("café", sel.text)
			assert.equals(3, sel.selection.start.character)
			assert.equals(7, sel.selection["end"].character)
		end)

		it("counts a trailing emoji as two UTF-16 units", function()
			local sel = select_keys({ "ab😀cd" }, { 1, 0 }, "v2l")
			assert.equals("ab😀", sel.text)
			assert.equals(4, sel.selection["end"].character)
		end)

		it("keeps combining marks with the last character", function()
			local sel = select_keys({ "e\204\129x" }, { 1, 0 }, "v")
			assert.equals("e\204\129", sel.text)
			assert.equals(2, sel.selection["end"].character)
		end)

		it("ends a multi-line selection on a whole character", function()
			local sel = select_keys({ "één", "twéé" }, { 1, 0 }, "vj2l")
			assert.equals("één\ntwé", sel.text)
			assert.equals(1, sel.selection["end"].line)
			assert.equals(3, sel.selection["end"].character)
		end)

		it("keeps whole characters in visual block mode", function()
			local sel = select_keys({ "aéb", "éab", "abé" }, { 1, 0 }, "\22jjl")
			assert.equals("aé\néa\nab", sel.text)
		end)

		it("handles empty lines and selections past the end of the line", function()
			assert.equals("", select_keys({ "" }, { 1, 0 }, "v").text)
			assert.equals("é", select_keys({ "é", "b" }, { 1, 0 }, "v$").text)
			assert.equals("a\n", select_keys({ "a", "", "b" }, { 1, 0 }, "vj").text)
		end)

		it("leaves out the last character when 'selection' is exclusive", function()
			vim.o.selection = "exclusive"
			local ok, sel = pcall(select_keys, { "aébc" }, { 1, 0 }, "v2l")
			vim.o.selection = "inclusive"
			assert.is_true(ok, sel)
			assert.equals("aé", sel.text)
			assert.equals(2, sel.selection["end"].character)
		end)

		it("extracts whole lines in linewise mode", function()
			local sel = select_keys({ "é one", "twö", "three" }, { 1, 1 }, "Vj")
			assert.equals("é one\ntwö", sel.text)
			assert.equals(0, sel.selection.start.character)
			assert.equals(3, sel.selection["end"].character)
		end)
	end)

	describe("get_cursor_position", function()
		it("reports UTF-16 character offsets for multibyte lines", function()
			scratch_buffer({ "ααx" })
			vim.api.nvim_win_set_cursor(0, { 1, 4 })
			local pos = selection.get_cursor_position()
			assert.equals(2, pos.selection.start.character)
		end)

		it("percent-encodes the fileUrl", function()
			local dir = vim.fn.tempname()
			vim.fn.mkdir(dir, "p")
			local path = dir .. "/a b.txt"
			vim.fn.writefile({ "hello" }, path)
			vim.cmd("edit " .. vim.fn.fnameescape(path))
			local pos = selection.get_cursor_position()
			assert.matches("a%%20b%.txt$", pos.fileUrl)
			vim.fn.delete(dir, "rf")
		end)
	end)

	describe("debounce_update", function()
		it("closes the previous debounce timer instead of leaking it", function()
			selection.debounce_update()
			local t1 = selection.state.debounce_timer
			assert.is_not_nil(t1)
			selection.debounce_update()
			assert.is_true(t1:is_closing())
		end)
	end)
end)
