local M = {}

local status_groups = {
	A = "DiffBanditPanelAdded",
	D = "DiffBanditPanelDeleted",
	U = "DiffBanditPanelConflict",
}

local stage_groups = {
	staged = "DiffBanditPanelAdded",
	partial = "DiffBanditPanelModified",
	unstaged = "DiffBanditPanelMuted",
}

local function file_icon(path)
	local ok, devicons = pcall(require, "nvim-web-devicons")
	if not ok then
		return nil
	end
	local name = vim.fn.fnamemodify(path or "", ":t")
	return devicons.get_icon(name, vim.fn.fnamemodify(name, ":e"), { default = true })
end

local function restyle_panel(session)
	local panel = session and session.panel
	local buf = panel and panel.nav_buf
	if not buf or not vim.api.nvim_buf_is_valid(buf) then
		return
	end
	local add = function(group, line, from, to)
		vim.api.nvim_buf_add_highlight(buf, session.ns, group, line, from, to)
	end
	for index, row in ipairs(panel.rows or {}) do
		local line = index - 1
		if row.type == "section" then
			vim.api.nvim_buf_clear_namespace(buf, session.ns, line, index)
			local count_col = row.text:find("%d+ files") or 0
			add("DiffBanditPanelSection", line, 0, count_col - 1)
			add("DiffBanditPanelMuted", line, count_col - 1, -1)
			if line == 0 then
				local keyhelp = require("diffbandit.util.keyhelp")
				local help_key = require("diffbandit.config").section(session.config, "navigation").help_key
				keyhelp.place_hint(buf, session.ns, 0, keyhelp.hint(help_key))
			end
		elseif row.type == "file" then
			vim.api.nvim_buf_clear_namespace(buf, session.ns, line, index)
			local entry = row.entry or {}
			local tokens = {}
			for pos, token in row.text:sub(1, row.name_col):gmatch("()(%S+)") do
				tokens[#tokens + 1] = { pos - 1, pos - 1 + #token }
			end
			local status = tokens[#tokens]
			if status then
				local group = entry.untracked and "DiffBanditPanelAdded"
					or status_groups[entry.status]
					or "DiffBanditPanelModified"
				add(group, line, status[1], status[2])
			end
			local stage = #tokens > 1 and tokens[#tokens - 1]
			if stage then
				local state = (panel.stage_states or {})[row.index] or "unstaged"
				add(stage_groups[state] or "DiffBanditPanelMuted", line, stage[1], stage[2])
			end
			add("DiffBanditPanelFile", line, row.name_col, row.name_end_col)
			if row.name_end_col < #row.text then
				add("DiffBanditPanelMuted", line, row.name_end_col, -1)
			end
			local icon, icon_hl = file_icon(entry.path)
			if icon then
				vim.api.nvim_buf_set_extmark(buf, session.ns, line, row.name_col, {
					virt_text = { { icon .. " ", icon_hl } },
					virt_text_pos = "inline",
				})
			end
		elseif row.type == "dir" then
			vim.api.nvim_buf_set_extmark(buf, session.ns, line, row.name_col, {
				virt_text = { { (row.collapsed and "\u{f024b}" or "\u{f0770}") .. " ", "DiffBanditPanelFolder" } },
				virt_text_pos = "inline",
			})
		end
	end
end

function M.setup()
	local diffbandit = require("diffbandit")
	diffbandit.setup({
		git = {
			panel = {
				width = 35,
				view = "tree",
				tree = {
					icons = { open = "\u{f47c}", closed = "\u{f460}" },
				},
				staged_indicator = {
					unstaged = "\u{f0131}",
					partial = "\u{f0856}",
					staged = "\u{f0132}",
				},
			},
		},
		actions = {
			staged_indicator = {
				unstaged = "\u{f0131}",
				staged = "\u{f0132}",
			},
		},
		ui = {
			theme = {
				colors = {
					add = "#1f3a2e",
					delete = "#45232d",
					change = "#232f45",
					change_emphasis = "#344a70",
				},
				highlights = {
					DiffBanditPanelSection = { link = "Title" },
					DiffBanditPanelFile = { link = "Normal" },
					DiffBanditPanelMuted = { link = "Comment" },
					DiffBanditPanelAdded = { link = "Added" },
					DiffBanditPanelModified = { link = "DiagnosticWarn" },
					DiffBanditPanelDeleted = { link = "Removed" },
					DiffBanditPanelConflict = { link = "DiagnosticError" },
					DiffBanditPanelFolder = { link = "Directory" },
				},
			},
		},
	})

	local panel = require("diffbandit.panel")
	local render_nav = panel.render_nav
	panel.render_nav = function(session, ...)
		render_nav(session, ...)
		restyle_panel(session)
	end

	vim.api.nvim_create_autocmd({ "BufWinEnter", "WinEnter", "TabEnter", "TabClosed" }, {
		group = vim.api.nvim_create_augroup("DiffBanditCleanUI", { clear = true }),
		callback = function()
			vim.schedule(function()
				local reviewing = diffbandit.is_running({ panel = true })
				local buffers = {}
				for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
					local buf = vim.api.nvim_win_get_buf(win)
					buffers[buf] = true
					if reviewing and diffbandit.owns_buffer(buf) then
						vim.wo[win].list = false
						vim.wo[win].winbar = ""
						vim.api.nvim_win_call(win, function()
							vim.opt_local.fillchars:append({ eob = " " })
						end)
					end
				end
				for buf in pairs(buffers) do
					vim.diagnostic.show(nil, buf)
				end
			end)
		end,
	})
end

return M
