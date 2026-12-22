vim.opt.runtimepath:prepend("modules/aspects/cli/editors/neovim")
vim.g.mapleader = " "
local before = vim.api.nvim_get_commands({ builtin = false })
require("ui.init").setup()
local cmds = {}
for name in pairs(vim.api.nvim_get_commands({ builtin = false })) do
	if not before[name] then
		cmds[#cmds + 1] = name
	end
end
table.sort(cmds)
assert(
	vim.deep_equal(cmds, { "CI", "Dashboard", "Deploy", "Docker", "Review", "TofuPlan", "Worktrees" }),
	vim.inspect(cmds)
)
for _, key in ipairs({ "a", "b", "k", "n", "s", "t", "u" }) do
	assert(vim.fn.maparg("<leader>o" .. key, "n") == "", key)
end
print("Mochi screen inventory passed")
