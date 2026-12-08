local m = require("mochi")
local T = require("ui.theme")

local ic = T.ic
local hl = T.hl

local M = {}

local NOTEBOOK = vim.uv.os_homedir() .. "/projects/notes"

local function latest(dir)
	local best
	for name, kind in vim.fs.dir(dir) do
		if kind == "file" and name:match("^%d%d%d%d%-%d%d%-%d%d%.md$") and (not best or name > best) then
			best = name
		end
	end
	return best and (dir .. "/" .. best) or nil
end

local function read_lines(path)
	local out = {}
	if not path then
		return out
	end
	local fd = io.open(path)
	if not fd then
		return out
	end
	for line in fd:lines() do
		out[#out + 1] = line
	end
	fd:close()
	return out
end

local function weekly_summary(path)
	local s = { path = path, open = {}, done = 0, total = 0, comments = {}, sections = {} }
	local section
	for i, line in ipairs(read_lines(path)) do
		local h = line:match("^#+%s+(.+)")
		if h then
			section = h
		end
		local indent, mark, text = line:match("^(%s*)%- %[(.)%]%s+(.+)")
		if text then
			s.total = s.total + 1
			if mark == " " then
				if #indent <= 2 then
					s.open[#s.open + 1] = { text = text, line = i, group = section }
				end
			else
				s.done = s.done + 1
			end
		elseif section == "Comments" then
			local c = line:match("^%- (.+)")
			if c then
				s.comments[#s.comments + 1] = c
			end
		end
	end
	return s
end

local function zk(args, done)
	return T.job(vim.list_extend({ "zk", "--notebook-dir", NOTEBOOK }, args), done, { cwd = NOTEBOOK })
end

local current

function M.open()
	if current and current.win:valid() then
		return
	end
	T.setup()
	local view, win = T.screen({ snap = true, press_key = { "<CR>" } })
	vim.bo[win.buf].filetype = "nixnotes"
	current = { win = win }

	local recent = m.signal(nil)
	local tags = m.signal(nil)
	local count = m.signal(nil)
	local weekly_path = latest(NOTEBOOK .. "/journals/weekly")
	local work_path = latest(NOTEBOOK .. "/projects/nala/weekly")
	local weekly = weekly_summary(weekly_path)
	local work = weekly_summary(work_path)
	local daily_path = NOTEBOOK .. "/journals/dailies/" .. os.date("%Y-%m-%d") .. ".md"
	local has_daily = vim.uv.fs_stat(daily_path) ~= nil
	local handles = {}

	local function edit(path, line)
		win:close()
		vim.cmd.tcd(vim.fn.fnameescape(NOTEBOOK))
		vim.cmd.edit(vim.fn.fnameescape(path))
		if line then
			pcall(vim.api.nvim_win_set_cursor, 0, { line, 0 })
			vim.cmd("normal! zz")
		end
	end

	local function new_note(group, title)
		win:close()
		vim.cmd.tcd(vim.fn.fnameescape(NOTEBOOK))
		local args = { "new", "--print-path" }
		if group then
			vim.list_extend(args, { "--group", group })
		end
		if title then
			vim.list_extend(args, { "--title", title })
		end
		local res =
			vim.system(vim.list_extend({ "zk", "--notebook-dir", NOTEBOOK }, args), { cwd = NOTEBOOK, text = true })
				:wait()
		local path = vim.trim(res.stdout or "")
		if res.code == 0 and path ~= "" then
			vim.cmd.edit(vim.fn.fnameescape(path))
		else
			vim.notify("zk new failed: " .. vim.trim(res.stderr or ""), vim.log.levels.ERROR)
		end
	end

	handles[#handles + 1] = zk({
		"list",
		"--format",
		"json",
		"--sort",
		"modified-",
		"--limit",
		"8",
		"--exclude",
		"journals",
	}, function(stdout)
		local list = T.decode(stdout) or {}
		local out = {}
		for _, n in ipairs(list) do
			out[#out + 1] = {
				title = (n.title ~= "" and n.title) or n.filenameStem,
				path = n.absPath,
				dir = vim.fs.dirname(n.path),
				modified = n.modified,
				words = n.wordCount,
				tags = n.tags or {},
			}
		end
		recent(out)
	end)
	handles[#handles + 1] = zk({ "tag", "list", "--format", "json", "--sort", "note-count-" }, function(stdout)
		local list = T.decode(stdout) or {}
		local out = {}
		for _, t in ipairs(list) do
			if t.name:match("^[%a][%w%-_/]+$") and #out < 14 then
				out[#out + 1] = t
			end
		end
		tags(out)
	end)
	handles[#handles + 1] = zk({ "list", "--format", "{{path}}", "--quiet" }, function(stdout)
		local n = 0
		for _ in (stdout or ""):gmatch("[^\n]+") do
			n = n + 1
		end
		count(n)
	end)

	local function Section(title, icon, color, children, badge)
		return T.card(m, title, ic(icon), color, children, { badge = badge })
	end

	local function TodoRows(summary, limit)
		local rows = {}
		for i, t in ipairs(summary.open) do
			if i > limit then
				break
			end
			rows[#rows + 1] = T.Row(m, {
				on_press = function()
					edit(summary.path, t.line)
				end,
				children = m.flex({
					gap = 1,
					grow = 1,
					basis = 0,
					min_width = 0,
					m.inline("○", hl("yellow")),
					T.nowrap(m, t.text, hl("text")),
				}),
			})
		end
		if #rows == 0 then
			rows[1] = m.block({ m.inline("✓ ", hl("green")), m.inline("All done", hl("Muted")) })
		end
		return rows
	end

	local function Progress(summary)
		local ratio = summary.total > 0 and summary.done / summary.total or 0
		return m.grid({
			columns = { "1fr", 7 },
			gap = { 0, 1 },
			m.block({
				style = hl("Track"),
				m.progress({ value = math.max(ratio, 0.001), width = "full", style = hl("green"), track = hl("Track") }),
			}),
			m.inline(("%d/%d"):format(summary.done, summary.total), hl("bgreen")),
		})
	end

	local function Weekly()
		local name = weekly_path and vim.fn.fnamemodify(weekly_path, ":t:r") or "none"
		return Section("This week", 0xf0e17, "peach", {
			Progress(weekly),
			m.block({
				margin_top = 1,
				function()
					return TodoRows(weekly, view:rows() < 30 and 4 or 7)
				end,
			}),
			#weekly.comments > 0 and view:rows() >= 30 and m.block({
				margin_top = 1,
				m.block("Latest note", hl("Muted")),
				T.nowrap(m, weekly.comments[#weekly.comments], hl("subtext")),
			}) or nil,
		}, m.inline(name, hl("Muted")))
	end

	local function Work()
		if not work_path then
			return nil
		end
		return Section("Work week", 0xf0b19, "sapphire", {
			Progress(work),
			m.block({ margin_top = 1, TodoRows(work, 5) }),
		}, m.inline(vim.fn.fnamemodify(work_path, ":t:r"), hl("Muted")))
	end

	local function Recent()
		return Section(
			"Recently edited",
			0xf0b77,
			"blue",
			{
				function()
					local list = recent()
					if not list then
						return m.block({
							m.loader({ name = "dots", style = hl("blue") }),
							m.inline(" zk list", hl("Muted")),
						})
					end
					local rows = {}
					for i, n in ipairs(list) do
						rows[i] = T.Row(m, {
							on_press = function()
								edit(n.path)
							end,
							children = m.flex({
								gap = 1,
								grow = 1,
								basis = 0,
								min_width = 0,
								m.inline(ic(0xf0219), hl("blue")),
								m.block({
									grow = 1,
									basis = 0,
									min_width = 0,
									white_space = "nowrap",
									overflow_x = "hidden",
									text_overflow = "…",
									m.inline(n.title, hl("text")),
									m.inline("  " .. n.dir, hl("Dim")),
								}),
								m.inline(T.ago(n.modified), hl("Muted")),
							}),
						})
					end
					return rows
				end,
			},
			m.inline(function()
				return count() and (count() .. " notes") or ""
			end, hl("Muted"))
		)
	end

	local function Tags()
		return Section("Tags", 0xf04fb, "mauve", {
			function()
				local list = tags()
				if not list then
					return m.loader({ name = "dots", style = hl("mauve") })
				end
				local chips = {}
				for _, t in ipairs(list) do
					chips[#chips + 1] = m.inline(" #" .. t.name .. " ", hl("KeyDim"))
					chips[#chips + 1] = m.inline(" " .. t.noteCount .. "  ", hl("Muted"))
				end
				return m.block({ line_height = 1, chips })
			end,
		})
	end

	local function Action(key, icon, label, color, run)
		local hovered = m.signal(false)
		win:map("n", key, run, { nowait = true })
		return m.button({
			width = "full",
			on_press = run,
			on_hover = hovered,
			style = function()
				return hovered() and hl("Sel") or nil
			end,
			m.flex({
				justify = "between",
				padding = { 0, 1 },
				m.block({
					grow = 1,
					basis = 0,
					min_width = 0,
					white_space = "nowrap",
					overflow_x = "hidden",
					text_overflow = "…",
					m.inline(ic(icon) .. "  ", hl(color)),
					m.inline(label, hl("text")),
				}),
				m.inline(" " .. key .. " ", function()
					return hovered() and hl("Key") or hl("blue")
				end),
			}),
		})
	end

	local function Actions()
		return Section("Capture", 0xf0415, "green", {
			Action("d", 0xf00f0, has_daily and "Open today's daily" or "Start today's daily", "green", function()
				if has_daily then
					edit(daily_path)
				else
					new_note("daily")
				end
			end),
			Action("w", 0xf0e17, "Open weekly review", "peach", function()
				if weekly_path then
					edit(weekly_path)
				end
			end),
			Action("n", 0xf0224, "New fleeting note", "blue", function()
				vim.ui.input({ prompt = "Title: " }, function(title)
					if title and title ~= "" then
						new_note(nil, title)
					end
				end)
			end),
			Action("f", 0xf0349, "Find note", "mauve", function()
				win:close()
				vim.cmd("ZkNotes")
			end),
			Action("g", 0xf0b78, "Grep notes", "sapphire", function()
				win:close()
				require("snacks").picker.grep({ cwd = NOTEBOOK })
			end),
			Action("t", 0xf0137, "Open todos", "yellow", function()
				win:close()
				vim.cmd("LatestTodos")
			end),
		})
	end

	local function narrow()
		return view:columns() < 110
	end

	view:render(m.block({
		position = "relative",
		overflow_x = "clip",
		T.TopBar(
			m,
			ic(0xf0b77),
			"Notes",
			"peach",
			m.inline({
				m.inline("  " .. os.date("%A %d %B"), hl("btext")),
				m.inline("  week " .. os.date("%V"), hl("Muted")),
			}),
			m.inline("~/projects/notes", hl("Muted"))
		),
		m.block({
			padding = function()
				return view:rows() >= 30 and { 1, 2 } or { 0, 1 }
			end,
			function()
				if narrow() then
					if view:rows() < 34 then
						return m.grid({ columns = { "1fr", 30 }, gap = { 0, 1 }, Weekly(), Actions() })
					end
					return m.block({ Weekly(), Actions(), Recent() })
				end
				return m.grid({
					columns = { "3fr", "4fr", 30 },
					gap = { 0, 2 },
					m.block({ min_width = 0, Weekly(), Work() }),
					m.block({ min_width = 0, Recent(), Tags() }),
					m.block({ min_width = 0, Actions() }),
				})
			end,
		}),
	}))

	win:map("n", "q", function()
		win:close()
	end)
	win:on("WinClosed", function()
		for _, h in ipairs(handles) do
			pcall(h.kill, h, 15)
		end
		current = nil
	end, { win = true })
	return view
end

return M
