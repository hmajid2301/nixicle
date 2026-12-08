local m = require("mochi")
local T = require("ui.theme")

local ic = T.ic
local hl = T.hl

local M = {}

local STATUS = {
	success = { "✓", "green", "passed" },
	failure = { "✗", "red", "failed" },
	cancelled = { "⊘", "overlay", "cancelled" },
	skipped = { "⊘", "overlay", "skipped" },
	running = { "●", "yellow", "running" },
	in_progress = { "●", "yellow", "running" },
	waiting = { "○", "blue", "waiting" },
	queued = { "○", "blue", "queued" },
	blocked = { "○", "blue", "blocked" },
}

local function status_of(s)
	return STATUS[s] or STATUS.waiting
end

local function remote_of(root)
	local res = vim.system({ "git", "-C", root, "remote", "get-url", "origin" }, { text = true }):wait()
	local url = vim.trim(res.stdout or "")
	local owner, repo = url:match("[:/]([^/:]+)/([^/]-)%.git$")
	if not owner then
		owner, repo = url:match("[:/]([^/:]+)/([^/]+)$")
	end
	local forge = (url:match("github%.com") and "github") or "forgejo"
	return forge, owner, repo
end

local function duration(from, to)
	local function t(iso)
		local y, mo, d, h, mi, s = (iso or ""):match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
		return y and os.time({ year = y, month = mo, day = d, hour = h, min = mi, sec = s })
	end
	local a, b = t(from), t(to)
	if not a or not b then
		return ""
	end
	local secs = math.max(0, b - a)
	if secs < 60 then
		return secs .. "s"
	end
	return ("%dm%02ds"):format(math.floor(secs / 60), secs % 60)
end

