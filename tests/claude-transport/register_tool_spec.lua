local transport = require("claude-transport")
local api = require("claude-transport.api")
local lockfile = require("claude-transport.lockfile")
local server = require("claude-transport.server.init")
local tools = require("claude-transport.tools.init")
require("claude-transport.selection")

local function reset_tools()
	tools.tools, tools.removed = {}, {}
end

local function names()
	local result = {}
	for _, tool in ipairs(transport.get_registered_tools()) do
		result[tool.name] = tool
	end
	return result
end

describe("tool registration", function()
	local tmp

	before_each(function()
		tmp = vim.fn.tempname()
		vim.fn.mkdir(tmp, "p")
		lockfile.lock_dir = tmp
		reset_tools()
		transport.setup({ log_level = "error" })
	end)

	after_each(function()
		pcall(transport.stop)
		reset_tools()
		vim.fn.delete(tmp, "rf")
	end)

	it("keeps custom and removed tools when the server starts", function()
		local schema = { description = "mine", inputSchema = { type = "object" } }
		transport.register_tool("openFile", schema, function() end)
		transport.unregister_tool("saveDocument")
		for _ = 1, 2 do
			assert.is_true((transport.start()))
			assert.equals("mine", names().openFile.description)
			assert.is_nil(names().saveDocument)
			assert.is_not_nil(names().getDiagnostics)
			transport.stop()
		end
	end)

	it("can register a removed tool again", function()
		transport.unregister_tool("saveDocument")
		transport.register_tool("saveDocument", { description = "back" }, function() end)
		assert.is_true((transport.start()))
		assert.equals("back", names().saveDocument.description)
	end)

	it("sends a valid schema for a tool without parameters", function()
		transport.register_tool("empty", {
			description = "x",
			inputSchema = {
				type = "object",
				properties = {},
				required = {},
			},
		}, function() end)
		transport.register_tool("nested", {
			description = "x",
			inputSchema = {
				type = "object",
				properties = { opts = { type = "object", properties = {} } },
			},
		}, function() end)
		transport.register_tool("none", { description = "x" }, function() end)

		local encoded = {}
		for name, tool in pairs(names()) do
			encoded[name] = vim.json.encode(tool.inputSchema)
		end
		assert.matches('"properties":{}', encoded.empty, 1, true)
		assert.matches('"required":[]', encoded.empty, 1, true)
		assert.matches('"opts":{', encoded.nested, 1, true)
		assert.matches('"properties":{}', encoded.nested, 1, true)
		assert.same({ type = "object" }, vim.json.decode(encoded.none))
	end)

	it("rejects a registration that could never work", function()
		assert.is_false(pcall(transport.register_tool, nil, {}, function() end))
		assert.is_false(pcall(transport.register_tool, "x", {}, "not a function"))
	end)
end)

describe("requests", function()
	local original_send, sent

	local function request(method, params)
		sent = {}
		server._handle_message(
			{ id = "c", tcp_handle = "internal" },
			vim.json.encode({
				jsonrpc = "2.0",
				id = 7,
				method = method,
				params = params,
			})
		)
		assert.equals(1, #sent)
		return sent[1]
	end

	before_each(function()
		server.register_handlers()
		original_send = server.send_response
		server.send_response = function(_, id, result, err)
			sent[#sent + 1] = { id = id, result = result, err = err }
		end
	end)

	after_each(function()
		server.send_response = original_send
		reset_tools()
		vim.wait(20)
		api.clear()
	end)

	it("only advertises what the server implements", function()
		local capabilities = request("initialize", {}).result.capabilities
		assert.equals('{"tools":{}}', vim.json.encode(capabilities))
	end)

	it("answers ping with an empty object", function()
		assert.equals("{}", vim.json.encode(request("ping").result))
	end)

	it("passes an empty table when arguments are missing", function()
		local got
		tools.register_tool("probe", { description = "x" }, function(input)
			got = input
			return { content = {} }
		end)
		assert.is_nil(request("tools/call", { name = "probe" }).err)
		assert.same({}, got)
		got = nil
		assert.is_nil(request("tools/call", { name = "probe", arguments = vim.NIL }).err)
		assert.same({}, got)
	end)

	it("answers malformed calls with invalid params, not Lua errors", function()
		tools.register_tool("probe", { description = "x" }, function() end)
		for _, params in ipairs({
			vim.empty_dict(),
			{ name = 5 },
			{ name = "probe", arguments = "text" },
			"text",
			vim.NIL,
		}) do
			local response = request("tools/call", params)
			assert.equals(-32602, response.err.code, vim.inspect(params))
			assert.is_nil(vim.inspect(response.err):find(".lua:", 1, true))
		end
	end)

	it("tool_call exposes the client id, not the internal client", function()
		local event
		api.on("tool_call", function(conn, name, input)
			event = { conn = conn, name = name, input = input }
		end)
		tools.register_tool("probe", { description = "x" }, function()
			return { content = {} }
		end)
		request("tools/call", { name = "probe", arguments = { a = 1 } })
		assert.same({ conn = { id = "c" }, name = "probe", input = { a = 1 } }, event)
	end)
end)
