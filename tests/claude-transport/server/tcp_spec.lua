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
end)
