--- Path <-> file URI conversion across Neovim versions.
--- Newer Neovim moved vim.uri_from_fname/vim.uri_to_fname to vim.uri.from_fname/
--- vim.uri.to_fname and warns on the old names; older versions only have the old names.

local M = {}

local has_new_names = vim.uri ~= nil and vim.uri.from_fname ~= nil

---@type fun(path: string): string
M.from_fname = has_new_names and vim.uri.from_fname or vim.uri_from_fname

---@type fun(uri: string): string
M.to_fname = has_new_names and vim.uri.to_fname or vim.uri_to_fname

return M
