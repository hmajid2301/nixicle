local M = {}

local function started_empty()
	if vim.fn.argc() > 0 then
		return false
	end
	local buf = vim.api.nvim_get_current_buf()
	return vim.api.nvim_buf_get_name(buf) == ""
		and vim.bo[buf].buftype == ""
		and not vim.bo[buf].modified
		and vim.api.nvim_buf_line_count(buf) == 1
		and vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ""
end

function M.open_dashboard_if_empty()
	local function open()
		if started_empty() then
			require("ui.dashboard").open()
		end
	end
	if #vim.api.nvim_list_uis() > 0 then
		vim.schedule(open)
	else
		vim.api.nvim_create_autocmd("UIEnter", { once = true, callback = vim.schedule_wrap(open) })
	end
end

function M.setup()
	local start = vim.uv.hrtime()
	vim.api.nvim_create_autocmd("UIEnter", {
		once = true,
		callback = function()
			vim.g.nixdash_startuptime = (vim.uv.hrtime() - start) / 1e6
		end,
	})

	local cmd = vim.api.nvim_create_user_command
	cmd("Dashboard", function()
		require("ui.dashboard").open()
	end, { desc = "Open the welcome dashboard" })
	cmd("Docker", function()
		require("ui.docker").open()
	end, { desc = "Open the docker manager" })
	cmd("AgentReview", function()
		require("ui.review").open()
	end, { desc = "Review the working tree changes hunk by hunk" })

	for name, spec in pairs({
		CI = { "ui.ci", "Open CI runs (Forgejo / GitHub)", "<leader>oc" },
		Agents = { "ui.agents", "Open the herdr agent board", "<leader>oa" },
		Deploy = { "ui.deploy", "Open the deploy screen", "<leader>ol" },
		Notes = { "ui.notes", "Open the notes start page", "<leader>on" },
		Tests = { "ui.tests", "Open the neotest board", "<leader>ot" },
		Worktrees = { "ui.worktrees", "Open the worktree manager", "<leader>ow" },
		Tuios = { "ui.tuios", "Open the tuios session board", "<leader>os" },
		TofuPlan = { "ui.tofu", "Open the OpenTofu plan viewer", "<leader>oi" },
		Inbox = { "ui.inbox", "Open the tuios inbox", "<leader>ob" },
		Tasks = { "ui.tasks", "Open the tuios task board", "<leader>ok" },
		Rebuild = { "ui.rebuild", "Open the rebuild screen", "<leader>ou" },
	}) do
		cmd(name, function()
			require(spec[1]).open()
		end, { desc = spec[2] })
		vim.keymap.set("n", spec[3], "<cmd>" .. name .. "<CR>", { desc = spec[2] })
	end

	cmd("PRReview", function(o)
		require("ui.pr").command(o.args)
	end, { nargs = "?", desc = "Review a pull request (Forgejo, GitHub, GitLab)" })

	local map = vim.keymap.set
	map("n", "<leader>op", "<cmd>PRReview<CR>", { desc = "Review a pull request (Forgejo, GitHub, GitLab)" })
	map("n", "<leader>oh", "<cmd>Dashboard<CR>", { desc = "Open dashboard" })
	map("n", "<leader>od", "<cmd>Docker<CR>", { desc = "Open docker manager" })
	map("n", "<leader>or", "<cmd>AgentReview<CR>", { desc = "Open agent review" })
end

return M
