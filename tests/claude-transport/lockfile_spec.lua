local lockfile = require("claude-transport.lockfile")
local uri_util = require("claude-transport.uri")

local function write_lock(dir, port, data)
	local path = dir .. "/" .. port .. ".lock"
	local f = assert(io.open(path, "w"))
	f:write(vim.json.encode(data))
	f:close()
	return path
end

describe("lockfile", function()
	local tmp
	before_each(function()
		tmp = vim.fn.tempname()
		vim.fn.mkdir(tmp, "p")
		lockfile.lock_dir = tmp
	end)
	after_each(function()
		vim.fn.delete(tmp, "rf")
	end)

	describe("generate_auth_token", function()
		it("produces a UUID v4 formatted token", function()
			local token = lockfile.generate_auth_token()
			assert.matches("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-4%x%x%x%-[89ab]%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$", token)
		end)

		it("does not derive tokens from math.random", function()
			-- If tokens come from math.random, forcing it constant makes them collide.
			local orig = math.random
			math.random = function()
				return 0
			end
			local ok, t1, t2 = pcall(function()
				return lockfile.generate_auth_token(), lockfile.generate_auth_token()
			end)
			math.random = orig
			assert.is_true(ok)
			assert.is_not.equal(t1, t2)
		end)
	end)

	describe("create", function()
		it("creates the lock file with owner-only permissions", function()
			local ok, path = lockfile.create(45001)
			assert.is_true(ok)
			assert.equals("rw-------", vim.fn.getfperm(path))
		end)

		it("never opens the final lock path for writing (atomic rename)", function()
			local final = tmp .. "/45002.lock"
			local wrote_final = false
			local orig_open = io.open
			io.open = function(p, mode) -- luacheck: ignore
				if p == final and mode and mode:find("w") then
					wrote_final = true
				end
				return orig_open(p, mode)
			end
			local ok = lockfile.create(45002)
			io.open = orig_open -- luacheck: ignore
			assert.is_true(ok)
			assert.is_false(wrote_final)
			local read_ok, token = lockfile.get_auth_token(45002)
			assert.is_true(read_ok)
			assert.is_string(token)
		end)

		it("leaves no temp files behind", function()
			assert.is_true(lockfile.create(45003))
			local leftovers = vim.fn.glob(tmp .. "/*.tmp", true, true)
			assert.equals(0, #leftovers)
		end)
	end)

	describe("get_workspace_folders", function()
		it("decodes the folders reported by language servers", function()
			local folder = tmp .. "/my project (é)"
			local original = vim.lsp.get_clients
			vim.lsp.get_clients = function()
				return { { config = { workspace_folders = { { uri = uri_util.from_fname(folder), name = "x" } } } } }
			end
			local ok, folders = pcall(lockfile.get_workspace_folders)
			vim.lsp.get_clients = original
			assert.is_true(ok, folders)
			assert.same({ vim.fn.getcwd(), folder }, folders)
		end)
	end)

	describe("is_pid_alive", function()
		it("treats the current process as alive", function()
			assert.is_true(lockfile.is_pid_alive(vim.fn.getpid()))
		end)

		it("treats an unused pid as dead", function()
			assert.is_false(lockfile.is_pid_alive(999999))
		end)

		it("treats a non-number as dead", function()
			assert.is_false(lockfile.is_pid_alive("nope"))
		end)
	end)

	describe("cleanup_stale", function()
		it("removes a Neovim lock whose owning process is gone", function()
			local path = write_lock(tmp, 12345, { pid = 999999, ideName = "Neovim", authToken = "token" })
			assert.same({ path }, lockfile.cleanup_stale())
			assert.equals(0, vim.fn.filereadable(path))
		end)

		it("keeps a lock whose owning process is alive", function()
			local path = write_lock(tmp, 23456, { pid = vim.fn.getpid(), ideName = "Neovim", authToken = "token" })
			lockfile.cleanup_stale()
			assert.equals(1, vim.fn.filereadable(path))
		end)

		it("never touches lock files it cannot attribute to a dead Neovim", function()
			-- Another IDE may be halfway through writing its lock file.
			local partial = tmp .. "/34567.lock"
			local empty = tmp .. "/34568.lock"
			vim.fn.writefile({ "{not valid json" }, partial)
			vim.fn.writefile({}, empty)
			local paths = {
				partial,
				empty,
				write_lock(tmp, 45678, { ideName = "Visual Studio Code", authToken = "token" }),
				write_lock(tmp, 45679, { pid = 999999, ideName = "Visual Studio Code", authToken = "token" }),
				write_lock(tmp, 45680, { pid = 999999, authToken = "token" }),
				write_lock(tmp, 45681, { ideName = "Neovim", authToken = "token" }),
			}
			assert.same({}, lockfile.cleanup_stale())
			for _, path in ipairs(paths) do
				assert.equals(1, vim.fn.filereadable(path), path)
			end
		end)
	end)
end)
