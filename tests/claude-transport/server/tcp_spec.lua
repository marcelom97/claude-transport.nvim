local tcp = require("claude-transport.server.tcp")

local TOKEN = "tcp-spec-token-0123456789"

describe("tcp server", function()
	it("fails gracefully when every port in the range is taken", function()
		local blocker = vim.loop.new_tcp()
		blocker:bind("127.0.0.1", 0)
		blocker:listen(16, function() end)
		local port = blocker:getsockname().port

		local server, err = tcp.create_server({ port_range = { min = port, max = port } }, {}, TOKEN)
		blocker:close()

		assert.is_nil(server)
		assert.matches("No available ports", err)
	end)

	it("closes connections that never complete a handshake", function()
		local server = tcp.create_server(
			{ port_range = { min = 20000, max = 60000 }, handshake_timeout_ms = 100 },
			{},
			TOKEN
		)
		assert.is_not_nil(server)

		local got_eof = false
		local sock = vim.loop.new_tcp()
		sock:connect("127.0.0.1", server.port, function(connect_err)
			if connect_err then
				got_eof = true
				return
			end
			sock:read_start(function(read_err, data)
				if read_err or not data then
					got_eof = true
				end
			end)
		end)

		vim.wait(2000, function()
			return got_eof
		end, 20)

		if not sock:is_closing() then
			sock:close()
		end
		tcp.stop_server(server)

		assert.is_true(got_eof)
	end)

	it("closes an unresponsive client with a code that is legal on the wire", function()
		local frame = require("claude-transport.server.frame")
		local writes = {}
		local handle = {
			write = function(_, data)
				writes[#writes + 1] = data
			end,
			is_closing = function()
				return false
			end,
			close = function() end,
		}
		local client = require("claude-transport.server.client").create_client(handle)
		client.handshake_complete = true
		client.state = "connected"
		client.last_pong = vim.loop.now() - 60000
		local reported
		local server = {
			clients = { [client.id] = client },
			on_disconnect = function(_, code)
				reported = code
			end,
		}
		local timer = tcp.start_ping_timer(server, 50)
		vim.wait(1000, function()
			return reported ~= nil
		end, 5)
		timer:stop()
		timer:close()

		-- 1006 means "no close frame"; it is for local reporting only (RFC 6455 7.4.1).
		assert.equals(1006, reported)
		local close = frame.parse_frame(writes[#writes])
		assert.equals(frame.OPCODE.CLOSE, close.opcode)
		assert.equals(1011, close.payload:byte(1) * 256 + close.payload:byte(2))
	end)

	describe("port selection", function()
		local original, tmp, servers

		before_each(function()
			original = vim.fn.getcwd()
			tmp = vim.fn.tempname()
			vim.fn.mkdir(tmp .. "/a", "p")
			vim.fn.mkdir(tmp .. "/b", "p")
			servers = {}
		end)

		after_each(function()
			for _, server in ipairs(servers) do
				tcp.stop_server(server)
			end
			vim.cmd("cd " .. vim.fn.fnameescape(original))
			vim.fn.delete(tmp, "rf")
		end)

		local function start_in(dir, range)
			vim.cmd("cd " .. vim.fn.fnameescape(tmp .. "/" .. dir))
			local server, err = tcp.create_server({ port_range = range or { min = 10000, max = 65535 } }, {}, TOKEN)
			assert.is_not_nil(server, err)
			servers[#servers + 1] = server
			return server
		end

		-- Claude Code only retries the port it was connected to.
		it("reuses the port when restarted in the same directory", function()
			local first = start_in("a")
			tcp.stop_server(first)
			assert.equals(first.port, start_in("a").port)
		end)

		it("gives a second instance in the same directory its own stable port", function()
			local first = start_in("a")
			local second = start_in("a")
			assert.is_not.equal(first.port, second.port)
			tcp.stop_server(second)
			assert.equals(second.port, start_in("a").port)
		end)

		it("uses different ports for different directories", function()
			assert.is_not.equal(start_in("a").port, start_in("b").port)
		end)

		it("tries every port of a small range", function()
			local range = { min = 21001, max = 21003 }
			local ports = {}
			for i = 1, 3 do
				ports[i] = start_in("a", range).port
			end
			table.sort(ports)
			assert.same({ 21001, 21002, 21003 }, ports)
		end)
	end)
end)
