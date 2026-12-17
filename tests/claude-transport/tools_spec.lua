local check_dirty = require("claude-transport.tools.check_document_dirty")
local open_file = require("claude-transport.tools.open_file")
local workspace_folders = require("claude-transport.tools.get_workspace_folders")
-- Pre-load lazily-required modules: tests below cd away from the repo root,
-- which breaks the relative runtimepath used by the test harness.
require("claude-transport.lockfile")
require("claude-transport.logger")

local function make_dir()
	local dir = vim.fn.tempname()
	vim.fn.mkdir(dir, "p")
	return dir
end

local function decode_first(res)
	return vim.json.decode(res.content[1].text)
end

describe("tools", function()
	local dir

	before_each(function()
		dir = make_dir()
	end)

	after_each(function()
		vim.cmd("normal! \27")
		vim.fn.delete(dir, "rf")
	end)

	describe("checkDocumentDirty buffer lookup", function()
		it("does not match a buffer by path substring", function()
			local full = dir .. "/notes.txt"
			vim.fn.writefile({ "hi" }, full)
			vim.cmd("edit " .. vim.fn.fnameescape(full))

			local res = check_dirty.handler({ filePath = "otes.txt" })
			assert.is_false(decode_first(res).success)
		end)

		it("finds a buffer by exact full path", function()
			local full = dir .. "/notes.txt"
			vim.fn.writefile({ "hi" }, full)
			vim.cmd("edit " .. vim.fn.fnameescape(full))

			local res = check_dirty.handler({ filePath = full })
			local decoded = decode_first(res)
			assert.is_true(decoded.success)
			assert.is_false(decoded.isDirty)
		end)
	end)

	describe("openFile", function()
		it("opens files whose names start with % literally", function()
			local weird = dir .. "/%weird.txt"
			vim.fn.writefile({ "hi" }, weird)
			-- Give % something to expand to if the implementation misuses expand()
			vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/other.txt"))

			local prev = vim.fn.getcwd()
			vim.cmd("cd " .. vim.fn.fnameescape(dir))
			local ok, res = pcall(open_file.handler, { filePath = "%weird.txt" })
			vim.cmd("cd " .. vim.fn.fnameescape(prev))

			assert.is_true(ok)
			assert.matches("%%weird%.txt", res.content[1].text)
		end)

		it("selects the requested line range with 1-based marks", function()
			local full = dir .. "/lines.txt"
			vim.fn.writefile({ "l1", "l2", "l3", "l4", "l5" }, full)

			local ok = pcall(open_file.handler, { filePath = full, startLine = 2, endLine = 3 })
			assert.is_true(ok)
			vim.cmd("normal! \27")
			assert.equals(2, vim.fn.getpos("'<")[2])
			assert.equals(3, vim.fn.getpos("'>")[2])
		end)

		it("finds endText on the same line as startText", function()
			local full = dir .. "/text.txt"
			vim.fn.writefile({ "foo bar baz" }, full)

			local ok, res = pcall(open_file.handler, { filePath = full, startText = "bar", endText = "baz" })
			assert.is_true(ok)
			assert.matches('selected text from "bar" to "baz"', res.content[1].text)
			vim.cmd("normal! \27")
			local s = vim.fn.getpos("'<")
			local e = vim.fn.getpos("'>")
			assert.equals(1, s[2])
			assert.equals(5, s[3]) -- 1-based col of "bar"
			assert.equals(1, e[2])
			assert.equals(11, e[3]) -- 1-based col of last char of "baz"
		end)

		it("selects a startText-only match on line 1", function()
			local full = dir .. "/start_only.txt"
			vim.fn.writefile({ "alpha beta", "gamma" }, full)

			local ok, res = pcall(open_file.handler, { filePath = full, startText = "beta" })
			assert.is_true(ok)
			assert.matches('selected text "beta"', res.content[1].text)
			vim.cmd("normal! \27")
			local s = vim.fn.getpos("'<")
			local e = vim.fn.getpos("'>")
			assert.equals(1, s[2])
			assert.equals(7, s[3]) -- 1-based col of "beta"
			assert.equals(1, e[2])
			assert.equals(10, e[3]) -- 1-based col of last char of "beta"
		end)

		it("places the end mark on the last character, not mid-byte, for multibyte lines", function()
			local full = dir .. "/multibyte.txt"
			vim.fn.writefile({ "héllo wörld…" }, full)

			local ok = pcall(open_file.handler, { filePath = full, startLine = 1, endLine = 1 })
			assert.is_true(ok)
			vim.cmd("normal! \27")
			local e = vim.fn.getpos("'>")
			-- "…" is 3 bytes; the mark must sit on its first byte.
			local line = "héllo wörld…"
			assert.equals(#line - 3 + 1, e[3])
		end)

		it("ignores empty startText and endText", function()
			local full = dir .. "/empty_text.txt"
			vim.fn.writefile({ "l1", "l2", "l3", "l4" }, full)
			vim.cmd("edit " .. vim.fn.fnameescape(full))
			vim.api.nvim_win_set_cursor(0, { 3, 1 })

			open_file.handler({ filePath = full, startText = "", endText = "" })
			assert.same({ 3, 1 }, vim.api.nvim_win_get_cursor(0))
			assert.equals("n", vim.api.nvim_get_mode().mode)
		end)

		describe("with another split focused", function()
			local full, editor_win, user_win, user_buf

			before_each(function()
				vim.cmd("silent! only")
				full = vim.loop.fs_realpath(dir) .. "/target.txt"
				vim.fn.writefile({ "t1", "t2", "t3 needle", "t4" }, full)
				-- find_main_editor_window() picks the first window; the user is in the second
				vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/first.txt"))
				editor_win = vim.api.nvim_get_current_win()
				vim.cmd("rightbelow vsplit " .. vim.fn.fnameescape(dir .. "/user.txt"))
				user_win = vim.api.nvim_get_current_win()
				user_buf = vim.api.nvim_get_current_buf()
				vim.api.nvim_buf_set_lines(user_buf, 0, -1, false, { "u1", "u2", "u3", "u4", "u5", "u6" })
				vim.api.nvim_win_set_cursor(user_win, { 5, 1 })
			end)

			after_each(function()
				vim.cmd("normal! \27")
				vim.cmd("silent! pclose!")
				vim.cmd("silent! only!")
				vim.cmd("silent! %bwipeout!")
			end)

			local function assert_user_untouched()
				assert.equals(user_win, vim.api.nvim_get_current_win())
				assert.equals(user_buf, vim.api.nvim_get_current_buf())
				assert.same({ 5, 1 }, vim.api.nvim_win_get_cursor(user_win))
				assert.same({ 0, 0 }, vim.api.nvim_buf_get_mark(user_buf, "<"))
				assert.equals("n", vim.api.nvim_get_mode().mode)
			end

			it("selects lines in the opened file, not the user's window", function()
				local res = open_file.handler({ filePath = full, startLine = 2, endLine = 3, makeFrontmost = false })
				assert_user_untouched()
				local buf = vim.api.nvim_win_get_buf(editor_win)
				assert.equals(full, vim.api.nvim_buf_get_name(buf))
				assert.equals(2, vim.api.nvim_buf_get_mark(buf, "<")[1])
				assert.equals(3, vim.api.nvim_buf_get_mark(buf, ">")[1])
				assert.equals(2, vim.api.nvim_win_get_cursor(editor_win)[1])
				assert.equals(4, decode_first(res).lineCount)
			end)

			it("selects matched text in the opened file, not the user's window", function()
				open_file.handler({ filePath = full, startText = "needle", makeFrontmost = false })
				assert_user_untouched()
				assert.same({ 3, 3 }, vim.api.nvim_win_get_cursor(editor_win))
			end)

			it("focuses the file and selects there when made frontmost", function()
				open_file.handler({ filePath = full, startText = "needle" })
				assert.equals(editor_win, vim.api.nvim_get_current_win())
				assert.equals("v", vim.api.nvim_get_mode().mode)
				assert.same({ 5, 1 }, vim.api.nvim_win_get_cursor(user_win))
			end)

			it("selects in the preview window when previewing", function()
				open_file.handler({ filePath = full, preview = true, startText = "needle", makeFrontmost = false })
				assert_user_untouched()
				local preview_win
				for _, win in ipairs(vim.api.nvim_list_wins()) do
					if vim.wo[win].previewwindow then
						preview_win = win
					end
				end
				assert.equals(full, vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(preview_win)))
				assert.same({ 3, 3 }, vim.api.nvim_win_get_cursor(preview_win))
			end)

			it("keeps the user's focus when it has to create a window", function()
				vim.bo[user_buf].buftype = "nofile"
				vim.bo[vim.api.nvim_win_get_buf(editor_win)].buftype = "nofile"
				open_file.handler({ filePath = full, startLine = 2, makeFrontmost = false })
				assert_user_untouched()
			end)
		end)
	end)

	describe("getLatestSelection", function()
		it("keeps the last selected text after leaving Visual mode", function()
			local selection = require("claude-transport.selection")
			local get_latest = require("claude-transport.tools.get_latest_selection")
			vim.cmd("enew!")
			vim.api.nvim_buf_set_lines(0, 0, -1, false, { "hello world" })
			selection.enable(nil, 10)
			vim.api.nvim_win_set_cursor(0, { 1, 0 })
			vim.cmd("normal! v4l")
			selection.update_selection()
			vim.cmd("normal! \27")
			selection.update_selection()
			vim.wait(100) -- the visual selection is demoted to a cursor position
			selection.update_selection()

			assert.equals("", selection.get_latest_selection().text)
			assert.equals("hello", decode_first(get_latest.handler({})).text)
			selection.disable()
			assert.is_false(decode_first(get_latest.handler({})).success)
		end)

		it("returns valid JSON when no selection exists", function()
			require("claude-transport.selection").state.latest_selection = nil
			local get_latest = require("claude-transport.tools.get_latest_selection")
			local res = get_latest.handler({})
			local ok, decoded = pcall(vim.json.decode, res.content[1].text)
			assert.is_true(ok)
			assert.is_false(decoded.success)
		end)
	end)

	describe("getWorkspaceFolders", function()
		it("emits percent-encoded file URIs", function()
			local spaced = dir .. "/work space"
			vim.fn.mkdir(spaced, "p")
			local prev = vim.fn.getcwd()
			vim.cmd("cd " .. vim.fn.fnameescape(spaced))

			local res = workspace_folders.handler({})
			vim.cmd("cd " .. vim.fn.fnameescape(prev))

			local decoded = decode_first(res)
			assert.matches("work%%20space$", decoded.folders[1].uri)
		end)
	end)
end)
