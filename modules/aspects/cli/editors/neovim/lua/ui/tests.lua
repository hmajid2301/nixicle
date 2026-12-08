local m = require("mochi")
local T = require("ui.theme")

local ic = T.ic
local hl = T.hl

local M = {}

local STATUS = {
	failed = { "✗", "red", 0 },
	running = { "●", "yellow", 1 },
	passed = { "✓", "green", 2 },
	skipped = { "⊘", "overlay", 3 },
	pending = { "○", "Dim", 4 },
}

local function ensure_neotest()
	local ok, neotest = pcall(require, "neotest")
	if ok and neotest.state then
		return neotest
	end
	pcall(function()
		require("lze").trigger_load("neotest")
	end)
	ok, neotest = pcall(require, "neotest")
	return ok and neotest or nil
end

local function collect(neotest)
	local out = { files = {} }
	for _, adapter in ipairs(neotest.state.adapter_ids() or {}) do
		local tree = neotest.state.positions(adapter)
		if tree then
			for _, node in tree:iter_nodes() do
				local pos = node:data()
				if pos.type == "file" then
					local file = { path = pos.path, name = pos.name, tests = {}, adapter = adapter }
					for _, child in node:iter_nodes() do
						local cp = child:data()
						local depth, parent = 0, child
						while parent and parent:data().type == "test" do
							depth = depth + 1
							parent = parent:parent()
						end
						if cp.type == "test" then
							file.tests[#file.tests + 1] = {
								id = cp.id,
								name = cp.name,
								path = cp.path,
								range = cp.range,
								depth = depth,
							}
						end
					end
					if #file.tests > 0 then
						out.files[#out.files + 1] = file
					end
				end
			end
		end
	end
	return out
end

local current

function M.open()
	if current and current.win:valid() then
		return
	end
	local neotest = ensure_neotest()
	if not neotest then
		vim.notify("neotest is not available", vim.log.levels.WARN)
		return
	end
	T.setup()
	local view, win = T.screen({ press_key = false })
	vim.bo[win.buf].filetype = "nixtests"
	current = { win = win }

	local C = require("ui.tests_consumer")
	local data = m.signal(collect(neotest))
	local results = m.signal(C.results)
	local running = m.signal(C.running)
	local sel = m.signal(1)
	local only_failed = m.signal(false)
	local toast = T.toast(m)
	local started_at = m.signal(C.started)

	local function rows()
		local out = {}
		local res, run = results(), running()
		for _, f in ipairs(data().files) do
			local fails, passes, runs = 0, 0, 0
			for _, t in ipairs(f.tests) do
				local r = res[t.id]
				local st = run[t.id] and "running" or (r and r.status) or "pending"
				t.status = st
				fails = fails + (st == "failed" and 1 or 0)
				passes = passes + (st == "passed" and 1 or 0)
				runs = runs + (st == "running" and 1 or 0)
			end
			if not only_failed() or fails > 0 then
				out[#out + 1] = { kind = "file", file = f, fails = fails, passes = passes, runs = runs }
				for _, t in ipairs(f.tests) do
					if not only_failed() or t.status == "failed" then
						out[#out + 1] = { kind = "test", test = t, file = f }
					end
				end
			end
		end
		return out
	end

	local visible_rows = m.memo(rows)

	local function selected()
		return visible_rows()[sel()]
	end

	local function totals()
		local c = { total = 0, passed = 0, failed = 0, skipped = 0, running = 0, pending = 0 }
		for _, r in ipairs(visible_rows()) do
			if r.kind == "test" then
				c.total = c.total + 1
				c[r.test.status] = (c[r.test.status] or 0) + 1
			end
		end
		return c
	end

	local function body_h()
		return math.max(6, view:rows() - 6)
	end

	local function TestList()
		return T.card(m, "Tests", ic(0xf0668), "green", {
			function()
				local list = visible_rows()
				if #list == 0 then
					return m.block({
						padding = { 1, 0 },
						m.block(ic(0xf0668) .. "  No tests discovered", hl("Muted")),
						m.block("Open a test file or press a to run the suite", hl("Dim")),
					})
				end
				local avail = body_h() - 2
				local first = math.max(1, math.min(sel() - math.floor(avail / 2), #list - avail + 1))
				local out = {}
				for i = first, math.min(#list, first + avail - 1) do
					local r = list[i]
					local function on()
						return sel() == i
					end
					if r.kind == "file" then
						out[#out + 1] = m.flex({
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
							m.inline(ic(0xf0219), hl("blue")),
							T.nowrap(m, vim.fn.fnamemodify(r.file.path, ":."), hl("btext")),
							r.runs > 0 and m.loader({ name = "dots", style = hl("yellow") }) or nil,
							m.inline("✓" .. r.passes, hl("green")),
							m.inline("✗" .. r.fails, r.fails > 0 and hl("red") or hl("Dim")),
						})
					else
						local t = r.test
						local st = STATUS[t.status] or STATUS.pending
						out[#out + 1] = m.flex({
							gap = 1,
							white_space = "nowrap",
							padding_left = 2 * math.min(t.depth, 3),
							style = function()
								return on() and hl("Sel") or nil
							end,
							m.inline(function()
								return on() and "▎" or " "
							end, function()
								return on() and hl("SelBar") or nil
							end),
							t.status == "running" and m.loader({ name = "dots", style = hl("yellow") })
								or m.inline(st[1], hl(st[2])),
							T.nowrap(m, t.name, t.status == "failed" and hl("red") or hl("text")),
						})
					end
				end
				return out
			end,
		}, {
			grow = 2,
			basis = 0,
			height = body_h,
			badge = m.inline(function()
				return only_failed() and m.inline(" failed only ", hl("bgred")) or m.inline("all", hl("Muted"))
			end),
		})
	end

	local function Output()
		return T.card(
			m,
			function()
				local r = selected()
				return r and (r.kind == "test" and r.test.name or vim.fn.fnamemodify(r.file.path, ":t")) or "Output"
			end,
			ic(0xf18d),
			"peach",
			{
				function()
					local r = selected()
					if not r or r.kind ~= "test" then
						return m.block("Select a test to see its output", hl("Muted"))
					end
					local res = results()[r.test.id]
					if not res then
						return m.block("Not run yet. r runs it.", hl("Muted"))
					end
					local lines = {}
					for _, e in ipairs(res.errors or {}) do
						lines[#lines + 1] = {
							text = (e.line and ("line " .. (e.line + 1) .. ": ") or "") .. (e.message or ""),
							err = true,
						}
					end
					local text = res.short
					if not text and res.output and vim.uv.fs_stat(res.output) then
						local fd = io.open(res.output)
						if fd then
							text = fd:read("*a")
							fd:close()
						end
					end
					for line in (text or ""):gsub("\27%[[%d;]*m", ""):gmatch("[^\n]+") do
						lines[#lines + 1] = { text = line }
					end
					local h = body_h() - 3
					local out = {}
					for k = math.max(1, #lines - h + 1), #lines do
						local l = lines[k]
						local bad = l.err or l.text:match("FAIL") or l.text:match("Error") or l.text:match("expected")
						out[#out + 1] = m.block({
							white_space = "nowrap",
							overflow_x = "hidden",
							text_overflow = "…",
							m.inline(
								l.text,
								bad and hl("red") or l.text:match("PASS") and hl("green") or hl("subtext")
							),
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
					local r = selected()
					local st = r and r.kind == "test" and STATUS[r.test.status]
					return st
							and m.inline(
								" " .. st[1] .. " " .. r.test.status .. " ",
								hl("bg" .. (st[2] == "Dim" and "overlay" or st[2]))
							)
						or m.inline("")
				end),
			}
		)
	end

	local function Summary()
		return m.flex({
			gap = 3,
			padding = { 0, 2 },
			white_space = "nowrap",
			function()
				local c = totals()
				local ratio = c.total > 0 and c.passed / c.total or 0
				return {
					m.inline({
						m.inline("✓ ", hl("green")),
						m.inline(tostring(c.passed), hl("bgreen")),
						m.inline(" passed", hl("Muted")),
					}),
					m.inline({
						m.inline("✗ ", hl("red")),
						m.inline(tostring(c.failed), hl("bred")),
						m.inline(" failed", hl("Muted")),
					}),
					m.inline({
						m.inline("⊘ ", hl("overlay")),
						m.inline(tostring(c.skipped), hl("btext")),
						m.inline(" skipped", hl("Muted")),
					}),
					c.running > 0 and m.inline({
						m.loader({ name = "dots", style = hl("yellow") }),
						m.inline(" " .. c.running .. " running", hl("yellow")),
					}) or m.inline(""),
					m.block({
						grow = 1,
						basis = 0,
						style = hl("Track"),
						m.progress({
							value = math.max(ratio, 0.001),
							width = "full",
							style = c.failed > 0 and hl("red") or hl("green"),
							track = hl("Track"),
						}),
					}),
					m.inline(("%d tests"):format(c.total), hl("Muted")),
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
			ic(0xf0668),
			"Tests",
			"green",
			m.inline({
				m.inline("  " .. vim.fn.fnamemodify(vim.fn.getcwd(), ":~"), hl("btext")),
				m.inline(function()
					local s = started_at()
					return s and ("  ran " .. os.date("%H:%M:%S", s)) or ""
				end, hl("Muted")),
			}),
			m.inline(function()
				return table.concat(neotest.state.adapter_ids() or {}, " "):gsub(":[^ ]*", "")
			end, hl("Muted"))
		),
		m.block({ margin_top = 1, Summary() }),
		m.block({
			margin_top = 1,
			padding = { 0, 1 },
			function()
				if view:columns() < 110 then
					return TestList()
				end
				return m.flex({ gap = 1, TestList(), Output() })
			end,
		}),
		m.block({
			position = "absolute",
			bottom = 0,
			left = 0,
			right = 0,
			T.Hints(m, {
				{ "r", "run" },
				{ "a", "run all" },
				{ "l", "run last" },
				{ "d", "debug" },
				{ "x", "failed only" },
				{ "⏎", "jump" },
				{ "o", "output" },
				{ "S", "stop" },
			}),
		}),
		toast.view(),
	}))

	local sub_key = "board" .. tostring(win.buf)
	local function sync()
		data(collect(neotest))
		results(vim.deepcopy(C.results))
		running(vim.deepcopy(C.running))
		started_at(C.started)
	end
	C.subscribe(sub_key, sync)
	sync()
	local stop = T.every(2000, function()
		data(collect(neotest))
	end)

	local function move(d)
		local n = #visible_rows()
		if n > 0 then
			sel(math.max(1, math.min(n, sel() + d)))
		end
	end

	local function target()
		local r = selected()
		if not r then
			return nil
		end
		return r.kind == "test" and r.test.id or r.file.path
	end

	local function run(args)
		local ok, e = pcall(neotest.run.run, args)
		if not ok then
			toast.show("✗  " .. tostring(e):gsub("\n.*", ""), "red")
		end
	end

	local function jump()
		local r = selected()
		if not r then
			return
		end
		local path = r.kind == "test" and r.test.path or r.file.path
		local line = r.kind == "test" and r.test.range and r.test.range[1] + 1 or 1
		win:close()
		vim.cmd.edit(vim.fn.fnameescape(path))
		pcall(vim.api.nvim_win_set_cursor, 0, { line, 0 })
		vim.cmd("normal! zz")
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
	map("]f", function()
		local list = visible_rows()
		for i = sel() + 1, #list do
			if list[i].kind == "test" and list[i].test.status == "failed" then
				return sel(i)
			end
		end
	end)
	map("r", function()
		local t = target()
		if t then
			run(t)
		end
	end)
	map("a", function()
		run(vim.fn.getcwd())
	end)
	map("l", function()
		neotest.run.run_last()
	end)
	map("d", function()
		local t = target()
		if t then
			win:close()
			neotest.run.run({ t, strategy = "dap" })
		end
	end)
	map("S", function()
		neotest.run.stop()
		toast.show("Stopped", "yellow")
	end)
	map("x", function()
		only_failed(not only_failed())
		sel(1)
	end)
	map("<CR>", jump)
	map("o", function()
		local t = target()
		if t then
			win:close()
			neotest.output.open({ position_id = t, enter = true })
		end
	end)
	map("R", sync)
	map("q", function()
		win:close()
	end)
	win:on("WinClosed", function()
		stop()
		C.unsubscribe(sub_key)
		toast.close()
		current = nil
	end, { win = true })
	return view
end

return M