local function forgejo_runs(owner, repo, done)
	T.forgejo(("/api/v1/repos/%s/%s/actions/tasks?limit=40"):format(owner, repo), function(stdout, err)
		local data = T.decode(stdout)
		if not data then
			return done(nil, err or "bad response")
		end
		local runs, by_run = {}, {}
		for _, t in ipairs(data.workflow_runs or {}) do
			local run = by_run[t.run_number]
			if not run then
				run = {
					id = t.run_number,
					title = t.display_title,
					workflow = t.workflow_id,
					branch = t.head_branch,
					event = t.event,
					started = t.run_started_at or t.created_at,
					updated = t.updated_at,
					url = t.url,
					jobs = {},
				}
				by_run[t.run_number] = run
				runs[#runs + 1] = run
			end
			table.insert(run.jobs, 1, {
				name = t.name,
				status = t.status,
				started = t.run_started_at,
				updated = t.updated_at,
				index = nil,
			})
			if t.updated_at > run.updated then
				run.updated = t.updated_at
			end
			if t.run_started_at and t.run_started_at < run.started then
				run.started = t.run_started_at
			end
		end
		for _, run in ipairs(runs) do
			local worst = "success"
			for i, j in ipairs(run.jobs) do
				j.index = i - 1
				if j.status == "failure" then
					worst = "failure"
				elseif (j.status == "running" or j.status == "waiting") and worst ~= "failure" then
					worst = "running"
				elseif j.status == "cancelled" and worst == "success" then
					worst = "cancelled"
				end
			end
			run.status = worst
		end
		done(runs)
	end)
end

local function github_runs(owner, repo, done)
	T.job({
		"gh",
		"run",
		"list",
		"-R",
		owner .. "/" .. repo,
		"-L",
		"25",
		"--json",
		"databaseId,displayTitle,status,conclusion,workflowName,headBranch,event,createdAt,updatedAt,url,number",
	}, function(stdout, res)
		local list = T.decode(stdout)
		if not list then
			return done(nil, vim.trim(res.stderr or "gh failed"))
		end
		local runs = {}
		for _, r in ipairs(list) do
			runs[#runs + 1] = {
				id = r.databaseId,
				number = r.number,
				title = r.displayTitle,
				workflow = r.workflowName,
				branch = r.headBranch,
				event = r.event,
				started = r.createdAt,
				updated = r.updatedAt,
				url = r.url,
				status = r.status == "completed" and r.conclusion or r.status,
			}
		end
		done(runs)
	end)
end

local function github_jobs(owner, repo, run, done)
	T.job({ "gh", "run", "view", tostring(run.id), "-R", owner .. "/" .. repo, "--json", "jobs" }, function(stdout)
		local data = T.decode(stdout) or {}
		local jobs = {}
		for _, j in ipairs(data.jobs or {}) do
			jobs[#jobs + 1] = {
				id = j.databaseId,
				name = j.name,
				status = j.status == "completed" and j.conclusion or j.status,
				started = j.startedAt,
				updated = j.completedAt ~= "0001-01-01T00:00:00Z" and j.completedAt or nil,
			}
		end
		done(jobs)
	end)
end

local function clean_log(stdout, gh)
	local out = {}
	for line in (stdout or ""):gmatch("[^\r\n]+") do
		if gh then
			line = line:gsub("^[^\t]*\t[^\t]*\t", "")
		end
		line = line:gsub("^\239\187\191", ""):gsub("\27%[[%d;]*m", "")
		local ts, rest = line:match("^%d+%-%d+%-%d+T([%d:]+)%.?%d*Z%s?(.*)$")
		out[#out + 1] = { time = ts or "", text = (rest or line):gsub("\t", "  ") }
	end
	return out
end

local current

function M.open(opts)
	opts = opts or {}
	if current and current.win:valid() then
		return
	end
	local root = vim.trim(vim.fn.system({ "git", "rev-parse", "--show-toplevel" }))
	if vim.v.shell_error ~= 0 then
		root = vim.uv.os_homedir() .. "/nixicle"
	end
	local forge0, owner, repo = remote_of(root)
	T.setup()
	local view, win = T.screen({ press_key = false })
	vim.bo[win.buf].filetype = "nixci"
	current = { win = win }

	local forge = m.signal(opts.forge or forge0)
	local runs = m.signal(nil)
	local err = m.signal(nil)
	local sel = m.signal(1)
	local jobs = m.signal(nil)
	local job_sel = m.signal(1)
	local log = m.signal(nil)
	local focus = m.signal("runs")
	local toast = T.toast(m)
	local handles = {}

	local function track(h)
		if h then
			handles[#handles + 1] = h
		end
		return h
	end

	local function run()
		local list = runs()
		return list and list[sel()]
	end

	local function job()
		local list = jobs()
		return list and list[job_sel()]
	end

	local function load_log()
		local r, j = run(), job()
		log(nil)
		if not (r and j) then
			return
		end
		if forge() == "github" then
			if not j.id then
				return log({})
			end
			track(
				T.job(
					{ "gh", "run", "view", "-R", owner .. "/" .. repo, "--job", tostring(j.id), "--log" },
					function(stdout)
						if job() == j then
							log(clean_log(stdout, true))
						end
					end
				)
			)
		else
			track(
				T.forgejo(
					("/%s/%s/actions/runs/%d/jobs/%d/attempt/1/logs"):format(owner, repo, r.id, j.index),
					function(stdout)
						if job() == j then
							log(clean_log(stdout, false))
						end
					end
				)
			)
		end
	end

	local function load_jobs()
		local r = run()
		jobs(nil)
		job_sel(1)
		log(nil)
		if not r then
			return
		end
		local function pick(list)
			if run() ~= r then
				return
			end
			jobs(list)
			for i, j in ipairs(list) do
				if j.status == "failure" then
					job_sel(i)
					break
				end
			end
			load_log()
		end
		if r.jobs then
			pick(r.jobs)
		else
			track(github_jobs(owner, repo, r, pick))
		end
	end

	local function load()
		runs(nil)
		err(nil)
		local f = forge()
		local cb = function(list, e)
			if forge() ~= f then
				return
			end
			err(e)
			runs(list or {})
			sel(1)
			load_jobs()
		end
		if not owner then
			return cb(nil, "no origin remote in " .. root)
		end
		if f == "github" then
			track(github_runs(owner, repo, cb))
		else
			track(forgejo_runs(owner, repo, cb))
		end
	end

	local function narrow()
		return view:columns() < 110
	end

	local function body_h()
		return math.max(5, view:rows() - 4)
	end

	local function RunRow(i, r)
		local st = status_of(r.status)
		return m.flex({
			gap = 1,
			white_space = "nowrap",
			style = function()
				return sel() == i and (focus() == "runs" and hl("Sel") or hl("Card")) or nil
			end,
			m.inline(function()
				return sel() == i and "▎" or " "
			end, function()
				return sel() == i and hl("SelBar") or nil
			end),
			st[3] == "running" and m.loader({ name = "dots", style = hl("yellow") }) or m.inline(st[1], hl(st[2])),
			m.inline(("#%-4s"):format(r.number or r.id), hl("Muted")),
			m.block({
				grow = 1,
				basis = 0,
				min_width = 0,
				white_space = "nowrap",
				overflow_x = "hidden",
				text_overflow = "…",
				m.inline(r.title or "", hl("text")),
				m.inline("  " .. (r.workflow or ""), hl("Dim")),
			}),
			m.inline(r.branch or "", hl("mauve")),
			m.inline(("%4s"):format(T.ago(r.updated)), hl("Muted")),
		})
	end

	local function Runs()
		return T.card(m, "Runs", ic(0xf0e7), "yellow", {
			function()
				local list = runs()
				if err() then
					return m.block({ m.inline("✗ ", hl("red")), m.inline(err(), hl("Muted")) })
				end
				if not list then
					return m.block({
						m.loader({ name = "dots", style = hl("blue") }),
						m.inline(" loading runs", hl("Muted")),
					})
				end
				if #list == 0 then
					return m.block("No workflow runs yet", hl("Muted"))
				end
				local avail = body_h() - 3
				local first = math.max(1, math.min(sel() - math.floor(avail / 2), #list - avail + 1))
				local out = {}
				for i = first, math.min(#list, first + avail - 1) do
					out[#out + 1] = RunRow(i, list[i])
				end
				return out
			end,
		}, {
			grow = 1,
			basis = 0,
			height = body_h,
			border_style = function()
				return focus() == "runs" and hl("CardFocus") or hl("CardBorder")
			end,
			badge = m.inline(function()
				local list = runs() or {}
				local pass, fail = 0, 0
				for _, r in ipairs(list) do
					pass = pass + (r.status == "success" and 1 or 0)
					fail = fail + (r.status == "failure" and 1 or 0)
				end
				return {
					m.inline("✓ " .. pass .. " ", hl("green")),
					m.inline("✗ " .. fail, hl("red")),
				}
			end),
		})
	end

	local function Detail()
		return T.card(
			m,
			function()
				local r = run()
				return r and ("#" .. (r.number or r.id) .. " · " .. (r.title or "")) or "Run"
			end,
			ic(0xf0ae),
			"blue",
			{
				function()
					local list = jobs()
					if not list then
						return m.block({
							m.loader({ name = "dots", style = hl("blue") }),
							m.inline(" jobs", hl("Muted")),
						})
					end
					local cells = {}
					for i, j in ipairs(list) do
						local st = status_of(j.status)
						local function on()
							return job_sel() == i
						end
						local style = function()
							return on() and (focus() == "jobs" and hl("Sel") or hl("Card")) or nil
						end
						vim.list_extend(cells, {
							m.inline({
								style = style,
								m.inline(function()
									return on() and "▎" or " "
								end, function()
									return on() and hl("SelBar") or nil
								end),
								st[3] == "running" and m.loader({ name = "dots", style = hl("yellow") })
									or m.inline(st[1], hl(st[2])),
							}),
							T.nowrap(m, j.name, on() and hl("btext") or hl("text"), { style = style }),
							m.inline(st[3], hl(st[2])),
							m.inline(("%7s"):format(duration(j.started, j.updated)), hl("Muted")),
						})
					end
					return m.grid({ columns = { 3, "1fr", 10, 8 }, gap = { 0, 1 }, cells })
				end,
				m.block({ margin_top = 1, m.inline(ic(0xf18d) .. " Log", hl("CardTitle")) }),
				function()
					local lines = log()
					if not lines then
						return m.block({
							m.loader({ name = "dots", style = hl("blue") }),
							m.inline(" fetching log", hl("Muted")),
						})
					end
					local used = #(jobs() or {}) + 4
					local h = math.max(3, body_h() - used - 1)
					local first = math.max(1, #lines - h + 1)
					for i, l in ipairs(lines) do
						if l.text:lower():match("error") or l.text:match("✗") or l.text:match("FAIL") then
							first = math.max(1, math.min(i - 2, #lines - h + 1))
							break
						end
					end
					local out = {}
					for i = first, math.min(#lines, first + h - 1) do
						local l = lines[i]
						local is_err = l.text:lower():match("error") or l.text:match("FAIL")
						out[#out + 1] = m.block({
							white_space = "nowrap",
							overflow_x = "hidden",
							text_overflow = "…",
							m.inline(l.time ~= "" and (l.time .. " ") or "", hl("Dim")),
							m.inline(
								l.text,
								is_err and hl("red") or l.text:match("^##%[group%]") and hl("blue") or hl("subtext")
							),
						})
					end
					if #out == 0 then
						out[1] = m.block("no log output", hl("Muted"))
					end
					return out
				end,
			},
			{
				grow = 1,
				basis = 0,
				height = body_h,
				border_style = function()
					return focus() == "jobs" and hl("CardFocus") or hl("CardBorder")
				end,
				badge = m.inline(function()
					local r = run()
					return r and (r.event or "") .. "  " .. ic(0xe725) .. " " .. (r.branch or "") or ""
				end, hl("Muted")),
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
			ic(0xf0e7),
			"CI",
			"yellow",
			m.inline({
				m.inline("  " .. (owner or "?") .. "/", hl("Muted")),
				m.inline(repo or "?", hl("btext")),
			}),
			m.inline(function()
				local out = {}
				for _, f in ipairs({ { "forgejo", ic(0xf335) .. " Forgejo" }, { "github", ic(0xf09b) .. " GitHub" } }) do
					out[#out + 1] = m.inline(" " .. f[2] .. " ", forge() == f[1] and hl("bgyellow") or hl("subtext"))
					out[#out + 1] = m.inline(" ")
				end
				return out
			end)
		),
		m.block({
			padding = { 0, 1 },
			function()
				if narrow() then
					return focus() == "runs" and Runs() or Detail()
				end
				return m.flex({ gap = 1, Runs(), Detail() })
			end,
		}),
		m.block({
			position = "absolute",
			bottom = 0,
			left = 0,
			right = 0,
			T.Hints(m, {
				{ "j/k", "move" },
				{ "⇥", "runs/jobs" },
				{ "s", "forge" },
				{ "L", "full log" },
				{ "o", "browser" },
				{ "r", "rerun" },
				{ "R", "refresh" },
			}),
		}),
		toast.view(),
	}))

	load()
	local stop = T.every(20000, function()
		local r = run()
		if
			r and (r.status == "running" or r.status == "waiting" or r.status == "in_progress" or r.status == "queued")
		then
			load()
		end
	end)

	local function move(d)
		if focus() == "runs" then
			local n = #(runs() or {})
			if n == 0 then
				return
			end
			local nxt = math.max(1, math.min(n, sel() + d))
			if nxt ~= sel() then
				sel(nxt)
				load_jobs()
			end
		else
			local n = #(jobs() or {})
			local nxt = math.max(1, math.min(n, job_sel() + d))
			if nxt ~= job_sel() then
				job_sel(nxt)
				load_log()
			end
		end
	end

	local function full_log()
		local lines = log()
		if not lines then
			return
		end
		local r, j = run(), job()
		vim.cmd("tabnew")
		local buf = vim.api.nvim_get_current_buf()
		local text = {}
		for _, l in ipairs(lines) do
			text[#text + 1] = (l.time ~= "" and (l.time .. " ") or "") .. l.text
		end
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, text)
		vim.bo[buf].buftype = "nofile"
		vim.bo[buf].bufhidden = "wipe"
		vim.bo[buf].modifiable = false
		pcall(vim.api.nvim_buf_set_name, buf, ("ci://%s/%s/%s"):format(repo, r.number or r.id, j.name))
		vim.cmd("normal! G")
	end

	local function rerun()
		local r = run()
		if not r then
			return
		end
		if forge() == "github" then
			toast.show("↻  Rerunning #" .. (r.number or r.id), "yellow")
			track(
				T.job(
					{ "gh", "run", "rerun", tostring(r.id), "-R", owner .. "/" .. repo, "--failed" },
					function(out, res)
						toast.show(
							out and "✓  Rerun queued" or ("✗  " .. vim.trim(res.stderr or "")),
							out and "green" or "red"
						)
						load()
					end
				)
			)
		else
			vim.ui.open(r.url)
			toast.show("Forgejo reruns are in the web UI", "blue")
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
	map("<Tab>", function()
		focus(focus() == "runs" and "jobs" or "runs")
	end)
	map("l", function()
		focus("jobs")
	end)
	map("h", function()
		focus("runs")
	end)
	map("<CR>", function()
		if focus() == "runs" then
			focus("jobs")
		else
			full_log()
		end
	end)
	map("L", full_log)
	map("o", function()
		local r = run()
		if r then
			vim.ui.open(r.url)
		end
	end)
	map("r", rerun)
	map("s", function()
		forge(forge() == "forgejo" and "github" or "forgejo")
		load()
	end)
	map("R", load)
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
