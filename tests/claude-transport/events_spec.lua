local transport = require("claude-transport")
local api = require("claude-transport.api")
local lockfile = require("claude-transport.lockfile")
local frame = require("claude-transport.server.frame")
require("claude-transport.server.init")
require("claude-transport.selection")

-- Raw WebSocket client. Without a token it connects and stays silent.
local function connect(port, token)
	local client = { handle = vim.loop.new_tcp(), buffer = "", messages = {} }
	client.handle:connect("127.0.0.1", port, function(err)
		assert(not err, err)
		client.handle:read_start(function(_, data)
			if not data then
				client.closed = true
				return
			end
			client.buffer = client.buffer .. data
			if not client.status then
				local header_end = client.buffer:find("\r\n\r\n", 1, true)
				if not header_end then
					return
				end
				client.status = client.buffer:match("^HTTP/1%.1 (%d+)")
				client.buffer = client.buffer:sub(header_end + 4)
			end
			while client.status == "101" do
				local parsed, consumed = frame.parse_frame(client.buffer)
				if not parsed then
					break
				end
				client.buffer = client.buffer:sub(consumed + 1)
				if parsed.opcode == frame.OPCODE.CLOSE then
					client.close_code = parsed.payload:byte(1) * 256 + parsed.payload:byte(2)
				elseif parsed.opcode == frame.OPCODE.TEXT then
					client.messages[#client.messages + 1] = vim.json.decode(parsed.payload)
				end
			end
		end)
		if token then
			client.handle:write(table.concat({
				"GET / HTTP/1.1",
				"Host: 127.0.0.1",
				"Upgrade: websocket",
				"Connection: Upgrade",
				"Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==",
				"Sec-WebSocket-Version: 13",
				"x-claude-code-ide-authorization: " .. token,
				"",
				"",
			}, "\r\n"))
		end
	end)
	return client
end

local function wait_for(condition)
	return vim.wait(2000, condition, 5)
end

describe("connection events", function()
	local tmp, port, log, clients

	local function open(token)
		local client = connect(port, token)
		clients[#clients + 1] = client
		return client
	end

	local function record(event)
		transport.on(event, function(conn)
			log[#log + 1] = { event = event, conn = conn }
		end)
	end

	local function start()
		local ok, result = transport.start()
		assert.is_true(ok, result)
		port = result
	end

	before_each(function()
		tmp = vim.fn.tempname()
		vim.fn.mkdir(tmp, "p")
		lockfile.lock_dir = tmp
		log, clients = {}, {}
		transport.setup({ log_level = "error" })
		start()
	end)

	after_each(function()
		for _, client in ipairs(clients) do
			if not client.handle:is_closing() then
				client.handle:close()
			end
		end
		pcall(transport.stop)
		vim.wait(20)
		api.clear()
		vim.fn.delete(tmp, "rf")
	end)

	it("fires connect once the client is authenticated and reachable", function()
		local sent
		transport.on("connect", function(conn)
			sent = transport.send(conn.id, "hello", { n = 1 })
		end)
		record("connect")

		open() -- silent socket
		vim.wait(150)
		assert.equals(0, #log)
		assert.same({}, transport.get_connections())

		local client = open(transport.state.auth_token)
		assert.is_true(wait_for(function()
			return #client.messages > 0
		end))
		assert.equals(1, #log)
		assert.is_true(sent)
		assert.equals("hello", client.messages[1].method)
		assert.equals(1, #transport.get_connections())
	end)

	it("drops a rejected client at once, without events", function()
		record("connect")
		record("disconnect")
		local client = open("wrong-token-0123456789")
		assert.is_true(wait_for(function()
			return client.closed
		end))
		assert.equals("400", client.status)
		vim.wait(50)
		assert.equals(0, require("claude-transport.server.init").get_status().client_count)
		assert.same({}, log)
	end)

	it("send reports failure for an unknown client", function()
		local ok, err = transport.send("nobody", "hello")
		assert.is_false(ok)
		assert.is_string(err)
	end)

	it("send reports failure for a client that has not authenticated", function()
		open()
		local pending_id
		assert.is_true(wait_for(function()
			local info = require("claude-transport.server.init").get_status().clients[1]
			pending_id = info and info.id
			return pending_id ~= nil
		end))
		assert.is_false((transport.send(pending_id, "hello")))
	end)

	it("keeps listeners across a restart and reports the disconnect", function()
		record("connect")
		record("disconnect")
		open(transport.state.auth_token)
		assert.is_true(wait_for(function()
			return #log == 1
		end))
		transport.stop()
		assert.is_true(wait_for(function()
			return #log == 2
		end))
		assert.equals("disconnect", log[2].event)
		assert.equals(log[1].conn.id, log[2].conn.id)

		start()
		open(transport.state.auth_token)
		assert.is_true(wait_for(function()
			return #log == 3
		end))
		assert.equals("connect", log[3].event)
	end)

	it("tells a misbehaving client why it is disconnected", function()
		record("disconnect")
		local client = open(transport.state.auth_token)
		assert.is_true(wait_for(function()
			return client.status == "101" and transport.is_connected()
		end))
		client.handle:write(frame.create_frame(frame.OPCODE.TEXT, "unmasked", true, false))
		assert.is_true(wait_for(function()
			return client.closed
		end))
		assert.equals(1002, client.close_code)
		assert.is_true(wait_for(function()
			return #log == 1
		end))
		assert.is_false(transport.is_connected())
	end)

	it("off removes a listener, also from inside a callback", function()
		local once, always = 0, 0
		local function listener()
			once = once + 1
			transport.off("ping", listener)
		end
		transport.on("ping", listener)
		transport.on("ping", function()
			always = always + 1
		end)
		api.emit("ping")
		api.emit("ping")
		assert.equals(1, once)
		assert.equals(2, always)
	end)
end)
