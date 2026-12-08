local m = require("mochi")
local T = require("ui.theme")

local ic = T.ic
local hl = T.hl

local M = {}

local GROUPS = {
	{ id = "replace", label = "Replace", sign = "±", color = "peach" },
	{ id = "delete", label = "Destroy", sign = "-", color = "red" },
	{ id = "create", label = "Create", sign = "+", color = "green" },
	{ id = "update", label = "Update", sign = "~", color = "yellow" },
	{ id = "read", label = "Read", sign = "≡", color = "sky" },
	{ id = "drift", label = "Drift", sign = "≠", color = "mauve" },
}

local function kind_of(actions)
	local a = table.concat(actions or {}, ",")
	if a == "delete,create" or a == "create,delete" then
		return "replace"
	end
	return a ~= "" and a or "no-op"
end

local function render(v)
	if v == vim.NIL or v == nil then
		return "null"
	end
	if type(v) == "table" then
		return vim.json.encode(v)
	end
	if type(v) == "string" then
		return '"' .. v .. '"'
	end
	return tostring(v)
end

local function attr_diff(change)
	local before = type(change.before) == "table" and change.before or {}
	local after = type(change.after) == "table" and change.after or {}
	local unknown = type(change.after_unknown) == "table" and change.after_unknown or {}
	local bs = type(change.before_sensitive) == "table" and change.before_sensitive or {}
	local as = type(change.after_sensitive) == "table" and change.after_sensitive or {}
	local keys, seen = {}, {}
	for _, t in ipairs({ before, after, unknown }) do
		for k in pairs(t) do
			if not seen[k] then
				seen[k] = true
				keys[#keys + 1] = k
			end
		end
	end
	table.sort(keys)
	local out = {}
	for _, k in ipairs(keys) do
		local b = (bs[k] and bs[k] ~= vim.NIL and bs[k] ~= false) and "(sensitive)" or render(before[k])
		local a = (as[k] and as[k] ~= vim.NIL and as[k] ~= false) and "(sensitive)"
			or (unknown[k] == true and "(known after apply)" or render(after[k]))
		if b ~= a then
			out[#out + 1] = { key = k, before = b, after = a, forces = false }
		end
	end
	local forces = {}
	for _, path in ipairs(change.replace_paths or {}) do
		if type(path) == "table" and type(path[1]) == "string" then
			forces[path[1]] = true
		end
	end
	for _, d in ipairs(out) do
		d.forces = forces[d.key] or false
	end
	return out
end

local function parse_plan(plan)
	local groups, noop = {}, 0
	for _, g in ipairs(GROUPS) do
		groups[g.id] = {}
	end
	for _, rc in ipairs(plan.resource_changes or {}) do
		local kind = kind_of(rc.change and rc.change.actions)
		if groups[kind] then
			table.insert(groups[kind], {
				address = rc.address,
				type = rc.type,
				provider = (rc.provider_name or ""):match("[^/]+$") or "",
				reason = rc.action_reason,
				attrs = attr_diff(rc.change or {}),
				kind = kind,
			})
		else
			noop = noop + 1
		end
	end
	for _, rc in ipairs(plan.resource_drift or {}) do
		table.insert(groups.drift, {
			address = rc.address,
			type = rc.type,
			provider = (rc.provider_name or ""):match("[^/]+$") or "",
			attrs = attr_diff(rc.change or {}),
			kind = "drift",
		})
	end
	local outputs = {}
	for name, oc in pairs(plan.output_changes or {}) do
		local kind = kind_of(oc.actions)
		if kind ~= "no-op" then
			outputs[#outputs + 1] = { name = name, kind = kind }
		end
	end
	table.sort(outputs, function(a, b)
		return a.name < b.name
	end)
	return { groups = groups, noop = noop, outputs = outputs, errored = plan.errored }
end

local current

function M.open(opts)
	opts = opts or {}
	if current and current.win:valid() then
		return
	end
	local repo = opts.repo or vim.uv.os_homedir() .. "/nixicle"
	T.setup()
	local view, win = T.screen({ press_key = false })
	vim.bo[win.buf].filetype = "nixtofu"
	current = { win = win }

	local result = m.signal(nil)
	local running = m.signal(false)
	local progress = m.signal({ refreshed = 0, started = 0, phase = "" })
	local diags = m.signal({})
	local summary = m.signal(nil)
	local err = m.signal(nil)
	local sel = m.signal(1)
	local open = m.signal({})
	local started = m.signal(nil)
	local toast = T.toast(m)
	local handle
	local tmpdir

	local function cleanup_tmp()
		if tmpdir then
			vim.fn.delete(tmpdir, "rf")
			tmpdir = nil
		end
	end

	local rows = m.memo(function()
		local r = result()
		local out = {}
		if not r then
			return out
		end
		for _, g in ipairs(GROUPS) do
			local list = r.groups[g.id]
			if #list > 0 then
				out[#out + 1] = { kind = "group", group = g, count = #list }
				for _, res in ipairs(list) do
					out[#out + 1] = { kind = "res", group = g, res = res }
				end
			end
		end
		return out
	end)

	local function selectable()
		local idx = {}
		for i, r in ipairs(rows()) do
			if r.kind == "res" then
				idx[#idx + 1] = i
			end
		end
		return idx
	end

	local function load_json(path)
		local fd = io.open(path)
		if not fd then
			return nil
		end
		local data = fd:read("*a")
		fd:close()
		return T.decode(data)
	end

	local function on_line(line)
		local ev = line:match("^%s*{") and T.decode(line)
		if not ev then
			return
		end
		local p = vim.deepcopy(progress())
		if ev.type == "refresh_start" then
			p.started = p.started + 1
			p.phase = "refreshing"
		elseif ev.type == "refresh_complete" then
			p.refreshed = p.refreshed + 1
			p.last = ev.hook and ev.hook.resource and ev.hook.resource.addr or p.last
		elseif ev.type == "planned_change" then
			p.phase = "planning"
		elseif ev.type == "diagnostic" and ev.diagnostic then
			local d = vim.deepcopy(diags())
			d[#d + 1] = {
				severity = ev.diagnostic.severity,
				summary = (ev.diagnostic.summary or ""):gsub("\n.*", ""),
				address = ev.diagnostic.address,
			}
			diags(d)
		elseif ev.type == "change_summary" then
			summary(ev.changes)
		end
		progress(p)
	end

	local function run()
		if running() then
			return
		end
		cleanup_tmp()
		running(true)
		err(nil)
		diags({})
		summary(nil)
		progress({ refreshed = 0, started = 0, phase = "init" })
		started(vim.uv.now())
		tmpdir = vim.fn.tempname()
		vim.fn.mkdir(tmpdir, "p", "0700")
		local out = tmpdir .. "/plan"
		local buf = ""
		local ok, h = pcall(vim.system, { "task", "tofu:plan-json", "OUT=" .. out }, {
			cwd = repo,
			text = true,
			stdout = function(_, data)
				if not data then
					return
				end
				buf = buf .. data
				local lines = {}
				while true do
					local nl = buf:find("\n", 1, true)
					if not nl then
						break
					end
					lines[#lines + 1] = buf:sub(1, nl - 1)
					buf = buf:sub(nl + 1)
				end
				if #lines > 0 then
					vim.schedule(function()
						for _, l in ipairs(lines) do
							on_line(l)
						end
					end)
				end
			end,
		}, function(res)
			vim.schedule(function()
				handle = nil
				running(false)
				if not win:valid() then
					return cleanup_tmp()
				end
				local plan = load_json(out .. ".json")
				cleanup_tmp()
				if not plan then
					err(vim.trim((res.stderr or ""):gsub("\27%[[%d;]*m", "")):match("[^\n]*$") or "plan failed")
					return
				end
				result(parse_plan(plan))
				local s = selectable()
				sel(s[1] or 1)
				open({})
			end)
		end)
		if not ok then
			running(false)
			err(tostring(h))
			return
		end
		handle = h
	end

	local function load_file(path)
		local plan = load_json(path)
		if not plan then
			err("cannot read " .. path)
			return
		end
		result(parse_plan(plan))
		local s = selectable()
		sel(s[1] or 1)
	end

	local function body_h()
		return math.max(6, view:rows() - 4)
	end

	local function totals()
		local r = result()
		local t = {}
		for _, g in ipairs(GROUPS) do
			t[g.id] = r and #r.groups[g.id] or 0
		end
		return t, r and r.noop or 0
	end

	local function line_count(row)
		if row.kind ~= "res" then
			return 1
		end
		if not open()[row.res.address] then
			return 1
		end
		return 1 + math.max(1, #row.res.attrs)
	end

	local function ResRow(i, row)
		local res, g = row.res, row.group
		local function on()
			return sel() == i
		end
		local expanded = open()[res.address]
		local out = {
			m.flex({
				gap = 1,
				white_space = "nowrap",
				style = function()
					return on() and hl("Sel") or nil
				end,
				m.inline(function()
					return on() and "▎" or " "
				end, function()
					return on() and hl("SelBar") or nil
				end),
				m.inline(expanded and "▾" or "▸", hl("Muted")),
				m.inline(g.sign, hl("b" .. g.color)),
				T.nowrap(m, res.address, function()
					return on() and hl("btext") or hl("text")
				end),
				res.reason and m.inline(res.reason:lower():gsub("_", " "), hl("Dim")) or nil,
				m.inline(#res.attrs .. " attr" .. (#res.attrs == 1 and "" or "s"), hl("Muted")),
				m.inline(res.provider, hl("Dim")),
			}),
		}
		if expanded then
			if #res.attrs == 0 then
				out[#out + 1] = m.block({ padding_left = 6, m.inline("no attribute changes", hl("Dim")) })
			end
			for _, a in ipairs(res.attrs) do
				out[#out + 1] = m.flex({
					gap = 1,
					white_space = "nowrap",
					padding_left = 6,
					m.inline(("%-22s"):format(a.key), hl(a.forces and "bpeach" or "sapphire")),
					m.block({
						grow = 1,
						basis = 0,
						min_width = 0,
						white_space = "nowrap",
						overflow_x = "hidden",
						text_overflow = "…",
						g.id ~= "create" and m.inline(a.before, hl("red")) or nil,
						g.id ~= "create" and g.id ~= "delete" and m.inline(" → ", hl("Muted")) or nil,
						g.id ~= "delete" and m.inline(a.after, hl("green")) or nil,
					}),
					a.forces and m.inline("forces replacement", hl("peach")) or nil,
				})
			end
		end
		return out
	end

	local function Changes()
		return T.card(m, "Changes", ic(0xf1b3), "blue", {
			function()
				if err() then
					return m.block({ m.inline("✗ ", hl("red")), m.inline(err(), hl("Muted")) })
				end
				local r = result()
				if not r then
					local p = progress()
					return m.block({
						m.block({
							m.loader({ name = "dots", style = hl("blue") }),
							m.inline(" " .. (p.phase ~= "" and p.phase or "starting") .. " ", hl("text")),
							m.inline(p.refreshed .. "/" .. math.max(p.started, p.refreshed), hl("Muted")),
						}),
						p.last and m.block({ padding_left = 2, m.inline(p.last, hl("Dim")) }) or nil,
						m.progress({
							value = p.started > 0 and p.refreshed / p.started or nil,
							width = 30,
							margin_top = 1,
							style = hl("blue"),
							track = hl("Track"),
						}),
					})
				end
				local list = rows()
				if #list == 0 then
					return m.flex({
						direction = "column",
						align = "center",
						justify = "center",
						height = body_h() - 3,
						m.block({ ic(0xf05e0), style = hl("bgreen") }),
						m.block({ "No changes", style = hl("btext"), margin_top = 1 }),
						m.block({
							r.noop .. " resources match the configuration",
							style = hl("Muted"),
						}),
					})
				end
				local avail = body_h() - 3
				local first = 1
				local used = 0
				for i = sel(), 1, -1 do
					used = used + line_count(list[i])
					if used > avail then
						break
					end
					first = i
				end
				local out, h = {}, 0
				for i = first, #list do
					local row = list[i]
					local n = line_count(row)
					if h + n > avail then
						break
					end
					h = h + n
					if row.kind == "group" then
						out[#out + 1] = m.flex({
							gap = 1,
							margin_top = 0,
							white_space = "nowrap",
							m.inline(
								" " .. row.group.sign .. " " .. row.group.label .. " ",
								hl("bg" .. row.group.color)
							),
							m.inline(tostring(row.count), hl("b" .. row.group.color)),
						})
					else
						vim.list_extend(out, ResRow(i, row))
					end
				end
				return out
			end,
		}, {
			grow = 3,
			basis = 0,
			height = body_h,
			badge = m.inline(function()
				local t, noop = totals()
				return {
					m.inline("+" .. t.create .. " ", hl("green")),
					m.inline("~" .. t.update .. " ", hl("yellow")),
					m.inline("±" .. t.replace .. " ", hl("peach")),
					m.inline("-" .. t.delete .. " ", hl("red")),
					m.inline("· " .. noop, hl("Muted")),
				}
			end),
		})
	end

	local function Side()
		return T.card(m, "Plan", ic(0xf0645), "mauve", {
			function()
				local t, noop = totals()
				local out = {}
				for _, g in ipairs(GROUPS) do
					out[#out + 1] = m.flex({
						gap = 1,
						white_space = "nowrap",
						m.inline(g.sign, hl("b" .. g.color)),
						m.inline(("%-8s"):format(g.label), hl("text")),
						m.inline(tostring(t[g.id]), t[g.id] > 0 and hl("b" .. g.color) or hl("Dim")),
					})
				end
				out[#out + 1] = m.flex({
					gap = 1,
					m.inline("·", hl("Muted")),
					m.inline(("%-8s"):format("No-op"), hl("Muted")),
					m.inline(tostring(noop), hl("Muted")),
				})
				local r = result()
				if r and #r.outputs > 0 then
					out[#out + 1] = m.block({ margin_top = 1, m.inline(ic(0xf0ec) .. " Outputs", hl("Muted")) })
					for _, o in ipairs(r.outputs) do
						out[#out + 1] = m.flex({
							gap = 1,
							padding_left = 2,
							white_space = "nowrap",
							m.inline(o.kind, hl("yellow")),
							T.nowrap(m, o.name, hl("text")),
						})
					end
				end
				local d = diags()
				if #d > 0 then
					out[#out + 1] = m.block({
						margin_top = 1,
						m.inline(ic(0xf071) .. " Diagnostics ", hl("Muted")),
						m.inline(tostring(#d), hl("red")),
					})
					for _, x in ipairs(d) do
						out[#out + 1] = m.block({
							padding_left = 2,
							m.inline(
								x.severity == "error" and "✗ " or "! ",
								hl(x.severity == "error" and "red" or "yellow")
							),
							m.inline(x.address and (x.address .. ": ") or "", hl("sapphire")),
							m.inline(x.summary, hl("subtext")),
						})
					end
				end
				if r and r.errored then
					out[#out + 1] = m.block({
						margin_top = 1,
						m.inline(" PARTIAL ", hl("bgred")),
						m.inline(" errors stopped part of the plan", hl("Muted")),
					})
				end
				return out
			end,
		}, { width = 46, min_width = 0, height = body_h })
	end

	view:render(m.block({
		position = "relative",
		overflow_x = "clip",
		height = function()
			return view:rows()
		end,
		T.TopBar(
			m,
			ic(0xf1b3),
			"OpenTofu plan",
			"blue",
			m.inline(function()
				local s = summary()
				return s
						and ("  %d to add, %d to change, %d to destroy"):format(
							s.add or 0,
							s.change or 0,
							s.remove or 0
						)
					or "  infra/opentofu · read-only"
			end, hl("Muted")),
			m.inline(function()
				if running() then
					return { m.loader({ name = "dots", style = hl("yellow") }), m.inline(" planning", hl("yellow")) }
				end
				return m.inline(" read-only ", hl("KeyDim"))
			end)
		),
		m.block({
			padding = { 0, 1 },
			function()
				if view:columns() < 110 then
					return Changes()
				end
				return m.flex({ gap = 1, Changes(), Side() })
			end,
		}),
		m.block({
			position = "absolute",
			bottom = 0,
			left = 0,
			right = 0,
			T.Hints(m, {
				{ "⏎", "expand" },
				{ "E/C", "all" },
				{ "]g", "next group" },
				{ "y", "yank address" },
				{ "x", "cancel" },
				{ "R", "re-plan" },
			}),
		}),
		toast.view(),
	}))

	if opts.file then
		load_file(opts.file)
	else
		run()
	end

	local function move(d)
		local s = selectable()
		if #s == 0 then
			return
		end
		local pos = 1
		for k, i in ipairs(s) do
			if i == sel() then
				pos = k
			end
		end
		sel(s[math.max(1, math.min(#s, pos + d))])
	end

	local function row()
		local r = rows()[sel()]
		return r and r.kind == "res" and r.res
	end

	local function toggle()
		local res = row()
		if res then
			local o = vim.deepcopy(open())
			o[res.address] = not o[res.address] or nil
			open(o)
		end
	end

	local function all(value)
		local o = {}
		if value then
			for _, r in ipairs(rows()) do
				if r.kind == "res" then
					o[r.res.address] = true
				end
			end
		end
		open(o)
	end

	local function next_group(dir)
		local list = rows()
		local i = sel() + dir
		local cur = list[sel()] and list[sel()].group
		while list[i] do
			if list[i].kind == "res" and list[i].group ~= cur then
				local g = list[i].group
				while dir < 0 and list[i - 1] and list[i - 1].kind == "res" and list[i - 1].group == g do
					i = i - 1
				end
				return sel(i)
			end
			i = i + dir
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
	map("<C-d>", function()
		move(10)
	end)
	map("<C-u>", function()
		move(-10)
	end)
	map("<CR>", toggle)
	map("<Space>", toggle)
	map("l", toggle)
	map("E", function()
		all(true)
	end)
	map("C", function()
		all(false)
	end)
	map("]g", function()
		next_group(1)
	end)
	map("[g", function()
		next_group(-1)
	end)
	map("y", function()
		local res = row()
		if res then
			vim.fn.setreg("+", res.address)
			toast.show("✓  Copied " .. res.address, "green")
		end
	end)
	map("x", function()
		if handle then
			handle:kill(15)
			toast.show("Plan cancelled", "yellow")
		end
	end)
	map("R", function()
		result(nil)
		run()
	end)
	map("q", function()
		win:close()
	end)
	win:on("WinClosed", function()
		toast.close()
		if handle then
			pcall(handle.kill, handle, 15)
		end
		cleanup_tmp()
		current = nil
	end, { win = true })
	return view
end

return M
