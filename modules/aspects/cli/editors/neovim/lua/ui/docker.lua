local m = require("mochi")
local T = require("ui.theme")

local ic = T.ic
local hl = T.hl

local M = {}

local SPARK = { "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }
local HISTORY = 90
local MAX_LOGS = 300

local STATE = {
	running = { " ● RUNNING  ", "bggreen" },
	exited = { " ○ EXITED   ", "KeyDim" },
	created = { " ○ CREATED  ", "KeyDim" },
	paused = { " ‖ PAUSED   ", "bgyellow" },
	restarting = { " ↻ RESTART  ", "bgpeach" },
	dead = { " ✗ DEAD     ", "bgred" },
	removing = { " ✗ REMOVING ", "bgred" },
}

local LEVELS = {
	{ "error", "ERROR", "bgred" },
	{ "fatal", "ERROR", "bgred" },
	{ "panic", "ERROR", "bgred" },
	{ "warn", "WARN", "bgyellow" },
	{ "debug", "DEBUG", "KeyDim" },
	{ "trace", "DEBUG", "KeyDim" },
	{ "info", "INFO", "bgblue" },
}

local function level_of(text)
	local lower = text:lower()
	for _, l in ipairs(LEVELS) do
		if lower:find("%f[%a]" .. l[1]) then
			return l[2], l[3]
		end
	end
end

local UNITS =
	{ b = 1, kb = 1e3, kib = 1024, mb = 1e6, mib = 1024 ^ 2, gb = 1e9, gib = 1024 ^ 3, tb = 1e12, tib = 1024 ^ 4 }

local function bytes(s)
	local n, unit = (s or ""):match("([%d%.]+)%s*(%a*)")
	return (tonumber(n) or 0) * (UNITS[(unit or "b"):lower()] or 1)
end

local function human(b)
	if b >= 1024 ^ 3 then
		return ("%.1f GB"):format(b / 1024 ^ 3)
	elseif b >= 1024 ^ 2 then
		return ("%.0f MB"):format(b / 1024 ^ 2)
	end
	return ("%.0f KB"):format(b / 1024)
end

local function ports_of(raw)
	local out, seen = {}, {}
	for host, inner in (raw or ""):gmatch("[%d%.:]*:(%d+)%->(%d+)") do
		local p = host .. "→" .. inner
		if not seen[p] then
			seen[p] = true
			out[#out + 1] = p
		end
	end
	return table.concat(out, " ")
end

local function decode_lines(stdout)
	local out = {}
	for line in (stdout or ""):gmatch("[^\n]+") do
		local ok, v = pcall(vim.json.decode, line)
		if ok and type(v) == "table" then
			out[#out + 1] = v
		end
	end
	return out
end

local function project_of(labels)
	return (labels or ""):match("com%.docker%.compose%.project=([^,]+)")
end

local function terminal(cmd)
	vim.cmd("botright split | resize 15")
	vim.cmd.terminal(cmd)
	vim.cmd.startinsert()
end

local current

function M.open()
	if current and current.win:valid() then
		return
	end
	T.setup()
	local view, win = T.screen({ press_key = false })
	vim.bo[win.buf].filetype = "nixdocker"

	local containers = m.signal(nil)
	local stats = m.signal({})
	local history = {}
	local hist_tick = m.signal(0)
	local sel = m.signal(1)
	local tab = m.signal(1)
	local full = m.signal(false)
	local logs = m.signal({})
	local toast = m.signal(nil)
	local images = m.signal(nil)
	local volumes = m.signal(nil)
	local context = m.signal("default")
	local host_mem = m.signal(0)
	local err = m.signal(nil)
	local jobs = {}
	local stop_poll, log_job, stats_job, toast_timer
	current = { win = win }

	local function selected()
		local list = containers()
		return list and list[sel()]
	end

	local function flash(msg, kind)
		toast({ msg, kind or "green" })
		if toast_timer then
			toast_timer:stop()
		else
			toast_timer = assert(vim.uv.new_timer())
		end
		toast_timer:start(
			2200,
			0,
			vim.schedule_wrap(function()
				toast(nil)
			end)
		)
	end

	local function load_containers(done)
		T.job({ "docker", "ps", "-a", "--format", "json" }, function(stdout, res)
			if not stdout then
				err(vim.trim(res.stderr or "docker is not reachable"))
				containers({})
				return
			end
			err(nil)
			local list = {}
			for _, c in ipairs(decode_lines(stdout)) do
				list[#list + 1] = {
					id = c.ID,
					name = c.Names,
					image = c.Image,
					state = c.State,
					status = c.Status,
					ports = ports_of(c.Ports),
					project = project_of(c.Labels),
				}
			end
			table.sort(list, function(a, b)
				if (a.state == "running") ~= (b.state == "running") then
					return a.state == "running"
				end
				if (a.project or "") ~= (b.project or "") then
					return (a.project or "~") < (b.project or "~")
				end
				return a.name < b.name
			end)
			local prev = selected()
			containers(list)
			if prev then
				for i, c in ipairs(list) do
					if c.id == prev.id then
						sel(i)
					end
				end
			end
			sel(math.max(1, math.min(sel(), #list)))
			if done then
				done()
			end
		end)
	end

	local function poll_stats()
		if stats_job then
			return
		end
		stats_job = T.job({ "docker", "stats", "--no-stream", "--format", "json" }, function(stdout)
			stats_job = nil
			if not stdout or not win:valid() then
				return
			end
			local by = {}
			for _, s in ipairs(decode_lines(stdout)) do
				local used, total = (s.MemUsage or ""):match("^(.-)%s*/%s*(.+)$")
				local cpu = tonumber((s.CPUPerc or "0"):match("[%d%.]+")) or 0
				local entry = {
					cpu = cpu,
					mem = bytes(used),
					mem_pct = tonumber((s.MemPerc or "0"):match("[%d%.]+")) or 0,
					net = s.NetIO,
					pids = s.PIDs,
				}
				by[s.ID] = entry
				host_mem(bytes(total))
				local h = history[s.ID] or {}
				h[#h + 1] = cpu
				if #h > HISTORY then
					table.remove(h, 1)
				end
				history[s.ID] = h
			end
			stats(by)
			hist_tick(hist_tick() + 1)
		end)
	end

	local function follow_logs()
		if log_job then
			pcall(log_job.kill, log_job, 15)
			log_job = nil
		end
		logs({})
		local c = selected()
		if not c then
			return
		end
		local id = c.id
		local buffer, pending = {}, false
		local partial = ""
		local function push(_, data)
			if not data then
				return
			end
			partial = partial .. data
			for line in partial:gmatch("([^\n]*)\n") do
				buffer[#buffer + 1] = line
			end
			partial = partial:match("[^\n]*$") or ""
			if pending then
				return
			end
			pending = true
			vim.schedule(function()
				pending = false
				local c2 = selected()
				if not c2 or c2.id ~= id then
					return
				end
				local list = vim.list_slice(logs())
				for _, line in ipairs(buffer) do
					local ts, rest = line:match("^(%d+%-%d+%-%d+T[%d:]+)%S*%s(.*)$")
					local text = (rest or line):gsub("\27%[[%d;]*m", ""):gsub("\t", "  ")
					text = text:gsub("^%[?%d+%-%d+%-%d+[T ][%d:%.]+Z?%]?%s*", "")
					list[#list + 1] = { time = ts and ts:sub(12, 19) or "", text = text }
				end
				buffer = {}
				if #list > MAX_LOGS then
					list = vim.list_slice(list, #list - MAX_LOGS + 1)
				end
				logs(list)
			end)
		end
		local ok, handle = pcall(
			vim.system,
			{ "docker", "logs", "-f", "--timestamps", "--tail", "200", id },
			{ text = true, stdout = push, stderr = push }
		)
		log_job = ok and handle or nil
	end

	local function load_aux()
		T.job({ "docker", "context", "show" }, function(stdout)
			if stdout then
				context(vim.trim(stdout))
			end
		end)
		T.job({ "docker", "images", "--format", "json" }, function(stdout)
			images(decode_lines(stdout))
		end)
		T.job({ "docker", "volume", "ls", "--format", "json" }, function(stdout)
			volumes(decode_lines(stdout))
		end)
	end

	local function act(args, label)
		local c = selected()
		if not c then
			return
		end
		flash(ic(0xf110) .. "  " .. label .. " " .. c.name .. "…", "yellow")
		jobs[#jobs + 1] = T.job(vim.list_extend({ "docker" }, vim.list_extend(args, { c.id })), function(stdout, res)
			if stdout then
				flash("✓  " .. label .. " " .. c.name, "green")
			else
				flash("✗  " .. vim.trim(res.stderr or "failed"):gsub("\n.*", ""), "red")
			end
			load_containers(follow_logs)
		end)
	end

	local A = {}
	function A.restart()
		act({ "restart" }, "Restarted")
	end
	function A.toggle()
		local c = selected()
		if not c then
			return
		end
		if c.state == "running" then
			act({ "stop" }, "Stopped")
		else
			act({ "start" }, "Started")
		end
	end
	function A.remove()
		local c = selected()
		if not c then
			return
		end
		vim.ui.select({ "No", "Yes, remove " .. c.name }, { prompt = "Remove container?" }, function(choice)
			if choice and choice:match("^Yes") then
				act({ "rm", "-f" }, "Removed")
			end
		end)
	end
	function A.logs()
		local c = selected()
		if c then
			terminal("docker logs -f --tail 500 " .. c.id)
		end
	end
	function A.exec()
		local c = selected()
		if c and c.state == "running" then
			terminal(("docker exec -it %s sh -c 'command -v bash >/dev/null && exec bash || exec sh'"):format(c.id))
		end
	end
	function A.inspect()
		local c = selected()
		if not c then
			return
		end
		T.job({ "docker", "inspect", c.id }, function(stdout)
			if not stdout then
				return
			end
			vim.cmd("botright vsplit")
			local buf = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(stdout, "\n"))
			vim.bo[buf].filetype = "json"
			vim.api.nvim_win_set_buf(0, buf)
		end)
	end

	local ACTIONS = {
		{ "r", 0xf0450, "Restart", A.restart, "blue" },
		{ "s", 0xf04db, "Stop / start", A.toggle, "peach" },
		{ "L", 0xf18d, "Logs in terminal", A.logs, "teal" },
		{ "e", 0xf489, "Exec shell", A.exec, "green" },
		{ "i", 0xf05a, "Inspect", A.inspect, "mauve" },
		{ "x", 0xf01b4, "Remove", A.remove, "red" },
	}

	function A.menu()
		local c = selected()
		if not c then
			return
		end
		local pop = Mochi.window({
			width = 30,
			height = #ACTIONS,
			border = "rounded",
			title = " " .. c.name .. " ",
			title_pos = "center",
			enter = true,
			dim = 0.5,
		})
		local pview = Mochi.view(pop, { snap = true, hide_cursor = true })
		local function close()
			pview:destroy()
			pop:close()
		end
		pop:on("WinClosed", function()
			pview:destroy()
		end, { win = true })
		local rows = {}
		for i, a in ipairs(ACTIONS) do
			local hovered = m.signal(false)
			local run = function()
				close()
				a[4]()
			end
			pop:map("n", a[1], run, { nowait = true })
			rows[i] = m.button({
				width = "full",
				on_hover = hovered,
				on_press = run,
				style = function()
					return hovered() and hl("Sel") or nil
				end,
				m.flex({
					justify = "between",
					padding = { 0, 1 },
					m.inline({ m.inline(ic(a[2]) .. "  ", hl(a[5])), m.inline(a[3], hl("text")) }),
					m.inline(" " .. a[1] .. " ", function()
						return hovered() and hl("Key") or hl("blue")
					end),
				}),
			})
		end
		pview:render(m.block(rows))
	end

	local function narrow()
		return view:columns() < 110
	end

	local function list_rows()
		local n = #(containers() or {})
		local cap = math.max(3, math.floor((view:rows() - (narrow() and 10 or 12)) / 2))
		return math.max(1, math.min(n, cap))
	end

	local function bottom_height()
		local n = #(containers() or {})
		local shown = list_rows()
		local used = 1 + (narrow() and 1 or 3) + 3 + shown + (n > shown and 1 or 0) + 1
		return math.max(3, view:rows() - used - 3)
	end

	local function cpu_hl(v)
		return v >= 60 and hl("red") or v >= 25 and hl("yellow") or hl("green")
	end

	local function Tile(icon, label, color, value)
		return m.block({
			grow = 1,
			basis = 0,
			min_width = 0,
			border = "rounded",
			border_style = hl("CardBorder"),
			padding = { 0, 1 },
			m.flex({
				justify = "between",
				gap = 1,
				m.inline({ m.inline(ic(icon) .. " ", hl(color)), m.inline(label, hl("Muted")) }),
				m.inline(value, hl("b" .. color)),
			}),
		})
	end

	local function totals()
		local cpu, mem, running, total = 0, 0, 0, 0
		for _, s in pairs(stats()) do
			cpu = cpu + s.cpu
			mem = mem + s.mem
		end
		for _, c in ipairs(containers() or {}) do
			total = total + 1
			running = running + (c.state == "running" and 1 or 0)
		end
		return cpu, mem, running, total
	end

	local function stat_values()
		local cpu, mem, running, total = totals()
		local host = host_mem()
		local list = images()
		return {
			{ 0xf4bc, "CPU", "sky", ("%.1f%%"):format(cpu) },
			{ 0xefc5, "Memory", "mauve", host > 0 and (human(mem) .. " / " .. human(host)) or human(mem) },
			{ 0xf308, "Containers", "green", running .. " / " .. total },
			{ 0xf1c5, "Images", "peach", list and tostring(#list) or "…" },
		}
	end

	local function Stats()
		if narrow() then
			return m.flex({
				justify = "center",
				gap = 3,
				white_space = "nowrap",
				overflow_x = "hidden",
				function()
					local out = {}
					for _, v in ipairs(stat_values()) do
						out[#out + 1] = m.inline({
							m.inline(ic(v[1]) .. " ", hl(v[3])),
							m.inline(v[4], hl("b" .. v[3])),
						})
					end
					return out
				end,
			})
		end
		return m.flex({
			gap = 1,
			Tile(0xf4bc, "CPU", "sky", function()
				local cpu = totals()
				return ("%.1f%%"):format(cpu)
			end),
			Tile(0xefc5, "Memory", "mauve", function()
				local _, mem = totals()
				local total = host_mem()
				return total > 0 and (human(mem) .. " / " .. human(total)) or human(mem)
			end),
			Tile(0xf308, "Containers", "green", function()
				local _, _, running, total = totals()
				return running .. " / " .. total
			end),
			Tile(0xf1c5, "Images", "peach", function()
				local list = images()
				return list and tostring(#list) or "…"
			end),
		})
	end

	local function ContainerRows()
		return function()
			local list = containers()
			if not list then
				return m.block({ m.loader({ name = "dots", style = hl("blue") }), m.inline(" docker ps", hl("Muted")) })
			end
			if err() then
				return m.block({ m.inline("✗ ", hl("red")), m.inline(err(), hl("Muted")) })
			end
			if #list == 0 then
				return m.block({ m.inline(ic(0xf308) .. " ", hl("Muted")), m.inline("No containers", hl("Muted")) })
			end
			local avail = list_rows()
			local first = math.max(1, math.min(sel() - math.floor(avail / 2), #list - avail + 1))
			local last = math.min(#list, first + avail - 1)
			local wide = view:columns() >= 120
			local cells = {}
			local function row_style(i)
				return function()
					return sel() == i and hl("Sel") or nil
				end
			end
			for i = first, last do
				local c = list[i]
				local st = STATE[c.state] or STATE.exited
				local style = row_style(i)
				local function cpu()
					local s = stats()[c.id]
					return s and s.cpu or 0
				end
				local function mem()
					local s = stats()[c.id]
					return s and s.mem or 0
				end
				vim.list_extend(cells, {
					m.inline({
						style = style,
						white_space = "nowrap",
						m.inline(function()
							return sel() == i and "▎" or " "
						end, function()
							return sel() == i and hl("SelBar") or nil
						end),
						m.inline(ic(0xf308) .. " ", c.state == "running" and hl("sky") or hl("Dim")),
					}),
					T.nowrap(m, c.name, c.state == "running" and hl("btext") or hl("Muted"), { style = style }),
					T.nowrap(m, c.image, hl("Muted"), { style = style }),
					m.inline({ style = style, white_space = "nowrap", m.inline(st[1], hl(st[2])) }),
					m.block({
						style = style,
						white_space = "nowrap",
						m.progress({
							value = function()
								return math.min(1, cpu() / 100)
							end,
							width = "full",
							style = function()
								return cpu_hl(cpu())
							end,
							track = hl("Track"),
						}),
					}),
					m.inline(function()
						return ("%5.1f%%"):format(cpu())
					end, function()
						return sel() == i and hl("btext") or hl("subtext")
					end),
					m.inline(function()
						local b = mem()
						return b > 0 and ("%8s"):format(human(b)) or ("%8s"):format("—")
					end, hl("mauve")),
					wide and T.nowrap(
						m,
						c.ports ~= "" and c.ports or (c.project or ""),
						c.ports ~= "" and hl("teal") or hl("Dim"),
						{ style = style }
					) or nil,
				})
			end
			local columns = wide and { 3, "2fr", "2fr", 12, "1fr", 6, 8, "2fr" } or { 3, "2fr", "1fr", 12, "1fr", 6, 8 }
			return m.block({
				m.grid({ columns = columns, gap = { 0, 1 }, cells }),
				#list > avail and m.block(("  %d–%d of %d"):format(first, last, #list), hl("Dim")) or nil,
			})
		end
	end

	local function Containers()
		return T.card(m, "Containers", ic(0xf308), "sky", { ContainerRows() }, {
			badge = m.inline(function()
				local _, _, running, total = totals()
				return {
					m.inline(" " .. running .. " running ", hl("bggreen")),
					m.inline(" " .. total .. " total", hl("Muted")),
				}
			end),
		})
	end

	local function Chart(height)
		return T.card(
			m,
			function()
				local c = selected()
				return "CPU · " .. (c and c.name or "")
			end,
			ic(0xf4bc),
			"green",
			{
				m.canvas({
					display = "block",
					width = "full",
					height = height,
					draw = function(ctx)
						hist_tick()
						local c = selected()
						local h = c and history[c.id] or {}
						local w = ctx.width - 6
						local peak = 10
						for _, v in ipairs(h) do
							peak = math.max(peak, v)
						end
						peak = math.ceil(peak / 10) * 10
						ctx:text(0, 0, ("%4d%%"):format(peak), hl("Dim"))
						ctx:text(0, height - 1, "   0%", hl("Dim"))
						for y = 0, height - 1 do
							ctx:set(5, y, "│", hl("Dim"))
						end
						local start = math.max(1, #h - w + 1)
						for k = start, #h do
							local x = 6 + (k - start) + math.max(0, w - #h)
							local level = h[k] / peak * height
							for row = 1, height do
								local fill = level - (row - 1)
								local ch = fill >= 1 and "█"
									or fill > 0 and SPARK[math.max(1, math.ceil(fill * 8))]
									or nil
								if ch then
									ctx:set(x, height - row, ch, cpu_hl(h[k]))
								end
							end
						end
						if #h == 0 then
							ctx:text(8, math.floor(height / 2), "waiting for stats…", hl("Muted"))
						end
					end,
				}),
			},
			{
				grow = 2,
				basis = 0,
				badge = m.inline(function()
					hist_tick()
					local c = selected()
					local s = c and stats()[c.id]
					return s and ((s.pids or "?") .. " pids") or "stopped"
				end, hl("Muted")),
			}
		)
	end

	local function Logs(height)
		return T.card(
			m,
			function()
				local c = selected()
				return "Logs · " .. (c and c.name or "")
			end,
			ic(0xf18d),
			"peach",
			{
				function()
					local list = logs()
					local h = height()
					local out = {}
					for i = math.max(1, #list - h + 1), #list do
						local e = list[i]
						local label, badge = level_of(e.text)
						out[#out + 1] = m.block({
							white_space = "nowrap",
							overflow_x = "hidden",
							text_overflow = "…",
							e.time ~= "" and m.inline(e.time .. " ", hl("Dim")) or nil,
							label and m.inline((" %-5s "):format(label), hl(badge)) or m.inline("       "),
							m.inline(
								" " .. (label and e.text:gsub("^%[?%u+%]?:?%s+", "", 1) or e.text),
								label == "ERROR" and hl("red") or hl("subtext")
							),
						})
					end
					if #out == 0 then
						out[1] = m.block("no output", hl("Muted"))
					end
					return out
				end,
			},
			{
				grow = 3,
				basis = 0,
				badge = m.flex({
					gap = 1,
					m.inline({
						m.loader({ name = "dots", style = hl("green") }),
						m.inline(" following", hl("Muted")),
					}),
					m.inline({
						m.inline(" f ", hl("Key")),
						m.inline(function()
							return full() and " exit" or " full"
						end, hl("Muted")),
					}),
				}),
			}
		)
	end

	local function List(title, icon, color, signal, render)
		return T.card(m, title, ic(icon), color, {
			function()
				local list = signal()
				if not list then
					return m.loader({ name = "dots", style = hl("blue") })
				end
				local cells = {}
				for i = 1, math.min(#list, view:rows() - 8) do
					vim.list_extend(cells, render(list[i]))
				end
				return m.grid({ columns = { "3fr", "1fr", "1fr" }, gap = { 0, 2 }, cells })
			end,
		}, {
			badge = m.inline(function()
				local list = signal()
				return list and (#list .. " total") or ""
			end, hl("Muted")),
		})
	end

	local TABS = { { "1", "Containers" }, { "2", "Images" }, { "3", "Volumes" } }

	local function TopBar()
		local tabs = {}
		for i, t in ipairs(TABS) do
			tabs[#tabs + 1] = m.inline(function()
				return narrow() and (" " .. t[1] .. " " .. t[2]:sub(1, 3) .. " ") or (" " .. t[1] .. " " .. t[2] .. " ")
			end, function()
				return tab() == i and hl("bgsky") or hl("subtext")
			end)
			tabs[#tabs + 1] = m.inline(" ")
		end
		return m.flex({
			justify = "between",
			style = hl("Card"),
			padding = { 0, 1 },
			m.block({
				grow = 1,
				basis = 0,
				min_width = 0,
				white_space = "nowrap",
				overflow_x = "hidden",
				text_overflow = "…",
				m.inline(" " .. ic(0xf308) .. " docker ", hl("bgsky")),
				m.inline("  context ", hl("Muted")),
				m.inline(context, hl("bmauve")),
				m.inline(function()
					local c = selected()
					return (c and c.project) and ("   compose " .. c.project) or ""
				end, hl("peach")),
			}),
			m.inline({ white_space = "nowrap", tabs }),
		})
	end

	local function Hints()
		return m.flex({
			justify = "center",
			gap = 2,
			white_space = "nowrap",
			overflow_x = "hidden",
			m.inline(function()
				local out = {}
				local keys = {
					{ "⏎", "actions" },
					{ "r", "restart" },
					{ "s", "stop/start" },
					{ "e", "shell" },
					{ "L", "logs" },
					{ "x", "remove" },
					{ "R", "refresh" },
				}
				if narrow() then
					keys = vim.list_slice(keys, 1, 4)
				end
				for _, a in ipairs(keys) do
					out[#out + 1] = m.inline(" " .. a[1] .. " ", hl("KeyDim"))
					out[#out + 1] = m.inline(" " .. a[2] .. "  ", hl("Muted"))
				end
				return out
			end),
		})
	end

	local function Page()
		return function()
			if tab() == 2 then
				return List("Images", 0xf1c5, "peach", images, function(i)
					return {
						T.nowrap(m, i.Repository .. ":" .. i.Tag, hl("text")),
						m.inline(i.Size or "", hl("mauve")),
						m.inline(i.CreatedSince or "", hl("Muted")),
					}
				end)
			elseif tab() == 3 then
				return List("Volumes", 0xf1c0, "teal", volumes, function(v)
					return {
						T.nowrap(m, v.Name, hl("text")),
						m.inline(v.Driver or "", hl("Muted")),
						m.inline(v.Scope or "", hl("Muted")),
					}
				end)
			end
			if full() then
				return Logs(function()
					return view:rows() - 5
				end)
			end
			local wide = view:columns() >= 110
			local logs_h = bottom_height
			return m.block({
				Stats(),
				Containers(),
				wide and m.flex({ gap = 1, Chart(bottom_height()), Logs(logs_h) }) or Logs(logs_h),
			})
		end
	end

	view:render(m.block({
		position = "relative",
		overflow_x = "clip",
		height = function()
			return view:rows()
		end,
		TopBar(),
		m.block({ padding = { 0, 1 }, Page() }),
		m.block({ position = "absolute", bottom = 0, left = 0, right = 0, Hints() }),
		m.show(function()
			return toast() ~= nil
		end, function()
			return m.block({
				position = "absolute",
				top = 1,
				right = 2,
				z = 20,
				border = "rounded",
				border_style = hl(toast()[2]),
				style = hl("Card"),
				padding = { 0, 1 },
				transition = { right = 180 },
				starting = function(space)
					return { right = -space.width }
				end,
				m.inline(toast()[1], hl("b" .. toast()[2])),
			})
		end),
	}))

	load_containers(follow_logs)
	load_aux()
	poll_stats()
	stop_poll = T.every(2000, poll_stats)
	local stop_list = T.every(10000, function()
		load_containers()
	end)

	local function move(d)
		local list = containers() or {}
		if #list == 0 then
			return
		end
		local nxt = math.max(1, math.min(#list, sel() + d))
		if nxt ~= sel() then
			sel(nxt)
			follow_logs()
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
	map("<Down>", function()
		move(1)
	end)
	map("<Up>", function()
		move(-1)
	end)
	map("gg", function()
		move(-math.huge)
	end)
	map("G", function()
		move(math.huge)
	end)
	map("<CR>", A.menu)
	map("r", A.restart)
	map("s", A.toggle)
	map("x", A.remove)
	map("L", A.logs)
	map("e", A.exec)
	map("i", A.inspect)
	map("f", function()
		full(not full())
	end)
	map("<Esc>", function()
		full(false)
	end)
	map("R", function()
		load_containers(follow_logs)
		load_aux()
		poll_stats()
	end)
	for i in ipairs(TABS) do
		map(tostring(i), function()
			tab(i)
		end)
	end
	map("q", function()
		win:close()
	end)

	win:on("WinClosed", function()
		stop_poll()
		stop_list()
		if toast_timer and not toast_timer:is_closing() then
			toast_timer:stop()
			toast_timer:close()
		end
		for _, j in ipairs({ log_job, stats_job, unpack(jobs) }) do
			if j then
				pcall(j.kill, j, 15)
			end
		end
		current = nil
	end, { win = true })
	return view
end

return M
