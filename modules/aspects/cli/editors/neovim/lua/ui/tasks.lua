local m = require("mochi")
local T = require("ui.theme")

local ic = T.ic
local hl = T.hl

local M = {}

local STAGES = {
	{ id = "todo", label = "Todo", color = "overlay" },
	{ id = "plan", label = "Plan", color = "lavender" },
	{ id = "doing", label = "Doing", color = "yellow" },
	{ id = "verify", label = "Verify", color = "sky" },
	{ id = "review", label = "Review", color = "mauve" },
	{ id = "shipped", label = "Shipped", color = "teal" },
	{ id = "done", label = "Done", color = "green" },
}

local AGENT = {
	needs_input = { "!", "red" },
	blocked = { "!", "red" },
	error = { "✗", "red" },
	working = { "●", "yellow" },
	done = { "✓", "green" },
	idle = { "○", "Muted" },
}

local function tuios(args, done)
	return T.job(vim.list_extend({ "tuios" }, args), done)
end

local function decode(stdout)
	local ok, v = pcall(vim.json.decode, stdout or "", { luanil = { object = true, array = true } })
	return ok and v or nil
end

local function ago(ns)
	if not ns or ns == 0 then
		return ""
	end
	return T.ago(os.date("!%Y-%m-%dT%H:%M:%SZ", math.floor(ns / 1e9)))
end

local current

