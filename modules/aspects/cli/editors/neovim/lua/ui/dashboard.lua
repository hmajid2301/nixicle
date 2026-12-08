local m = require("mochi")
local T = require("ui.theme")
local D = require("ui.dashboard_data")
local Logo = require("ui.logo")

local ic = T.ic
local hl = T.hl

local M = {}

local SOURCES = {
	forgejo = { icon = ic(0xf335), label = "Forgejo", color = "peach" },
	github = { icon = ic(0xf09b), label = "GitHub", color = "text" },
}

local PR_STATE = {
	approved = { "approved", "green" },
	changes = { "changes", "red" },
	draft = { "draft", "overlay" },
	open = { "open", "blue" },
}

local JIRA_STATUS = {
	prog = { " IN PROG ", "bgblue" },
	review = { " REVIEW  ", "bgmauve" },
	todo = { " TO DO   ", "KeyDim" },
	done = { " DONE    ", "bggreen" },
}

local PRIO = {
	Highest = { "⇈", "red" },
	High = { "↑", "red" },
	Medium = { "—", "yellow" },
	Low = { "↓", "blue" },
	Lowest = { "⇊", "blue" },
}

local function open_project(path)
	vim.cmd.tcd(vim.fn.fnameescape(path))
	local ok, as = pcall(require, "auto-session")
	if ok and as.session_exists_for_cwd and as.session_exists_for_cwd() then
		as.restore_session(nil, { show_message = false })
		return
	end
	local snacks_ok, snacks = pcall(require, "snacks")
	if snacks_ok and snacks.picker then
		snacks.picker.files({ cwd = path })
	end
end

local function Row(props)
	local hovered = m.signal(false)
	return m.button({
		width = "full",
		on_press = props.on_press,
		on_hover = hovered,
		style = function()
			return hovered() and hl("Sel") or nil
		end,
		m.flex({
			gap = 1,
			m.inline(function()
				return hovered() and "▎" or " "
			end, function()
				return hovered() and hl("SelBar") or nil
			end),
			props.children,
			m.inline(function()
				return hovered() and (props.hint or "↵") or " "
			end, hl("Muted")),
		}),
	})
end

