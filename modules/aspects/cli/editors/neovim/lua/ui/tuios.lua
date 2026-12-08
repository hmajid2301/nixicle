local m = require("mochi")
local T = require("ui.theme")

local ic = T.ic
local hl = T.hl

local M = {}

local STATE = {
	needs_input = { "!", "red", "needs you", 0 },
	blocked = { "!", "red", "blocked", 0 },
	error = { "✗", "red", "error", 0 },
	working = { "●", "yellow", "working", 1 },
	done = { "✓", "green", "done", 2 },
	idle = { "○", "Muted", "idle", 3 },
}

local function state_of(s)
	return STATE[s or ""] or { " ", "Dim", "shell", 4 }
end

local function home(path)
	return (path or ""):gsub("^" .. vim.pesc(vim.uv.os_homedir()), "~")
end

local function tuios(args, done)
	return T.job(vim.list_extend({ "tuios" }, args), done)
end

local current

function M.open()
	if current and current.win:valid() then
		return
	end
	T.setup()
	local view, win = T.screen({ press_key = false })
	vim.bo[win.buf].filetype = "nixtuios"
	current = { win = win }

	local rows = m.signal(nil)
	local err = m.signal(nil)
	local sel = m.signal(1)
	local preview = m.signal(nil)
	local inbox = m.signal(nil)
	local collapsed = m.signal({})
	local toast = T.toast(m)
	local handles = {}
	local polling = false
	local here = vim.env.TUIOS_SESSION

	local function track(h)
		if h then
			handles[#handles + 1] = h
		end
	end

	local function row()
		local list = rows()
		return list and list[sel()]
	end

	local function load_preview()
		local r = row()
		if not r or r.kind ~= "window" then
			preview(nil)
			return
		end
		local id = r.window.id
		track(tuios({ "capture-pane", "-s", r.session.name, id, "--trim", "--lines", "80" }, function(stdout)
			local cur = row()
			if not cur or cur.kind ~= "window" or cur.window.id ~= id then
				return
			end
			local lines = {}
			for _, line in ipairs(vim.split(stdout or "", "\n", { plain = true })) do
				lines[#lines + 1] = line:gsub("\27%[[%d;?]*[A-Za-z]", ""):gsub("%s+$", "")
			end
			preview(lines)
		end))
	end

	local function build(sessions, agents)
		local by_window = {}
		for _, a in ipairs(agents) do
			by_window[a.window_id] = a
		end
		table.sort(sessions, function(a, b)
			if (a.name == here) ~= (b.name == here) then
				return a.name == here
			end
			return (a.last_active or 0) > (b.last_active or 0)
		end)
		local out = {}
		for _, s in ipairs(sessions) do
			local wins = {}
			for _, w in ipairs(s.windows or {}) do
				local a = by_window[w.id]
				w.agent = a
				w.state = a and a.state or w.agent_state
				wins[#wins + 1] = w
			end
			table.sort(wins, function(a, b)
				if a.workspace ~= b.workspace then
					return (a.workspace or 0) < (b.workspace or 0)
				end
				return state_of(a.state)[4] < state_of(b.state)[4]
			end)
			local worst = 4
			for _, w in ipairs(wins) do
				worst = math.min(worst, state_of(w.state)[4])
			end
			out[#out + 1] = { kind = "session", session = s, count = #wins, worst = worst }
			if not collapsed()[s.name] then
				for _, w in ipairs(wins) do
					out[#out + 1] = { kind = "window", session = s, window = w }
				end
			end
		end
		return out
	end

	local raw = { sessions = nil, agents = {} }
	local agents = m.signal({})
	local n_sessions = m.signal(0)

	local function rebuild()
		if not raw.sessions then
			return
		end
		local prev = row()
		local list = build(vim.deepcopy(raw.sessions), raw.agents)
		agents(raw.agents)
		n_sessions(#raw.sessions)
		rows(list)
		if prev then
			for i, r in ipairs(list) do
				local same = r.kind == prev.kind
					and r.session.name == prev.session.name
					and (r.kind == "session" or r.window.id == prev.window.id)
				if same then
					sel(i)
				end
			end
		end
		sel(math.max(1, math.min(sel(), #list)))
	end

	local function poll()
		if polling then
			return
		end
		polling = true
		local left = 3
		local function finish()
			left = left - 1
			if left > 0 then
				return
			end
			polling = false
			if not win:valid() then
				return
			end
			rebuild()
			load_preview()
		end
		track(tuios({ "ls", "--json" }, function(stdout, res)
			local list = T.decode(stdout)
			if type(list) ~= "table" then
				err(vim.trim(res.stderr or "tuios daemon not running"))
				raw.sessions = raw.sessions or {}
			else
				err(nil)
				local live = {}
				for _, s in ipairs(list) do
					if not s.saved then
						live[#live + 1] = s
					end
				end
				raw.sessions = live
			end
			finish()
		end))
		track(tuios({ "list-agents", "--all-sessions", "--json" }, function(stdout)
			local data = T.decode(stdout)
			raw.agents = data and data.agents or {}
			finish()
		end))
		track(tuios({ "list-attention", "--json" }, function(stdout)
			inbox(T.decode(stdout))
			finish()
		end))
	end

	local function counts()
		local c = { needs = 0, working = 0, done = 0, agents = 0 }
		for _, a in ipairs(agents()) do
			c.agents = c.agents + 1
			if a.needs_you then
				c.needs = c.needs + 1
			elseif a.state == "working" then
				c.working = c.working + 1
			elseif a.state == "done" then
				c.done = c.done + 1
			end
		end
		return c
	end

	local function narrow()
		return view:columns() < 120
	end

	local function body_h()
		return math.max(6, view:rows() - 4)
	end

	local function SessionRow(i, r)
		local s = r.session
		local on = sel() == i
		local st = state_of(({ [0] = "needs_input", "working", "done", "idle" })[r.worst])
		return m.flex({
			gap = 1,
			white_space = "nowrap",
			style = on and hl("Sel") or nil,
			m.inline(on and "▎" or " ", on and hl("SelBar") or nil),
			m.inline(collapsed()[s.name] and "▸" or "▾", hl("Muted")),
			m.inline(s.attached and ic(0xf0379) or ic(0xf489), hl(s.attached and "green" or "Dim")),
			m.inline(s.name, hl(s.name == here and "bmauve" or "btext")),
			r.worst < 4 and m.inline(st[1], hl(st[2])) or nil,
			T.nowrap(
				m,
				s.worktree and s.worktree.branch and (ic(0xe725) .. " " .. s.worktree.branch) or "",
				hl("mauve")
			),
			m.inline(r.count .. " pane" .. (r.count == 1 and "" or "s"), hl("Muted")),
		})
	end

	local function WindowRow(i, r)
		local w = r.window
		local on = sel() == i
		local st = state_of(w.state)
		local a = w.agent
		local title = (a and a.name ~= "" and a.name) or w.title or ""
		title = title:gsub("^π%s*", "")
		return m.flex({
			gap = 1,
			white_space = "nowrap",
			padding_left = 3,
			style = on and hl("Sel") or nil,
			m.inline(on and "▎" or " ", on and hl("SelBar") or nil),
			m.inline(tostring(w.workspace or "·"), hl("Dim")),
			st[4] == 1 and m.loader({ name = "dots", style = hl("yellow") }) or m.inline(st[1], hl(st[2])),
			T.nowrap(m, title, on and hl("btext") or hl("text")),
			m.inline(w.agent_harness or w.foreground_cmd or "", hl("sapphire")),
		})
	end

	local function List()
		return T.card(m, "Sessions", ic(0xf489), "mauve", {
			function()
				local list = rows()
				if err() then
					return m.block({ m.inline("✗ ", hl("red")), m.inline(err(), hl("Muted")) })
				end
				if not list then
					return m.block({
						m.loader({ name = "dots", style = hl("mauve") }),
						m.inline(" tuios ls", hl("Muted")),
					})
				end
				local avail = body_h() - 3
				local first = math.max(1, math.min(sel() - math.floor(avail / 2), #list - avail + 1))
				local out = {}
				for i = first, math.min(#list, first + avail - 1) do
					local r = list[i]
					out[#out + 1] = r.kind == "session" and SessionRow(i, r) or WindowRow(i, r)
				end
				return out
			end,
		}, {
			grow = 2,
			basis = 0,
			height = body_h,
			badge = m.inline(function()
				local c = counts()
				return {
					m.inline("! " .. c.needs .. " ", hl("red")),
					m.inline("● " .. c.working .. " ", hl("yellow")),
					m.inline("✓ " .. c.done, hl("green")),
				}
			end),
		})
	end

	local function Preview()
		return T.card(
			m,
			function()
				local r = row()
				if not r then
					return "Preview"
				end
				if r.kind == "session" then
					return r.session.name
				end
				return r.session.name .. " · " .. ((r.window.title or ""):gsub("^π%s*", ""))
			end,
			ic(0xf120),
			"blue",
			{
				function()
					local r = row()
					if not r then
						return m.block("Select a pane", hl("Muted"))
					end
					if r.kind == "session" then
						local s = r.session
						local out = {
							m.flex({
								gap = 1,
								m.inline(ic(0xf07b), hl("blue")),
								T.nowrap(
									m,
									home(s.worktree and s.worktree.path or (s.windows[1] or {}).cwd),
									hl("text")
								),
							}),
							m.flex({
								gap = 1,
								m.inline(ic(0xf0379), hl(s.attached and "green" or "Muted")),
								m.inline(s.attached and "attached" or "detached", hl("text")),
								m.inline(
									("· %dx%d · ws %s"):format(
										s.width or 0,
										s.height or 0,
										s.current_workspace or "?"
									),
									hl("Muted")
								),
							}),
							m.flex({
								gap = 1,
								m.inline(ic(0xf017), hl("peach")),
								m.inline(
									"active " .. T.ago(os.date("!%Y-%m-%dT%H:%M:%SZ", s.last_active or 0)) .. " ago",
									hl("text")
								),
							}),
							m.block({
								margin_top = 1,
								m.inline("⏎ switch to it   C close a pane   N new session", hl("Muted")),
							}),
						}
						return out
					end
					local w = r.window
					local a = w.agent
					local st = state_of(w.state)
					local out = {
						m.flex({
							gap = 2,
							white_space = "nowrap",
							m.inline(
								" " .. st[1] .. " " .. st[3]:upper() .. " ",
								hl(
									st[4] == 0 and "bgred"
										or st[4] == 1 and "bgyellow"
										or st[4] == 2 and "bggreen"
										or "KeyDim"
								)
							),
							m.inline({ m.inline(ic(0xf07b) .. " ", hl("blue")), m.inline(home(w.cwd), hl("text")) }),
							a and a.queued and a.queued > 0 and m.inline(a.queued .. " queued", hl("mauve")) or nil,
							a and a.unread and a.unread > 0 and m.inline(a.unread .. " unread", hl("sky")) or nil,
						}),
					}
					if a and a.message and a.message ~= "" then
						out[#out + 1] = m.block({ padding_left = 1, m.inline(a.message, hl("yellow")) })
					end
					local lines = preview() or {}
					local used = #out + 3
					local h = math.max(3, body_h() - used)
					out[#out + 1] = m.block({ margin_top = 1 })
					for k = math.max(1, #lines - h + 1), #lines do
						out[#out + 1] = m.block({
							white_space = "nowrap",
							overflow_x = "hidden",
							padding_left = 1,
							style = hl("Card"),
							m.inline(lines[k] == "" and " " or lines[k], hl("subtext")),
						})
					end
					return out
				end,
			},
			{ grow = 3, basis = 0, height = body_h }
		)
	end

	view:render(m.block({
		position = "relative",
		overflow_x = "clip",
		height = function()
			return view:rows()
		end,
		T.TopBar(
			m,
			ic(0xf489),
			"TUIOS",
			"mauve",
			m.inline(function()
				return "  " .. n_sessions() .. " sessions · " .. counts().agents .. " agents"
			end, hl("Muted")),
			m.inline(function()
				local ib = inbox()
				local n = ib and ib.total or 0
				if n == 0 then
					return m.inline(" inbox empty ", hl("KeyDim"))
				end
				local c = ib.counts or {}
				local urgent = (c.approval or 0) + (c.question or 0) + (c.ask or 0) + (c.errored or 0)
				return m.inline((" %s inbox %d "):format(ic(0xf01ee), n), urgent > 0 and hl("bgred") or hl("bgblue"))
			end)
		),
		m.block({
			padding = { 0, 1 },
			function()
				if narrow() then
					return List()
				end
				return m.flex({ gap = 1, List(), Preview() })
			end,
		}),
		m.block({
			position = "absolute",
			bottom = 0,
			left = 0,
			right = 0,
			T.Hints(m, {
				{ "⏎", "jump" },
				{ "p", "prompt" },
				{ "c", "ctrl-c" },
				{ "N", "new session" },
				{ "C", "close pane" },
				{ "za", "fold" },
				{ "]n", "next needs-you" },
				{ "R", "refresh" },
			}),
		}),
		toast.view(),
	}))

	poll()
	local stop = T.every(2000, poll)

	local function move(d)
		local n = #(rows() or {})
		if n == 0 then
			return
		end
		local nxt = math.max(1, math.min(n, sel() + d))
		if nxt ~= sel() then
			sel(nxt)
			preview(nil)
			load_preview()
		end
	end

	local function report(ok_msg)
		return function(out, res)
			toast.show(
				out and ("✓  " .. ok_msg) or ("✗  " .. vim.trim(res.stderr or "tuios failed"):gsub("\n.*", "")),
				out and "green" or "red"
			)
			poll()
		end
	end

	local function jump()
		local r = row()
		if not r then
			return
		end
		local s = r.session.name
		local function focus()
			if r.kind == "window" then
				tuios({ "focus-window", "-s", s, r.window.id }, function() end)
			end
		end
		if s == here then
			focus()
			return win:close()
		end
		tuios({ "switch-session", s }, function(out, res)
			if out then
				focus()
				win:close()
			else
				toast.show("✗  " .. vim.trim(res.stderr or "switch failed"), "red")
			end
		end)
	end

	local function prompt()
		local r = row()
		if not r or r.kind ~= "window" then
			return
		end
		local w = r.window
		local agent = w.agent ~= nil
		vim.ui.input({ prompt = (agent and "Queue for " or "Run in ") .. r.session.name .. ": " }, function(text)
			if not text or vim.trim(text) == "" then
				return
			end
			if agent then
				tuios({ "queue", "-s", r.session.name, "-w", w.id, text }, report("Queued for " .. r.session.name))
			else
				tuios(
					{ "send-text", "-s", r.session.name, "-w", w.id, text .. "\n" },
					report("Sent to " .. r.session.name)
				)
			end
		end)
	end

	local function interrupt()
		local r = row()
		if not r or r.kind ~= "window" then
			return
		end
		vim.ui.select(
			{ "No", "Yes, send ctrl-c" },
			{ prompt = "Interrupt " .. (r.window.title or "") .. "?" },
			function(c)
				if c and c:match("^Yes") then
					tuios({ "send-keys", "-s", r.session.name, "-w", r.window.id, "ctrl+c" }, report("Interrupted"))
				end
			end
		)
	end

	local function new_session()
		vim.ui.input({ prompt = "Session dir: ", default = vim.fn.getcwd(), completion = "dir" }, function(dir)
			if not dir or vim.trim(dir) == "" then
				return
			end
			dir = vim.fs.normalize(vim.trim(dir))
			local name = vim.fs.basename(dir):gsub("[^%w%-_]", "-")
			tuios({ "switch-session", "--create", "--cwd", dir, name }, report("Session " .. name))
		end)
	end

	local function close_pane()
		local r = row()
		if not r or r.kind ~= "window" then
			return
		end
		if r.window.id == vim.env.TUIOS_PANE_ID then
			return toast.show("That is this pane", "yellow")
		end
		vim.ui.select({ "No", "Yes, close it" }, { prompt = "Close " .. (r.window.title or "") .. "?" }, function(c)
			if c and c:match("^Yes") then
				tuios({ "close-window", "-s", r.session.name, r.window.id }, report("Closed"))
			end
		end)
	end

	local function fold()
		local r = row()
		if not r then
			return
		end
		local c = vim.deepcopy(collapsed())
		c[r.session.name] = not c[r.session.name] or nil
		collapsed(c)
		rebuild()
		for i, x in ipairs(rows() or {}) do
			if x.kind == "session" and x.session.name == r.session.name then
				sel(i)
			end
		end
	end

	local function next_needs()
		local list = rows() or {}
		for k = 1, #list do
			local i = (sel() - 1 + k) % #list + 1
			local r = list[i]
			if r.kind == "window" and state_of(r.window.state)[4] == 0 then
				sel(i)
				preview(nil)
				return load_preview()
			end
		end
		toast.show("Nothing needs you", "green")
	end

	local function map(lhs, fn)
		win:map("n", lhs, fn, { nowait = true })
	end
	map("j", function()
		move(1)
	end)
	map("k", function()
		move(-1)
	end)
	map("<CR>", jump)
	map("p", prompt)
	map("c", interrupt)
	map("N", new_session)
	map("C", close_pane)
	map("za", fold)
	map("<Tab>", fold)
	map("]n", next_needs)
	map("R", poll)
	map("q", function()
		win:close()
	end)
	win:on("WinClosed", function()
		stop()
		toast.close()
		for _, h in ipairs(handles) do
			pcall(h.kill, h, 15)
		end
		current = nil
	end, { win = true })
	return view
end

return M
