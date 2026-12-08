local m = require("mochi")
local T = require("ui.theme")

local ic = T.ic
local hl = T.hl

local M = {}

local REPO = vim.uv.os_homedir() .. "/nixicle"

local GROUPS = {
	{ id = "changed", label = "Changed", icon = "~", color = "yellow" },
	{ id = "added", label = "Added", icon = "+", color = "green" },
	{ id = "removed", label = "Removed", icon = "-", color = "red" },
	{ id = "size", label = "Size only", icon = "·", color = "overlay" },
}

local function strip(s)
	return ((s or ""):gsub("\27%[[%d;?]*[A-Za-z]", ""))
end

local function drv_name(text)
	local path = text:match("'(/nix/store/[^']+)'") or text
	return (path:gsub("^/nix/store/[%w]+%-", ""):gsub("%.drv$", ""))
end

function M.parse_diff(text)
	local out = { changed = {}, added = {}, removed = {}, size = {} }
	for _, raw in ipairs(vim.split(strip(text), "\n", { trimempty = true })) do
		local name, rest = raw:match("^(.-): (.*)$")
		if name then
			local size = rest:match(", ([%-+]?[%d.]+ %a+)$")
			local versions = size and rest:sub(1, #rest - #size - 2) or rest
			if not size and versions:match("^[%-+]?[%d.]+ %a+$") then
				size, versions = versions, ""
			end
			local from, to = versions:match("^(.-) → (.*)$")
			from, to = from and from:match("^[^,]+"), to and to:match("^[^,]+")
			local entry = { name = name, from = from, to = to, size = size or "" }
			if not from then
				out.size[#out.size + 1] = entry
			elseif from == "∅" then
				out.added[#out.added + 1] = entry
			elseif to == "∅" then
				out.removed[#out.removed + 1] = entry
			else
				out.changed[#out.changed + 1] = entry
			end
		end
	end
	return out
end

local current

function M.open(opts)
	opts = opts or {}
	if current and current.win:valid() then
		return
	end
	T.setup()
	local view, win = T.screen({ press_key = false })
	vim.bo[win.buf].filetype = "nixrebuild"
	current = { win = win }

	local host = opts.host or vim.fn.hostname()
	local phase = m.signal("idle")
	local progress = m.signal({ done = 0, expected = 0, running = 0, failed = 0, dl_done = 0, dl_expected = 0 })
	local building = m.signal({})
	local log = m.signal({})
	local errors = m.signal({})
	local started = m.signal(nil)
	local elapsed = m.signal(0)
	local result = m.signal(nil)
	local diff = m.signal(nil)
	local diff_label = m.signal("")
	local gens = m.signal(nil)
	local running_gen = m.signal(nil)
	local gsel = m.signal(1)
	local scroll = m.signal(0)
	local show_size = m.signal(false)
	local toast = T.toast(m)
	local handles = {}
	local build_handle
	local tmpdir

	local function track(h)
		if h then
			handles[#handles + 1] = h
		end
	end

	local function cleanup_tmp()
		if tmpdir then
			vim.fn.delete(tmpdir, "rf")
			tmpdir = nil
		end
	end

	local function load_gens()
		track(T.job({ "nh", "os", "info", "--json" }, function(stdout, res)
			local data = T.decode(stdout)
			if not data then
				gens({})
				return toast.show("✗  " .. vim.trim(res.stderr or "nh os info failed"):gsub("\n.*", ""), "red")
			end
			local list = data.generations or {}
			table.sort(list, function(a, b)
				return a.number > b.number
			end)
			running_gen(data.runningGeneration)
			gens(list)
			gsel(math.max(1, math.min(gsel(), #list)))
		end))
	end

	local function run_diff(from, to, label)
		diff(nil)
		scroll(0)
		diff_label(label)
		phase(phase() == "building" and "building" or "diffing")
		track(T.job({ "nix", "store", "diff-closures", from, to }, function(stdout, res)
			if phase() == "diffing" then
				phase(result() and "built" or "idle")
			end
			if not stdout then
				return toast.show("✗  " .. vim.trim(res.stderr or "diff failed"):gsub("\n.*", ""), "red")
			end
			diff(M.parse_diff(stdout))
		end))
	end

	local acts = {}

	local function on_event(ev)
		if ev.action == "start" then
			if ev.type == 104 then
				acts.builds = ev.id
			elseif ev.type == 103 then
				acts.copies = ev.id
			elseif ev.type == 105 then
				local b = vim.deepcopy(building())
				b[ev.id] = drv_name(ev.text or "")
				building(b)
			end
		elseif ev.action == "stop" then
			if building()[ev.id] then
				local b = vim.deepcopy(building())
				b[ev.id] = nil
				building(b)
			end
		elseif ev.action == "result" then
			local f = ev.fields or {}
			if ev.type == 105 then
				local p = vim.deepcopy(progress())
				if ev.id == acts.builds then
					p.done, p.expected, p.running, p.failed = f[1] or 0, f[2] or 0, f[3] or 0, f[4] or 0
				elseif ev.id == acts.copies then
					p.dl_done, p.dl_expected = f[1] or 0, f[2] or 0
				end
				progress(p)
			elseif ev.type == 101 and f[1] then
				local l = vim.list_slice(log(), math.max(1, #log() - 199))
				l[#l + 1] = strip(f[1])
				log(l)
			end
		elseif ev.action == "msg" and (ev.level or 9) <= 0 then
			local e = vim.deepcopy(errors())
			e[#e + 1] = strip(ev.msg or "")
			errors(e)
		end
	end

	local function build()
		if build_handle then
			return toast.show("Already building", "yellow")
		end
		cleanup_tmp()
		tmpdir = vim.fn.tempname()
		vim.fn.mkdir(tmpdir, "p", "0700")
		local out = tmpdir .. "/result"
		phase("building")
		acts = {}
		progress({ done = 0, expected = 0, running = 0, failed = 0, dl_done = 0, dl_expected = 0 })
		building({})
		log({})
		errors({})
		result(nil)
		diff(nil)
		started(vim.uv.now())
		elapsed(0)
		local buf = ""
		local ok, h = pcall(vim.system, {
			"nix",
			"build",
			("%s#nixosConfigurations.%s.config.system.build.toplevel"):format(REPO, host),
			"--log-format",
			"internal-json",
			"-v",
			"--out-link",
			out,
			"--print-out-paths",
		}, {
			text = true,
			stderr = function(_, data)
				if not data then
					return
				end
				buf = buf .. data
				local events = {}
				while true do
					local nl = buf:find("\n", 1, true)
					if not nl then
						break
					end
					local line = buf:sub(1, nl - 1)
					buf = buf:sub(nl + 1)
					local ev = line:sub(1, 5) == "@nix " and T.decode(line:sub(6))
					if ev then
						events[#events + 1] = ev
					end
				end
				if #events > 0 then
					vim.schedule(function()
						for _, ev in ipairs(events) do
							on_event(ev)
						end
					end)
				end
			end,
		}, function(res)
			vim.schedule(function()
				build_handle = nil
				if not win:valid() then
					return cleanup_tmp()
				end
				elapsed((vim.uv.now() - (started() or vim.uv.now())) / 1000)
				local path = vim.trim(res.stdout or "")
				if res.code ~= 0 or path == "" then
					phase("failed")
					if #errors() == 0 then
						errors({ "nix build exited " .. res.code })
					end
					return
				end
				result(path)
				phase("built")
				if host == vim.fn.hostname() then
					run_diff("/run/current-system", path, "running → new build")
				end
			end)
		end)
		if not ok then
			phase("failed")
			errors({ tostring(h) })
			return
		end
		build_handle = h
	end

	local function body_h()
		return math.max(8, view:rows() - 4)
	end

	local function Bar(done, total, width, color)
		local filled = total > 0 and math.floor(width * done / total + 0.5) or 0
		return m.inline({
			m.inline(string.rep("━", filled), hl(color)),
			m.inline(string.rep("━", width - filled), hl("Dim")),
		})
	end

	local function BuildCard()
		return T.card(m, "Build " .. host, ic(0xf313), "blue", {
			function()
				local p = progress()
				local ph = phase()
				local out = {}
				if ph == "idle" and not result() then
					out[#out + 1] = m.block({
						margin_top = 1,
						m.inline(" B ", hl("Key")),
						m.inline(" build " .. host .. " without activating it", hl("Muted")),
					})
					return out
				end
				local status = ({
					building = { "building", "yellow" },
					built = { "built", "green" },
					diffing = { "built", "green" },
					failed = { "failed", "red" },
				})[ph] or { ph, "Muted" }
				out[#out + 1] = m.flex({
					gap = 2,
					white_space = "nowrap",
					ph == "building" and m.loader({ name = "dots", style = hl("yellow") }) or nil,
					m.inline(" " .. status[1]:upper() .. " ", hl("bg" .. status[2])),
					m.inline(function()
						return elapsed() > 0 and ("%.0fs"):format(elapsed()) or ""
					end, hl("Muted")),
				})
				out[#out + 1] = m.flex({
					gap = 1,
					white_space = "nowrap",
					m.inline(("builds %3d/%-3d "):format(p.done, p.expected), hl("text")),
					Bar(p.done, p.expected, 24, "blue"),
					p.failed > 0 and m.inline(" " .. p.failed .. " failed", hl("red")) or nil,
				})
				out[#out + 1] = m.flex({
					gap = 1,
					white_space = "nowrap",
					m.inline(("fetch  %3d/%-3d "):format(p.dl_done, p.dl_expected), hl("text")),
					Bar(p.dl_done, p.dl_expected, 24, "teal"),
				})
				for _, name in pairs(building()) do
					out[#out + 1] = m.flex({
						gap = 1,
						white_space = "nowrap",
						m.inline("  ⚙", hl("yellow")),
						T.nowrap(m, name, hl("subtext")),
					})
				end
				if result() then
					out[#out + 1] = T.nowrap(m, "→ " .. result(), hl("green"))
				end
				local e = errors()
				local l = log()
				local lines = #e > 0 and e or l
				local room = math.max(2, 14 - #out)
				local tail = {}
				for _, chunk in ipairs(lines) do
					for _, x in ipairs(vim.split(chunk, "\n", { trimempty = true })) do
						tail[#tail + 1] = x
					end
				end
				for i = math.max(1, #tail - room + 1), #tail do
					out[#out + 1] = m.block({
						white_space = "nowrap",
						overflow_x = "hidden",
						style = hl("Card"),
						m.inline(tail[i], hl(#e > 0 and "red" or "subtext")),
					})
				end
				return out
			end,
		}, { height = 16 })
	end

	local function GenCard()
		return T.card(m, "Generations", ic(0xf1da), "mauve", {
			function()
				local list = gens()
				if not list then
					return m.block({
						m.loader({ name = "dots", style = hl("mauve") }),
						m.inline(" nh os info", hl("Muted")),
					})
				end
				local avail = math.max(1, body_h() - 16 - 3)
				local first = math.max(1, math.min(gsel() - math.floor(avail / 2), #list - avail + 1))
				local out = {}
				for i = first, math.min(#list, first + avail - 1) do
					local g = list[i]
					local on = gsel() == i
					out[#out + 1] = m.flex({
						gap = 1,
						white_space = "nowrap",
						style = on and hl("Sel") or nil,
						m.inline(on and "▎" or " ", on and hl("SelBar") or nil),
						m.inline(("%4d"):format(g.number), hl(g.running and "bgreen" or "btext")),
						m.inline(
							g.running and "●" or g.bootDefault and "◆" or " ",
							hl(g.running and "green" or "peach")
						),
						T.nowrap(m, g.nixosVersion or "", hl("text")),
						m.inline(g.kernelVersion or "", hl("sapphire")),
						m.inline(("%4s"):format(T.ago(g.date)), hl("Muted")),
					})
				end
				return out
			end,
		}, { grow = 1, basis = 0 })
	end

	local function rows_of(d)
		local out = {}
		for _, g in ipairs(GROUPS) do
			local list = d[g.id]
			if #list > 0 and (g.id ~= "size" or show_size()) then
				out[#out + 1] = { group = g, count = #list }
				for _, e in ipairs(list) do
					out[#out + 1] = { group = g, entry = e }
				end
			end
		end
		return out
	end

	local function DiffCard()
		return T.card(
			m,
			function()
				return "Package diff · " .. diff_label()
			end,
			ic(0xf0b84),
			"peach",
			{
				function()
					local d = diff()
					if not d then
						if phase() == "diffing" or (phase() == "built" and diff_label() ~= "") then
							return m.block({
								m.loader({ name = "dots", style = hl("peach") }),
								m.inline(" nix store diff-closures", hl("Muted")),
							})
						end
						return m.block({
							margin_top = 1,
							m.inline(
								"Build to compare it with the running system, or ⏎ on a generation",
								hl("Muted")
							),
						})
					end
					local rows = rows_of(d)
					if #rows == 0 then
						return m.block({ margin_top = 1, m.inline("✓ No package changes", hl("green")) })
					end
					local avail = body_h() - 3
					local top = math.max(0, math.min(scroll(), #rows - avail))
					local out = {}
					for i = top + 1, math.min(#rows, top + avail) do
						local r = rows[i]
						if not r.entry then
							out[#out + 1] = m.flex({
								gap = 1,
								white_space = "nowrap",
								m.inline(r.group.label, hl("b" .. r.group.color)),
								m.inline(tostring(r.count), hl("Muted")),
							})
						else
							local e = r.entry
							out[#out + 1] = m.flex({
								gap = 1,
								white_space = "nowrap",
								m.inline(" " .. r.group.icon, hl(r.group.color)),
								T.nowrap(m, e.name, hl("text"), { grow = 2 }),
								r.group.id == "changed"
										and T.nowrap(m, e.from .. " → " .. e.to, hl("subtext"), { grow = 3 })
									or r.group.id == "added" and T.nowrap(m, e.to, hl("green"), { grow = 3 })
									or r.group.id == "removed" and T.nowrap(m, e.from, hl("red"), { grow = 3 })
									or m.block({ grow = 3 }),
								m.inline(("%12s"):format(e.size), hl(e.size:match("^%-") and "green" or "Muted")),
							})
						end
					end
					return out
				end,
			},
			{
				grow = 3,
				basis = 0,
				height = body_h,
				badge = m.inline(function()
					local d = diff()
					if not d then
						return ""
					end
					return {
						m.inline("~" .. #d.changed .. " ", hl("yellow")),
						m.inline("+" .. #d.added .. " ", hl("green")),
						m.inline("-" .. #d.removed .. " ", hl("red")),
						m.inline("·" .. #d.size, hl("Muted")),
					}
				end),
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
			ic(0xf313),
			"REBUILD",
			"blue",
			m.inline(function()
				return "  " .. host .. " · running gen " .. (running_gen() or "?")
			end, hl("Muted"))
		),
		m.block({
			padding = { 0, 1 },
			m.flex({
				gap = 1,
				m.flex({
					direction = "column",
					grow = 2,
					basis = 0,
					min_width = 0,
					height = body_h,
					BuildCard(),
					GenCard(),
				}),
				DiffCard(),
			}),
		}),
		m.block({
			position = "absolute",
			bottom = 0,
			left = 0,
			right = 0,
			T.Hints(m, {
				{ "B", "build" },
				{ "S", "switch" },
				{ "O", "boot" },
				{ "j/k", "generation" },
				{ "⏎", "diff gen" },
				{ "r", "rollback" },
				{ "J/K", "scroll" },
				{ "s", "size-only" },
				{ "q", "close" },
			}),
		}),
		toast.view(),
	}))

	load_gens()
	local stop = T.every(1000, function()
		if build_handle then
			elapsed((vim.uv.now() - (started() or vim.uv.now())) / 1000)
		end
	end)

	local function terminal(cmd)
		win:close()
		vim.cmd("botright split | resize 18")
		vim.cmd.terminal(cmd)
		vim.cmd.startinsert()
	end

	local function activate(verb)
		if build_handle then
			return toast.show("Wait for the build to finish", "yellow")
		end
		if host ~= vim.fn.hostname() then
			return toast.show("Activation is for this machine only; use :Deploy", "yellow")
		end
		local d = diff()
		local summary = d and ("~%d +%d -%d"):format(#d.changed, #d.added, #d.removed) or "no diff yet"
		vim.ui.select({ "No", "Yes, nh os " .. verb }, {
			prompt = ("nh os %s %s (%s)?"):format(verb, host, summary),
		}, function(choice)
			if choice and choice:match("^Yes") then
				terminal(("cd %s && nh os %s . -H %s"):format(vim.fn.shellescape(REPO), verb, host))
			end
		end)
	end

	local function gen()
		return (gens() or {})[gsel()]
	end

	local function diff_gen()
		local g = gen()
		if not g then
			return
		end
		if g.running then
			if result() then
				return run_diff("/run/current-system", result(), "running → new build")
			end
			return toast.show("That is the running generation", "yellow")
		end
		local link = ("/nix/var/nix/profiles/system-%d-link"):format(g.number)
		run_diff("/run/current-system", link, ("running %s → gen %d"):format(running_gen() or "?", g.number))
	end

	local function rollback()
		local g = gen()
		if not g or g.running then
			return toast.show("Pick a generation that is not running", "yellow")
		end
		vim.ui.select({ "No", "Yes, switch to generation " .. g.number }, {
			prompt = ("Roll back to %d (%s, %s ago)?"):format(g.number, g.nixosVersion or "", T.ago(g.date)),
		}, function(choice)
			if choice and choice:match("^Yes") then
				terminal(("nh os rollback --to %d"):format(g.number))
			end
		end)
	end

	local function map(lhs, fn)
		win:map("n", lhs, fn, { nowait = true })
	end
	map("B", build)
	map("S", function()
		activate("switch")
	end)
	map("O", function()
		activate("boot")
	end)
	map("j", function()
		gsel(math.min(#(gens() or {}), gsel() + 1))
	end)
	map("k", function()
		gsel(math.max(1, gsel() - 1))
	end)
	map("<CR>", diff_gen)
	map("r", rollback)
	map("J", function()
		scroll(scroll() + 5)
	end)
	map("K", function()
		scroll(math.max(0, scroll() - 5))
	end)
	map("s", function()
		show_size(not show_size())
	end)
	map("x", function()
		if build_handle then
			build_handle:kill(15)
			toast.show("Build cancelled", "yellow")
		end
	end)
	map("R", load_gens)
	map("q", function()
		win:close()
	end)
	win:on("WinClosed", function()
		stop()
		toast.close()
		if build_handle then
			pcall(build_handle.kill, build_handle, 15)
		end
		for _, h in ipairs(handles) do
			pcall(h.kill, h, 15)
		end
		cleanup_tmp()
		current = nil
	end, { win = true })
	return view
end

return M