local function Projects(state)
	local rows = function()
		local list = state.projects()
		if not list then
			return m.block({ m.loader({ name = "dots", style = hl("blue") }), m.inline(" scanning repos", hl("Muted")) })
		end
		if #list == 0 then
			return m.block("No git repos in ~/projects", hl("Muted"))
		end
		local out = {}
		for i, p in ipairs(list) do
			if i > state.limit() then
				break
			end
			local status = {}
			if p.dirty > 0 then
				status[#status + 1] = m.inline("● " .. p.dirty .. " ", hl("peach"))
			end
			if p.ahead > 0 then
				status[#status + 1] = m.inline("↑" .. p.ahead .. " ", hl("green"))
			end
			if p.behind > 0 then
				status[#status + 1] = m.inline("↓" .. p.behind .. " ", hl("red"))
			end
			if #status == 0 then
				status[1] = m.inline("✓ ", hl("green"))
			end
			out[i] = Row({
				on_press = function()
					state.close()
					open_project(p.path)
				end,
				children = state.compact() and m.flex({
					gap = 1,
					grow = 1,
					basis = 0,
					min_width = 0,
					m.inline(p.icon, hl(p.icon_hl)),
					m.inline(p.name, hl("btext")),
					T.nowrap(m, ic(0xe725) .. " " .. p.branch, hl("mauve")),
					m.inline(status),
				}) or m.block({
					grow = 1,
					basis = 0,
					min_width = 0,
					m.flex({
						gap = 1,
						m.inline(p.icon, hl(p.icon_hl)),
						T.nowrap(m, p.name, hl("btext")),
						m.inline(p.ago, hl("Muted")),
					}),
					m.flex({
						gap = 1,
						m.inline(" " .. ic(0xe725), hl("mauve")),
						T.nowrap(m, p.branch, hl("mauve")),
						m.inline(status),
					}),
				}),
			})
		end
		return out
	end
	return T.card(m, "Recent projects", ic(0xf07c), "blue", rows, {
		border_style = state.lit("projects"),
		badge = m.inline(function()
			local list = state.projects()
			return list and (#list .. " repos") or ""
		end, hl("Muted")),
	})
end

local function PullRequests(state)
	local rows = function()
		local list, err = state.prs(), state.pr_err()
		if err then
			return m.block({ m.inline("✗ ", hl("red")), m.inline(err, hl("Muted")) })
		end
		if not list then
			return m.block({
				m.loader({ name = "dots", style = hl("blue") }),
				m.inline(" loading " .. SOURCES[state.source()].label, hl("Muted")),
			})
		end
		if #list == 0 then
			return m.block({ m.inline("✓ ", hl("green")), m.inline("No open pull requests", hl("Muted")) })
		end
		local out = {}
		for i, pr in ipairs(list) do
			if i > state.limit() * 2 - 2 then
				break
			end
			local st = PR_STATE[pr.state] or PR_STATE.open
			out[i] = Row({
				on_press = function()
					vim.ui.open(pr.url)
				end,
				hint = ic(0xf08e),
				children = m.flex({
					gap = 1,
					grow = 1,
					basis = 0,
					min_width = 0,
					m.inline("#" .. pr.num, hl("Muted")),
					m.block({
						grow = 1,
						basis = 0,
						min_width = 0,
						white_space = "nowrap",
						overflow_x = "hidden",
						text_overflow = "…",
						m.inline(pr.repo .. " ", hl("sapphire")),
						m.inline(pr.title, hl("text")),
					}),
					m.inline(st[1], hl(st[2])),
				}),
			})
		end
		return out
	end
	local tabs = {}
	for _, key in ipairs({ "forgejo", "github" }) do
		local s = SOURCES[key]
		tabs[#tabs + 1] = m.inline(" " .. s.icon .. " " .. s.label .. " ", function()
			return state.source() == key and hl("bgblue") or hl("KeyDim")
		end)
	end
	return T.card(m, "Pull requests", ic(0xf407), "green", {
		rows,
		m.flex({
			margin_top = 1,
			justify = "between",
			m.inline({ tabs[1], m.inline(" "), tabs[2] }),
			m.inline({ m.inline(" s ", hl("KeyDim")), m.inline(" switch", hl("Muted")) }),
		}),
	}, { border_style = state.lit("prs") })
end

local function Jira(state)
	return function()
		local data = state.jira()
		if not data then
			return nil
		end
		local issues = data.issues
		local done = 0
		for _, it in ipairs(issues) do
			if it.status == "done" then
				done = done + 1
			end
		end
		local rows = {}
		for i, it in ipairs(issues) do
			if i > 6 then
				break
			end
			local status = JIRA_STATUS[it.status]
			local prio = PRIO[it.prio] or PRIO.Medium
			rows[#rows + 1] = Row({
				on_press = function()
					vim.system({ "jira", "open", it.key })
				end,
				hint = ic(0xf08e),
				children = m.flex({
					gap = 1,
					grow = 1,
					basis = 0,
					min_width = 0,
					m.inline(prio[1], hl(prio[2])),
					m.inline(it.key, hl("bsapphire")),
					T.nowrap(m, it.title, it.status == "done" and hl("Done") or hl("text")),
					m.inline(status[1], hl(status[2])),
				}),
			})
		end
		local ratio = #issues > 0 and done / #issues or 0
		local sprint = data.sprint
		local left = ""
		if sprint and sprint.ends then
			local y, mo, d = sprint.ends:match("(%d+)-(%d+)-(%d+)")
			if y then
				local days = math.ceil((os.time({ year = y, month = mo, day = d, hour = 18 }) - os.time()) / 86400)
				left = days >= 0 and (days .. " days left") or "ended"
			end
		end
		return m.block({
			margin_top = 1,
			m.flex({
				justify = "between",
				m.inline({
					m.inline(ic(0xe75c) .. " ", hl("blue")),
					m.inline("Jira", hl("CardTitle")),
					m.inline(sprint and (" · " .. sprint.name) or " · my sprint", hl("Muted")),
				}),
				m.inline(left, hl("Muted")),
			}),
			m.flex({
				gap = 1,
				m.progress({ value = ratio, grow = 1, basis = 0, style = hl("blue"), track = hl("Track") }),
				m.inline(("%d%%"):format(math.floor(ratio * 100 + 0.5)), hl("bblue")),
			}),
			rows,
		})
	end
end

local function Today(state)
	local todos = D.todos(5)
	local rows = {}
	for i, t in ipairs(todos) do
		rows[i] = Row({
			on_press = function()
				state.close()
				vim.cmd.edit(vim.fn.fnameescape(t.file))
				vim.fn.search(vim.pesc(t.text), "w")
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
		rows[1] = m.block({ m.inline("✓ ", hl("green")), m.inline("Nothing on the list", hl("Muted")) })
	end
	return T.card(m, "Today", ic(0xf073), "peach", { rows, Jira(state) }, { border_style = state.lit("today") })
end

local NAV = {
	{ "f", ic(0xf0349), "Files", "files" },
	{ "r", ic(0xf07c), "Projects", "projects" },
	{ "p", ic(0xf407), "PRs", "prs" },
	{ "t", ic(0xf073), "Today", "today" },
	{ "g", ic(0xe702), "Git" },
	{ "d", ic(0xf308), "Docker" },
	{ "a", ic(0xf06a9), "Review" },
	{ "c", ic(0xf013), "Config" },
}

local function Nav(state)
	local buttons = {}
	for i, n in ipairs(NAV) do
		local on = function()
			return state.focus() == i
		end
		buttons[i] = m.button({
			on_press = function()
				state.focus(i)
				state.activate()
			end,
			style = function()
				return on() and hl("NavOn") or hl("NavOff")
			end,
			padding_left = 1,
			m.inline(function()
				return state.narrow() and (n[2] .. " ") or (n[2] .. " " .. n[3] .. " ")
			end),
			m.inline(" " .. n[1] .. " ", function()
				return on() and hl("NavKeyOn") or hl("NavKeyOff")
			end),
		})
	end
	return m.flex({ justify = "center", gap = 1, wrap = true, buttons })
end

local current

function M.close()
	if current then
		local c = current
		current = nil
		if c.win:valid() then
			c.win:close()
		end
	end
end

function M.open()
	if current and current.win:valid() then
		return
	end
	T.setup()
	local view, win = T.screen({ snap = true, press_key = { "<CR>" } })
	vim.bo[win.buf].filetype = "nixdash"

	local state = {
		projects = m.signal(nil),
		prs = m.signal(nil),
		pr_err = m.signal(nil),
		source = m.signal(vim.g.nixdash_pr_source or "forgejo"),
		jira = m.signal(nil),
		focus = m.signal(2),
		shown = m.signal(0),
		cards = m.signal(0),
	}
	state.close = M.close
	current = { win = win, view = view }

	function state.lit(key)
		return function()
			return NAV[state.focus()][4] == key and hl("CardFocus") or hl("CardBorder")
		end
	end

	local pr_job
	local function load_prs()
		if pr_job then
			pcall(pr_job.kill, pr_job, 15)
		end
		state.prs(nil)
		state.pr_err(nil)
		local src = state.source()
		pr_job = D.prs(src, function(list, err)
			if state.source() ~= src then
				return
			end
			state.prs(list)
			state.pr_err(err)
		end)
	end

	local function refresh()
		D.projects(6, state.projects)
		load_prs()
		D.jira(state.jira)
	end

	local actions = {
		files = function()
			M.close()
			require("snacks").picker.files()
		end,
		projects = function()
			M.close()
			require("snacks").picker.projects({ dev = { "~/projects" } })
		end,
		prs = function()
			local list = state.prs()
			if list and list[1] then
				vim.ui.open(list[1].url)
			end
		end,
		today = function()
			M.close()
			vim.cmd("LatestTodos")
		end,
		Git = function()
			M.close()
			vim.cmd("Neogit")
		end,
		Docker = function()
			M.close()
			require("ui.docker").open()
		end,
		Review = function()
			M.close()
			require("ui.review").open()
		end,
		Config = function()
			M.close()
			vim.cmd.tcd(vim.fn.fnameescape(vim.uv.os_homedir() .. "/nixicle"))
			vim.cmd.edit("modules/aspects/cli/editors/neovim/init.lua")
		end,
	}

	function state.activate()
		local n = NAV[state.focus()]
		local fn = actions[n[4] or n[3]]
		if fn then
			fn()
		end
	end

	local Clock = m.component(function()
		local now = m.signal(os.date("%H:%M"))
		m.on_cleanup(T.every(10000, function()
			now(os.date("%H:%M"))
		end))
		return m.inline(now, hl("btext"))
	end)

	local user = vim.env.USER or "you"
	local plugins = D.plugin_count()
	local startup = vim.g.nixdash_startuptime

	function state.narrow()
		return view:columns() < 100
	end

	function state.compact()
		return view:rows() < 31
	end

	function state.limit()
		return state.compact() and 4 or 6
	end

	local function tile(n, build)
		return m.show(function()
			return state.cards() >= n
		end, build(state), m.block({ height = 12 }))
	end

	view:render(m.flex({
		direction = "column",
		justify = "center",
		align = "center",
		height = function()
			return view:rows()
		end,
		m.block({
			width = function()
				return math.min(132, view:columns() - 2)
			end,
			function()
				local rows, cols = view:rows(), view:columns()
				if rows >= 40 and cols >= Logo.full.width + 2 then
					return Logo.Logo({ shown = state.shown })
				elseif rows >= 31 and cols >= Logo.letters.width + 2 then
					return Logo.Logo({ shown = state.shown, mode = "letters" })
				end
				return m.flex({
					justify = "center",
					m.inline({ m.inline(ic(0xf313) .. " ", hl("blue")), m.inline("neovim", hl("bblue")) }),
				})
			end,
			m.flex({
				justify = "center",
				margin_top = 1,
				wrap = true,
				m.inline({
					m.inline(D.greeting() .. ", ", hl("subtext")),
					m.inline(user, hl("bmauve")),
					m.inline("  ·  ", hl("Dim")),
					m.inline(ic(0xf073) .. " " .. os.date("%a %b %d") .. "  ", hl("subtext")),
					Clock(),
					m.inline("  ·  ", hl("Dim")),
					m.inline("⚡ ", hl("yellow")),
					m.inline(tostring(plugins), hl("byellow")),
					m.inline(" plugins", hl("Muted")),
					startup and m.inline((", %.0fms"):format(startup), hl("byellow")) or m.inline(""),
				}),
			}),
			m.block({ margin_top = 1, Nav(state) }),
			m.grid({
				margin_top = 1,
				columns = function()
					local w = math.min(132, view:columns() - 2)
					if w >= 96 then
						return { "1fr", "1fr", "1fr" }
					elseif w >= 70 then
						return { "1fr", "1fr" }
					end
					return { "1fr" }
				end,
				gap = { 0, 1 },
				tile(1, Projects),
				tile(2, PullRequests),
				tile(3, Today),
			}),
		}),
	}))

	for i = 1, 8 do
		vim.defer_fn(function()
			if win:valid() then
				state.shown(i)
			end
		end, i * 60)
	end
	for i = 1, 3 do
		vim.defer_fn(function()
			if win:valid() then
				state.cards(i)
			end
		end, 350 + i * 120)
	end
	refresh()

	local function map(lhs, fn)
		win:map("n", lhs, fn, { nowait = true })
	end
	for i, n in ipairs(NAV) do
		map(n[1], function()
			state.focus(i)
			state.activate()
		end)
	end
	map("<Tab>", function()
		state.focus(state.focus() % #NAV + 1)
	end)
	map("<S-Tab>", function()
		state.focus((state.focus() - 2) % #NAV + 1)
	end)
	map("s", function()
		state.source(state.source() == "forgejo" and "github" or "forgejo")
		vim.g.nixdash_pr_source = state.source()
		load_prs()
	end)
	map("R", refresh)
	map("q", M.close)
	win:on("WinClosed", function()
		if pr_job then
			pcall(pr_job.kill, pr_job, 15)
		end
		if current and current.win == win then
			current = nil
		end
	end, { win = true })
	return view
end

return M
