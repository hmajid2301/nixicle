local m = require("mochi")
local T = require("ui.theme")

local ic = T.ic
local hl = T.hl

local M = {}

local STATE = {
	working = { " ● WORKING ", "bgyellow", 1 },
	blocked = { " ! BLOCKED ", "bgred", 0 },
	done = { " ✓ DONE    ", "bggreen", 2 },
	idle = { " ○ IDLE    ", "KeyDim", 3 },
	unknown = { " ? UNKNOWN ", "KeyDim", 4 },
}

local function state_of(s)
	return STATE[s] or STATE.unknown
end

local SESSION_DIRS = {
	vim.uv.os_homedir() .. "/.local/state/pi/sessions",
	vim.uv.os_homedir() .. "/.pi/agent/sessions",
}

local function session_file(id)
	if not id then
		return nil
	end
	for _, dir in ipairs(SESSION_DIRS) do
		local hits = vim.fn.glob(dir .. "/**/*" .. id .. ".jsonl", false, true)
		if hits[1] then
			return hits[1]
		end
	end
end

local function tail_session(path)
	local fd = path and io.open(path, "rb")
	if not fd then
		return nil
	end
	local size = fd:seek("end")
	fd:seek("set", math.max(0, size - 400000))
	local data = fd:read("*a")
	fd:close()
	local info =
		{ name = nil, model = nil, tokens = 0, cost = 0, last_user = nil, last_text = nil, tools = {}, turns = 0 }
	local head = io.open(path, "rb")
	if head then
		for _ = 1, 40 do
			local line = head:read("*l")
			if not line then
				break
			end
			local ok, e = pcall(vim.json.decode, line)
			if ok and type(e) == "table" and e.type == "model_change" then
				info.model = e.modelId
			end
		end
		head:close()
	end
	for line in data:gmatch("[^\n]+") do
		local ok, e = pcall(vim.json.decode, line)
		if ok and type(e) == "table" then
			if e.type == "session_info" and e.name then
				info.name = e.name
			elseif e.type == "model_change" then
				info.model = e.modelId
			elseif e.type == "message" and type(e.message) == "table" then
				local msg = e.message
				info.updated = e.timestamp
				if msg.role == "user" then
					info.turns = info.turns + 1
					for _, c in ipairs(type(msg.content) == "table" and msg.content or {}) do
						if c.type == "text" and not c.text:match("^%[") then
							info.last_user = c.text
						end
					end
					if type(msg.content) == "string" then
						info.last_user = msg.content
					end
				elseif msg.role == "assistant" then
					for _, c in ipairs(type(msg.content) == "table" and msg.content or {}) do
						if c.type == "text" and vim.trim(c.text) ~= "" then
							info.last_text = c.text
						elseif c.type == "toolCall" then
							info.tools[#info.tools + 1] = { name = c.name, args = c.arguments, at = e.timestamp }
							if #info.tools > 8 then
								table.remove(info.tools, 1)
							end
						end
					end
					local u = msg.usage
					if type(u) == "table" then
						info.tokens = u.totalTokens or info.tokens
						if type(u.cost) == "table" then
							info.cost = info.cost + (u.cost.total or 0)
						end
					end
				end
			end
		end
	end
	return info
end

local function tool_summary(t)
	local a = type(t.args) == "table" and t.args or {}
	local detail = a.command or a.path or a.file or a.query or a.pattern or a.task or a.url or ""
	if type(detail) == "table" then
		detail = vim.inspect(detail)
	end
	return tostring(detail):gsub("\n.*", "")
end

local function herdr(args, done)
	return T.job(vim.list_extend({ "herdr" }, args), done)
end

local current

function M.open()
	if current and current.win:valid() then
		return
	end
	T.setup()
	local view, win = T.screen({ press_key = false })
	vim.bo[win.buf].filetype = "nixagents"
	current = { win = win }

	local agents = m.signal(nil)
	local err = m.signal(nil)
	local sel = m.signal(1)
	local details = m.signal({})
	local screen = m.signal(nil)
	local toast = T.toast(m)
	local handles = {}
	local polling = false
	local pane = m.signal("list")
	local cache = {}

	local function track(h)
		if h then
			handles[#handles + 1] = h
		end
	end

	local function agent()
		local list = agents()
		return list and list[sel()]
	end

	local function load_screen()
		local a = agent()
		if not a then
			return
		end
		local pane = a.pane_id
		track(herdr({ "agent", "read", pane, "--source", "recent-unwrapped", "--lines", "60" }, function(stdout)
			local cur = agent()
			if not cur or cur.pane_id ~= pane then
				return
			end
			local out = T.decode(stdout)
			local text = out and out.result and (out.result.text or out.result.output) or stdout or ""
			if type(text) ~= "string" then
				text = vim.inspect(text)
			end
			local lines = {}
			for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
				line = line:gsub("\27%[[%d;?]*[A-Za-z]", ""):gsub("%s+$", "")
				lines[#lines + 1] = line
			end
			while #lines > 0 and lines[#lines] == "" do
				table.remove(lines)
			end
			screen(lines)
		end))
	end

	local function load_details(list)
		local d = vim.deepcopy(details())
		for _, a in ipairs(list) do
			local id = a.agent_session and a.agent_session.value
			if id then
				local path = cache[id] or session_file(id)
				cache[id] = path
				local st = path and vim.uv.fs_stat(path)
				local mtime = st and st.mtime.sec or 0
				if not d[id] or d[id].mtime ~= mtime then
					local info = tail_session(path) or {}
					info.mtime = mtime
					info.path = path
					d[id] = info
				end
			end
		end
		details(d)
	end

	local function poll()
		if polling then
			return
		end
		polling = true
		track(T.job({ "herdr", "api", "snapshot" }, function(stdout, res)
			polling = false
			if not win:valid() then
				return
			end
			local data = T.decode(stdout)
			local snap = data and data.result and data.result.snapshot
			if not snap then
				err(vim.trim(res.stderr or "herdr is not running"))
				agents({})
				return
			end
			err(nil)
			local ws = {}
			for _, w in ipairs(snap.workspaces or {}) do
				ws[w.workspace_id] = w.label
			end
			local list = {}
			for _, a in ipairs(snap.agents or {}) do
				a.workspace = ws[a.workspace_id] or ""
				list[#list + 1] = a
			end
			table.sort(list, function(x, y)
				local sx, sy = state_of(x.agent_status)[3], state_of(y.agent_status)[3]
				if sx ~= sy then
					return sx < sy
				end
				return x.workspace < y.workspace
			end)
			local prev = agent()
			agents(list)
			if prev then
				for i, a in ipairs(list) do
					if a.pane_id == prev.pane_id then
						sel(i)
					end
				end
			end
			sel(math.max(1, math.min(sel(), #list)))
			load_details(list)
			load_screen()
		end))
	end

	local function info_of(a)
		local id = a and a.agent_session and a.agent_session.value
		return id and details()[id] or {}
	end

	local function counts()
		local c = { working = 0, blocked = 0, done = 0, idle = 0 }
		for _, a in ipairs(agents() or {}) do
			c[a.agent_status] = (c[a.agent_status] or 0) + 1
		end
		return c
	end

	local function narrow()
		return view:columns() < 120
	end

	local function body_h()
		return math.max(6, view:rows() - 4)
	end

	local function List()
		return T.card(m, "Agents", ic(0xf06a9), "mauve", {
			function()
				local list = agents()
				if err() then
					return m.block({ m.inline("✗ ", hl("red")), m.inline(err(), hl("Muted")) })
				end
				if not list then
					return m.block({
						m.loader({ name = "dots", style = hl("mauve") }),
						m.inline(" herdr snapshot", hl("Muted")),
					})
				end
				if #list == 0 then
					return m.block("No agents running", hl("Muted"))
				end
				local out = {}
				for i, a in ipairs(list) do
					local st = state_of(a.agent_status)
					local info = info_of(a)
					local title = info.name or a.terminal_title or ""
					title = title:gsub("^π%s*", "")
					if title == a.workspace then
						title = ""
					end
					local function on()
						return sel() == i
					end
					local style = function()
						return on() and hl("Sel") or nil
					end
					out[#out + 1] = m.block({
						style = style,
						m.flex({
							gap = 1,
							white_space = "nowrap",
							m.inline(function()
								return on() and "▎" or " "
							end, function()
								return on() and hl("SelBar") or nil
							end),
							m.inline(st[1], hl(st[2])),
							m.inline(a.workspace, hl("bsapphire")),
							T.nowrap(m, title, on() and hl("btext") or hl("text")),
							m.inline(T.ago(info.updated), hl("Muted")),
						}),
						m.flex({
							gap = 1,
							white_space = "nowrap",
							padding_left = 14,
							m.inline(ic(0xf07b), hl("Dim")),
							T.nowrap(m, (a.cwd or ""):gsub("^" .. vim.pesc(vim.uv.os_homedir()), "~"), hl("Muted")),
							m.inline(info.model or a.agent or "", hl("Dim")),
						}),
					})
				end
				return out
			end,
		}, {
			grow = narrow() and 1 or 2,
			basis = 0,
			height = body_h,
			badge = m.inline(function()
				local c = counts()
				return {
					m.inline("● " .. c.working .. " ", hl("yellow")),
					m.inline("! " .. c.blocked .. " ", hl("red")),
					m.inline("✓ " .. c.done .. " ", hl("green")),
					m.inline("○ " .. c.idle, hl("Muted")),
				}
			end),
		})
	end

	local function Detail()
		return T.card(
			m,
			function()
				local a = agent()
				local info = info_of(a)
				return a and ((info.name or a.terminal_title or ""):gsub("^π%s*", "")) or "Agent"
			end,
			ic(0xf0b79),
			"blue",
			{
				function()
					local a = agent()
					if not a then
						return m.block("Select an agent", hl("Muted"))
					end
					local info = info_of(a)
					local st = state_of(a.agent_status)
					local out = {
						m.flex({
							gap = 2,
							white_space = "nowrap",
							m.inline(st[1], hl(st[2])),
							m.inline({
								m.inline(ic(0xf0e7) .. " ", hl("peach")),
								m.inline(info.model or "?", hl("text")),
							}),
							m.inline({
								m.inline(ic(0xf1c0) .. " ", hl("teal")),
								m.inline(("%dk ctx"):format(math.floor((info.tokens or 0) / 1000)), hl("text")),
							}),
							info.cost and info.cost > 0 and m.inline({
								m.inline("$", hl("green")),
								m.inline(("%.2f"):format(info.cost), hl("text")),
							}) or nil,
							m.inline(("%d turns"):format(info.turns or 0), hl("Muted")),
						}),
					}
					if info.last_user then
						out[#out + 1] = m.block({
							margin_top = 1,
							m.inline("❯ ", hl("bmauve")),
							m.inline("Last prompt", hl("Muted")),
						})
						out[#out + 1] = m.block({
							max_height = 3,
							overflow_y = "hidden",
							padding_left = 2,
							m.inline(vim.trim(info.last_user):gsub("\n+", " "), hl("text")),
						})
					end
					if #(info.tools or {}) > 0 then
						out[#out + 1] =
							m.block({ margin_top = 1, m.inline(ic(0xf0ad) .. " Recent tools", hl("Muted")) })
						for k = math.max(1, #info.tools - 4), #info.tools do
							local t = info.tools[k]
							out[#out + 1] = m.flex({
								gap = 1,
								padding_left = 2,
								white_space = "nowrap",
								m.inline(("%-6s"):format(t.name or "?"), hl("sapphire")),
								T.nowrap(m, tool_summary(t), hl("subtext")),
							})
						end
					end
					out[#out + 1] = m.block({ margin_top = 1, m.inline(ic(0xf120) .. " Terminal", hl("Muted")) })
					local lines = screen() or {}
					local used = 10 + math.min(#(info.tools or {}), 5)
					local h = math.max(3, body_h() - used)
					for k = math.max(1, #lines - h + 1), #lines do
						out[#out + 1] = m.block({
							white_space = "nowrap",
							overflow_x = "hidden",
							padding_left = 2,
							style = hl("Card"),
							m.inline(lines[k] == "" and " " or lines[k], hl("subtext")),
						})
					end
					return out
				end,
			},
			{
				grow = 3,
				basis = 0,
				height = body_h,
				badge = m.inline(function()
					local a = agent()
					return a and a.pane_id:gsub("^.*:", "") or ""
				end, hl("Dim")),
			}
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
			ic(0xf06a9),
			"Agents",
			"mauve",
			m.inline("  herdr", hl("Muted")),
			m.inline(function()
				local c = counts()
				return c.blocked > 0 and m.inline(" " .. c.blocked .. " waiting for you ", hl("bgred")) or m.inline("")
			end)
		),
		m.block({
			padding = { 0, 1 },
			function()
				if narrow() then
					return pane() == "list" and List() or Detail()
				end
				return m.flex({ gap = 1, List(), Detail() })
			end,
		}),
		m.block({
			position = "absolute",
			bottom = 0,
			left = 0,
			right = 0,
			T.Hints(m, {
				{ "⏎", "jump to pane" },
				{ "⇥", "details" },
				{ "p", "prompt" },
				{ "c", "ctrl-c" },
				{ "o", "open session" },
				{ "R", "refresh" },
			}),
		}),
		toast.view(),
	}))

	poll()
	local stop = T.every(3000, poll)

	local function move(d)
		local n = #(agents() or {})
		if n == 0 then
			return
		end
		local nxt = math.max(1, math.min(n, sel() + d))
		if nxt ~= sel() then
			sel(nxt)
			screen(nil)
			load_screen()
		end
	end

	local function jump()
		local a = agent()
		if not a then
			return
		end
		herdr({ "agent", "focus", a.pane_id }, function(out, res)
			if out then
				win:close()
			else
				toast.show("✗  " .. vim.trim(res.stderr or "focus failed"), "red")
			end
		end)
	end

	local function prompt()
		local a = agent()
		if not a then
			return
		end
		vim.ui.input({ prompt = "Prompt " .. a.workspace .. ": " }, function(text)
			if not text or vim.trim(text) == "" then
				return
			end
			herdr({ "agent", "prompt", a.pane_id, text }, function(out, res)
				toast.show(
					out and "✓  Sent to " .. a.workspace or ("✗  " .. vim.trim(res.stderr or "")),
					out and "green" or "red"
				)
				poll()
			end)
		end)
	end

	local function interrupt()
		local a = agent()
		if not a then
			return
		end
		vim.ui.select({ "No", "Yes, interrupt" }, { prompt = "Send ctrl-c to " .. a.workspace .. "?" }, function(choice)
			if choice and choice:match("^Yes") then
				herdr({ "agent", "send-keys", a.pane_id, "ctrl+c" }, function()
					toast.show("Interrupted " .. a.workspace, "yellow")
					poll()
				end)
			end
		end)
	end

	local function open_session()
		local info = info_of(agent())
		if info.path then
			win:close()
			vim.cmd.edit(vim.fn.fnameescape(info.path))
			vim.cmd("normal! G")
		end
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
	map("<Tab>", function()
		pane(pane() == "list" and "detail" or "list")
	end)
	map("p", prompt)
	map("c", interrupt)
	map("o", open_session)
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
