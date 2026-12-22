vim.opt.runtimepath:prepend("modules/aspects/cli/editors/neovim")
local calls = {}
package.loaded["ui.review"] = {
	open = function(opts)
		calls[#calls + 1] = { "local", opts }
	end,
}
package.loaded["ui.pr"] = {
	pick = function()
		calls[#calls + 1] = { "pick" }
	end,
	command = function(args)
		calls[#calls + 1] = { "remote", args }
	end,
}
vim.g.mapleader = " "
require("ui.init").setup()
local cmds = vim.api.nvim_get_commands({ builtin = false })
assert(cmds.Review and not cmds.AgentReview and not cmds.PRReview)
assert(vim.fn.maparg("<leader>or", "n") == "<Cmd>Review<CR>")
assert(vim.fn.maparg("<leader>op", "n") == "")
vim.ui.select = function(items, _, cb)
	assert(vim.deep_equal(items, { "Working Tree", "Pull Request" }))
	cb(nil)
end
vim.cmd.Review()
assert(#calls == 0)
vim.ui.select = function(items, _, cb)
	cb(items[1])
end
vim.cmd.Review()
assert(calls[1][1] == "local")
vim.ui.select = function(items, _, cb)
	cb(items[2])
end
vim.cmd.Review()
assert(calls[2][1] == "pick")
vim.cmd("Review org/repo#42")
assert(vim.deep_equal(calls[3], { "remote", "org/repo#42" }))
local root = "modules/aspects/cli/editors/neovim/lua/ui/"
assert(table.concat(vim.fn.readfile(root .. "dashboard.lua"), "\n"):find('require("ui.review").open()', 1, true))
assert(
	table.concat(vim.fn.readfile(root .. "worktrees.lua"), "\n"):find('require("ui.review").open({ cwd = p })', 1, true)
)
print("Mochi command and routing fixtures passed")
