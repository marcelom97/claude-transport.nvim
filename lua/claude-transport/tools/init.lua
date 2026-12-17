local M = {}

M.ERROR_CODES = {
	PARSE_ERROR = -32700,
	INVALID_REQUEST = -32600,
	METHOD_NOT_FOUND = -32601,
	INVALID_PARAMS = -32602,
	INTERNAL_ERROR = -32000,
}

M.tools = {}

---Names the user unregistered; defaults of that name stay away until registered again.
---@type table<string, boolean>
M.removed = {}

function M.setup(server)
	M.server = server
end

---Register the built-in tools. Runs on every start, so it leaves alone any tool
---the user replaced or removed.
function M.register_defaults()
	for _, file in ipairs({
		"open_file",
		"get_current_selection",
		"get_open_editors",
		"get_latest_selection",
		"get_diagnostics",
		"get_workspace_folders",
		"check_document_dirty",
		"save_document",
	}) do
		local tool = require("claude-transport.tools." .. file)
		if not M.tools[tool.name] and not M.removed[tool.name] then
			M.register(tool)
		end
	end
end

---An empty Lua table encodes as `[]`, which is not a valid `properties` value and
---can make a client reject the whole tool list.
local function with_object_properties(schema)
	local result = {}
	for key, value in pairs(schema) do
		if type(value) == "table" then
			if next(value) ~= nil then
				value = with_object_properties(value)
			elseif key == "properties" then
				value = vim.empty_dict()
			end
		end
		result[key] = value
	end
	return result
end

function M.get_tool_list()
	local tool_list = {}
	for name, tool_data in pairs(M.tools) do
		if tool_data.schema then
			table.insert(tool_list, {
				name = name,
				description = tool_data.schema.description,
				inputSchema = with_object_properties(tool_data.schema.inputSchema or { type = "object" }),
			})
		end
	end
	return tool_list
end

function M.register(tool_module)
	if not tool_module or not tool_module.name or not tool_module.handler then
		return
	end
	M.tools[tool_module.name] = {
		handler = tool_module.handler,
		schema = tool_module.schema,
		prepare = tool_module.prepare,
	}
end

---@param name string
---@param schema table|nil { description = string, inputSchema = table }; without it the tool is callable but not listed
---@param handler fun(arguments: table): table Returns { content = { { type = "text", text = string } } }
function M.register_tool(name, schema, handler)
	assert(type(name) == "string" and name ~= "", "tool name must be a non-empty string")
	assert(schema == nil or type(schema) == "table", "tool schema must be a table")
	assert(type(handler) == "function", "tool handler must be a function")
	M.removed[name] = nil
	M.tools[name] = {
		handler = handler,
		schema = schema,
	}
end

function M.unregister_tool(name)
	M.tools[name] = nil
	M.removed[name] = true
end

---Run a tool's asynchronous `prepare` step, if it has one, before its handler.
---@param params table The tools/call params
---@param done fun() Called exactly once, possibly before this returns
function M.prepare(params, done)
	local tool = M.tools[params.name]
	if not tool or not tool.prepare then
		return done()
	end

	local called = false
	local function finish()
		if not called then
			called = true
			done()
		end
	end
	local ok, err = pcall(tool.prepare, finish)
	if not ok then
		-- The handler can still answer with what is there.
		require("claude-transport.logger").warn("tools", params.name .. " prepare failed: " .. tostring(err))
		finish()
	end
end

function M.handle_invoke(client, params)
	local tool_name = params.name
	local input = params.arguments
	if input == nil or input == vim.NIL then
		input = {}
	end
	if type(tool_name) ~= "string" or type(input) ~= "table" then
		return {
			error = {
				code = M.ERROR_CODES.INVALID_PARAMS,
				message = "Invalid params",
				data = "Expected { name: string, arguments?: object }",
			},
		}
	end

	if not M.tools[tool_name] then
		return {
			error = {
				code = -32601,
				message = "Tool not found: " .. tool_name,
			},
		}
	end

	local api = require("claude-transport.api")
	api.emit("tool_call", { id = client.id }, tool_name, input)

	local tool_data = M.tools[tool_name]
	local pcall_results = { pcall(tool_data.handler, input) }

	local pcall_success = pcall_results[1]
	local handler_return_val1 = pcall_results[2]
	local handler_return_val2 = pcall_results[3]

	if not pcall_success then
		local err_code = M.ERROR_CODES.INTERNAL_ERROR
		local err_msg = "Tool execution failed"
		local err_data_payload = tostring(handler_return_val1)
		if type(handler_return_val1) == "table" and handler_return_val1.code and handler_return_val1.message then
			err_code = handler_return_val1.code
			err_msg = handler_return_val1.message
			err_data_payload = handler_return_val1.data
		elseif type(handler_return_val1) == "string" then
			err_msg = handler_return_val1
		end
		return { error = { code = err_code, message = err_msg, data = err_data_payload } }
	end

	if handler_return_val1 == false then
		local err_val = handler_return_val2
		local err_code = M.ERROR_CODES.INTERNAL_ERROR
		local err_msg = "Tool reported an error"
		local err_data_payload = tostring(err_val)
		if type(err_val) == "table" and err_val.code and err_val.message then
			err_code = err_val.code
			err_msg = err_val.message
			err_data_payload = err_val.data
		elseif type(err_val) == "string" then
			err_msg = err_val
		end
		return { error = { code = err_code, message = err_msg, data = err_data_payload } }
	end

	return { result = handler_return_val1 }
end

return M
