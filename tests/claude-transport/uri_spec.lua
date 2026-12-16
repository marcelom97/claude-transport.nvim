describe("uri", function()
	local original_uri

	local function load_uri()
		package.loaded["claude-transport.uri"] = nil
		return require("claude-transport.uri")
	end

	before_each(function()
		original_uri = vim.uri
	end)

	after_each(function()
		vim.uri = original_uri
		package.loaded["claude-transport.uri"] = nil
	end)

	it("round-trips a path through a percent-encoded file URI", function()
		local uri = load_uri()
		local encoded = uri.from_fname("/tmp/work space/a.lua")
		assert.are.equal("file:///tmp/work%20space/a.lua", encoded)
		assert.are.equal("/tmp/work space/a.lua", uri.to_fname(encoded))
	end)

	it("uses vim.uri when it provides the renamed functions", function()
		local from_fname, to_fname = function() end, function() end
		vim.uri = { from_fname = from_fname, to_fname = to_fname }
		local uri = load_uri()
		assert.are.equal(from_fname, uri.from_fname)
		assert.are.equal(to_fname, uri.to_fname)
	end)

	it("falls back to the old names when vim.uri lacks the renamed functions", function()
		vim.uri = {}
		local uri = load_uri()
		assert.are.equal(vim.uri_from_fname, uri.from_fname)
		assert.are.equal(vim.uri_to_fname, uri.to_fname)
	end)
end)
