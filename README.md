# claude-transport.nvim

![CI](https://github.com/marcelom97/claude-transport.nvim/actions/workflows/ci.yml/badge.svg)

Headless WebSocket transport layer for [Claude Code CLI](https://docs.anthropic.com/en/docs/claude-code). Implements the [MCP protocol](https://modelcontextprotocol.io/) over WebSocket so Claude Code can interact with your Neovim instance — read buffers, track selections, run diagnostics, and more. Pure Lua API, no UI: showing Claude's edits as diffs in Neovim is out of scope.

## Requirements

- Neovim 0.10.0+
- LuaJIT (ships with Neovim)

## Install

```lua
-- lazy.nvim
{
  "marcelom97/claude-transport.nvim",
  opts = {},
}
```

## Configuration

```lua
require("claude-transport").setup({
  auto_start = false,             -- start server on setup (default: false)
  port_range = { min = 10000, max = 65535 }, -- ports to choose from
  log_level = "info",             -- trace | debug | info | warn | error
  ping_interval = 30000,          -- WebSocket ping interval in ms
  handshake_timeout_ms = 10000,   -- drop connections that never complete a handshake
  register_default_tools = true,  -- register built-in MCP tools
})
```

`port_range` also accepts the array form `{ 10000, 65535 }`.

## Commands

| Command | Description |
|---------|-------------|
| `:ClaudeTransportStart` | Start the WebSocket server |
| `:ClaudeTransportStop` | Stop the WebSocket server |
| `:ClaudeTransportStatus` | Show server status (port, connection count) |
| `:[range]ClaudeTransportSend` | Send the current line/selection to Claude as an `@`-mention |

Run `:checkhealth claude-transport` to verify your setup (Neovim version,
lock file directory, server status).

## Built-in MCP Tools

These tools are registered by default and exposed to Claude Code via the MCP protocol:

| Tool | Description |
|------|-------------|
| `checkDocumentDirty` | Check if a buffer has unsaved changes |
| `getWorkspaceFolders` | Get workspace folders (CWD + LSP workspace folders) |
| `getDiagnostics` | Get diagnostics for one or all open files. Reloads files changed on disk first (never ones with unsaved changes) and waits up to 1.5 s for language servers |
| `getOpenEditors` | List currently open buffers |
| `getCurrentSelection` | Get the current visual selection or cursor position |
| `getLatestSelection` | Get the most recent selection (persists after leaving visual mode) |
| `openFile` | Open a file in a buffer |
| `saveDocument` | Save a buffer to disk |

## Lua API

```lua
local transport = require("claude-transport")

-- Lifecycle
transport.start()              -- start server, returns (ok, port_or_err)
transport.stop()               -- stop server
transport.is_running()         -- boolean
transport.get_port()           -- port number or nil

-- Connections
transport.is_connected()       -- true if a Claude Code client is connected
transport.get_connections()    -- list of connected client info

-- Messaging
transport.broadcast(method, params)           -- send to all clients
transport.send(connection_id, method, params) -- send to specific client, returns (ok, err)
transport.notify_at_mention(file, start_line, end_line) -- 0-based inclusive bounds; omit for whole file
transport.send_at_mention(start_line, end_line) -- current buffer's 1-based inclusive editor range

-- Tools
transport.register_tool(name, schema, handler)
transport.unregister_tool(name)
transport.get_registered_tools()

-- Events
transport.on("connect", function(conn) end)    -- client authenticated and ready for send()
transport.on("disconnect", function(conn) end) -- also fired by stop()
transport.on("message", function(conn, msg) end)
transport.on("tool_call", function(conn, name, arguments) end)
transport.off("connect", callback)
```

`conn.id` identifies the client. Listeners stay registered when the server restarts.

### Custom tools

```lua
transport.register_tool("countBuffers", {
  description = "Count the open buffers",
  inputSchema = { type = "object", properties = {} },
}, function(arguments)
  return { content = { { type = "text", text = tostring(#vim.api.nvim_list_bufs()) } } }
end)
```

The handler runs synchronously. Register a built-in tool's name to replace it, or
`unregister_tool` it to remove it; both survive a restart of the server.

Claude Code decides which tools the model sees. As of 2.1.350, of the built-in tools
that is only `getDiagnostics`.

## How It Works

1. On start, the plugin binds a TCP server to a localhost port derived from the working directory
2. A lock file is written to `~/.claude/ide/<port>.lock` with an auth token
3. Claude Code CLI discovers the lock file and connects via WebSocket
4. Communication uses JSON-RPC 2.0 over the MCP protocol (version `2024-11-05`)
5. Selection tracking autocmds keep Claude aware of your cursor/visual selection

To connect a Claude Code session running in a separate terminal, run `/ide` inside
that session and pick the Neovim instance.

When Neovim is closed, Claude Code retries the same port for about 15 seconds. Reopen
Neovim in the same directory within that time and the session reconnects by itself;
after that, run `/ide` in the session.

Stale lock files from crashed Neovim instances are pruned automatically on start.

## Development

```sh
make test    # run the plenary test suite
make lint    # luacheck + stylua --check
make format  # stylua
make smoke   # start and stop a real server headlessly
```

## License

MIT License. See [LICENSE](LICENSE).

Portions of this plugin are derived from
[coder/claudecode.nvim](https://github.com/coder/claudecode.nvim),
Copyright (c) 2025 Coder Technologies Inc., also under the MIT License.