function M.open()
	if current and current.win:valid() then
		return
	end
	T.setup()
	local view, win = T.screen({ press_key = false })
	vim.bo[win.buf].filetype = "nixtasks"
	current = { win = win }

	local cards = m.signal(nil)
	local err = m.signal(nil)
	local col = m.signal(1)
	local row = m.signal(1)
	local detail = m.signal(nil)
	local toast = T.toast(m)
	local handles = {}
	local polling = false
	local here = vim.env.TUIOS_SESSION

	local function track(h)
		if h then
			handles[#handles + 1] = h
		end
	end

	local function column(i)
		local out = {}
		for _, c in ipairs(cards() or {}) do
			if c.stage == STAGES[i].id then
				out[#out + 1] = c
			end
		end
		return out
	end

	local function card()
		return column(col())[row()]
	end

	local function key(c)
		return c and (c.session .. "/" .. c.id) or ""
	end

	local function clamp()
		row(math.max(1, math.min(row(), #column(col()))))
	end

	local function load_detail()
		local c = card()
		if not c then
			return detail(nil)
		end
		local k = key(c)
		track(tuios({ "task", "get", "-s", c.session, c.id, "--json" }, function(stdout)
			if key(card()) == k then
				detail(decode(stdout))
			end
		end))
	end

	local function poll(follow)
		if polling then
			return
		end
		polling = true
		track(tuios({ "task", "ls", "--all-sessions", "--json" }, function(stdout, res)
			polling = false
			if not win:valid() then
				return
			end
			local data = decode(stdout)
			if not data then
				err(vim.trim(res.stderr or "tuios daemon not running"))
				cards(cards() or {})
				return
			end
			err(nil)
			local prev = follow or key(card())
			local list = data.tasks or {}
			table.sort(list, function(a, b)
				if (a.session == here) ~= (b.session == here) then
					return a.session == here
				end
				return (a.stage_at or 0) > (b.stage_at or 0)
			end)
			cards(list)
			for ci in ipairs(STAGES) do
				for ri, c in ipairs(column(ci)) do
					if key(c) == prev then
						col(ci)
						row(ri)
					end
				end
			end
			clamp()
			if not detail() or key(detail()) ~= key(card()) then
				load_detail()
			end
		end))
	end

	local function body_h()
		return math.max(6, view:rows() - 4)
	end

	local function stage_count(id)
		local n = 0
		for _, c in ipairs(cards() or {}) do
			if c.stage == id then
				n = n + 1
			end
		end
		return n
	end

	local function Card(ci, ri, c)
		local on = col() == ci and row() == ri
		local a = c.holder and AGENT[c.holder.state or ""]
		local lines = {
			m.flex({
				gap = 1,
				white_space = "nowrap",
				m.inline(c.id, hl("Dim")),
				c.session ~= here and m.inline(c.session, hl("mauve")) or nil,
				m.block({ grow = 1 }),
				c.ask_first and m.inline(ic(0xf0b78), hl("peach")) or nil,
				c.blocked and m.inline("⊘", hl("red")) or nil,
			}),
			m.block({
				white_space = "normal",
				max_height = on and 4 or 2,
				overflow_y = "hidden",
				m.inline(c.title or "", hl(on and "btext" or "text")),
			}),
		}
		if c.holder then
			lines[#lines + 1] = m.flex({
				gap = 1,
				white_space = "nowrap",
				m.inline(a and a[1] or "·", hl(a and a[2] or "Muted")),
				T.nowrap(m, c.holder.name ~= "" and c.holder.name or c.holder.window:sub(1, 8), hl("sapphire")),
			})
		end
		if c.blocked then
			lines[#lines + 1] = T.nowrap(m, c.blocked.reason ~= "" and c.blocked.reason or "blocked", hl("red"))
		end
		return m.block({
			border = "rounded",
			border_style = hl(on and "CardFocus" or "CardBorder"),
			padding = { 0, 1 },
			style = on and hl("Sel") or nil,
			lines,
		})
	end

	local function Column(ci)
		local s = STAGES[ci]
		local on = col() == ci
		return m.block({
			grow = 1,
			basis = 0,
			min_width = 0,
			height = body_h,
			overflow_y = "hidden",
			m.flex({
				justify = "between",
				white_space = "nowrap",
				padding = { 0, 1 },
				style = hl(on and "Sel" or "Card"),
				m.inline(s.label, hl(on and ("b" .. s.color) or s.color)),
				m.inline(tostring(stage_count(s.id)), hl("Muted")),
			}),
			function()
				local list = column(ci)
				local out = {}
				local first = on and math.max(1, row() - 3) or 1
				for ri = first, #list do
					out[#out + 1] = Card(ci, ri, list[ri])
				end
				if #list == 0 then
					out[1] = m.block({ padding = { 1, 1 }, m.inline("—", hl("Dim")) })
				end
				return out
			end,
		})
	end

	local function Detail()
		return m.block({
			border = "rounded",
			border_style = hl("CardBorder"),
			padding = { 0, 1 },
			height = 7,
			overflow_y = "hidden",
			function()
				local d = detail()
				if err() then
					return m.block({ m.inline("✗ ", hl("red")), m.inline(err(), hl("Muted")) })
				end
				if not cards() then
					return m.block({
						m.loader({ name = "dots", style = hl("mauve") }),
						m.inline(" tuios task ls", hl("Muted")),
					})
				end
				if not d then
					return m.block({
						m.inline("No card here. ", hl("Muted")),
						m.inline(" a ", hl("Key")),
						m.inline(" adds one to " .. STAGES[col()].label, hl("Muted")),
					})
				end
				local hist = d.history and d.history[#d.history]
				return {
					m.flex({
						gap = 2,
						white_space = "nowrap",
						m.inline(d.id .. " · " .. d.session, hl("bmauve")),
						m.inline(d.title or "", hl("btext")),
						m.block({ grow = 1 }),
						hist and m.inline(hist.action .. " " .. ago(hist.at) .. " ago", hl("Muted")) or nil,
					}),
					m.block({
						white_space = "normal",
						max_height = 4,
						overflow_y = "hidden",
						m.inline(d.prompt ~= "" and d.prompt or "(no prompt)", hl("subtext")),
					}),
				}
			end,
		})
	end

	view:render(m.block({
		position = "relative",
		overflow_x = "clip",
		height = function()
			return view:rows()
		end,
		T.TopBar(
			m,
			ic(0xf0ae2),
			"TASKS",
			"mauve",
			m.inline(function()
				return "  " .. #(cards() or {}) .. " cards across sessions"
			end, hl("Muted"))
		),
		m.block({
			padding = { 0, 1 },
			m.flex({
				gap = 1,
				height = function()
					return body_h() - 7
				end,
				function()
					local out = {}
					for ci in ipairs(STAGES) do
						out[#out + 1] = Column(ci)
					end
					return out
				end,
			}),
			Detail(),
		}),
		m.block({
			position = "absolute",
			bottom = 0,
			left = 0,
			right = 0,
			T.Hints(m, {
				{ "h/l", "stage" },
				{ "j/k", "card" },
				{ "H/L", "move card" },
				{ "a", "add" },
				{ "x", "done" },
				{ "b", "block" },
				{ "r", "release" },
				{ "D", "remove" },
				{ "⏎", "jump" },
				{ "q", "close" },
			}),
		}),
		toast.view(),
	}))

	poll()
	local stop = T.every(3000, poll)

	local function select(c, r)
		col(c)
		row(r)
		clamp()
		load_detail()
	end

	local function report(ok_msg, follow)
		return function(out, res)
			toast.show(
				out and ("✓  " .. ok_msg) or ("✗  " .. vim.trim(res.stderr or "tuios failed"):gsub("\n.*", "")),
				out and "green" or "red"
			)
			detail(nil)
			poll(follow)
		end
	end

	local function shift(d)
		local c = card()
		local to = STAGES[col() + d]
		if not c or not to then
			return
		end
		tuios({ "task", "stage", "-s", c.session, c.id, to.id }, report(c.id .. " → " .. to.label, key(c)))
	end

	local function add()
		local session = here
		local stage = STAGES[col()].id
		local function ask_title()
			vim.ui.input({ prompt = "Card title (" .. session .. ", " .. stage .. "): " }, function(title)
				if not title or vim.trim(title) == "" then
					return
				end
				vim.ui.input({ prompt = "Prompt for the agent (empty for none): " }, function(prompt)
					if prompt == nil then
						return
					end
					local args = { "task", "add", "-s", session, "--stage", stage }
					if vim.trim(prompt) ~= "" then
						vim.list_extend(args, { "-p", prompt })
					end
					args[#args + 1] = vim.trim(title)
					tuios(args, report("Added to " .. session))
				end)
			end)
		end
		if session then
			return ask_title()
		end
		tuios({ "ls", "--json" }, function(stdout)
			local names = {}
			for _, s in ipairs(T.decode(stdout) or {}) do
				if not s.saved then
					names[#names + 1] = s.name
				end
			end
			vim.ui.select(names, { prompt = "Session for the card" }, function(choice)
				if choice then
					session = choice
					ask_title()
				end
			end)
		end)
	end

	local function act(args, msg, confirm)
		local c = card()
		if not c then
			return
		end
		local cmd = { "task", args[1], "-s", c.session, c.id }
		vim.list_extend(cmd, vim.list_slice(args, 2))
		local function go()
			tuios(cmd, report(c.id .. " " .. msg, key(c)))
		end
		if not confirm then
			return go()
		end
		vim.ui.select({ "No", "Yes, " .. confirm }, { prompt = c.id .. ": " .. (c.title or "") }, function(choice)
			if choice and choice:match("^Yes") then
				go()
			end
		end)
	end

	local function block()
		local c = card()
		if not c then
			return
		end
		if c.blocked then
			return act({ "block", "--clear" }, "unblocked")
		end
		vim.ui.input({ prompt = "Why is " .. c.id .. " stuck? " }, function(reason)
			if reason == nil then
				return
			end
			local args = { "block" }
			if vim.trim(reason) ~= "" then
				args[2] = reason
			end
			act(args, "blocked")
		end)
	end

	local function jump()
		local c = card()
		if not c or not c.holder then
			return toast.show("No pane holds this card", "yellow")
		end
		local function focus()
			tuios({ "focus-window", "-s", c.session, c.holder.window }, function() end)
		end
		if c.session == here then
			focus()
			return win:close()
		end
		tuios({ "switch-session", c.session }, function(out, res)
			if out then
				focus()
				win:close()
			else
				toast.show("✗  " .. vim.trim(res.stderr or "switch failed"):gsub("\n.*", ""), "red")
			end
		end)
	end

	local function map(lhs, fn)
		win:map("n", lhs, fn, { nowait = true })
	end
	map("h", function()
		select(math.max(1, col() - 1), row())
	end)
	map("l", function()
		select(math.min(#STAGES, col() + 1), row())
	end)
	map("j", function()
		select(col(), row() + 1)
	end)
	map("k", function()
		select(col(), row() - 1)
	end)
	map("H", function()
		shift(-1)
	end)
	map("L", function()
		shift(1)
	end)
	map("a", add)
	map("x", function()
		act({ "done" }, "done")
	end)
	map("b", block)
	map("r", function()
		act({ "release" }, "released", "let it go")
	end)
	map("D", function()
		act({ "rm" }, "removed", "remove it")
	end)
	map("<CR>", jump)
	map("R", function()
		poll()
	end)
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
