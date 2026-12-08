local m = require("mochi")
local T = require("ui.theme")

local ic = T.ic
local hl = T.hl

local M = {}

local STATE = {
	is_main = { "^", "blue", "main" },
	orphan = { "∅", "red", "orphan" },
	empty = { "_", "Dim", "empty" },
	integrated = { "⊂", "green", "merged" },
	would_conflict = { "✗", "red", "conflicts" },
	same_commit = { "–", "Muted", "dirty" },
	diverged = { "↕", "peach", "diverged" },
	ahead = { "↑", "green", "ahead" },
	behind = { "↓", "yellow", "behind" },
}

local AGENT = {
	working = { "●", "yellow" },
	needs_input = { "!", "red" },
	blocked = { "!", "red" },
	done = { "✓", "green" },
	idle = { "○", "Muted" },
}

local function home(path)
	return (path or ""):gsub("^" .. vim.pesc(vim.uv.os_homedir()), "~")
end

local function root_of(cwd)
	local res = vim.system({ "git", "-C", cwd, "rev-parse", "--show-toplevel" }, { text = true }):wait()
	if res.code ~= 0 then
		return nil
	end
	local top = vim.trim(res.stdout)
	local common = vim.system({ "git", "-C", top, "rev-parse", "--path-format=absolute", "--git-common-dir" }, {
		text = true,
	}):wait()
	local dir = vim.trim(common.stdout or "")
	return dir:match("/%.git$") and dir:gsub("/%.git$", "") or top
end

local current

function M.open(opts)
	opts = opts or {}
	if current and current.win:valid() then
		return
	end
	local root = root_of(opts.cwd or vim.fn.getcwd()) or root_of(vim.uv.os_homedir() .. "/nixicle")
	if not root then
		vim.notify("Worktrees: not inside a git repository", vim.log.levels.WARN)
		return
	end
	T.setup()
	local view, win = T.screen({ press_key = false })
	vim.bo[win.buf].filetype = "nixworktrees"
	current = { win = win }

	local items = m.signal(nil)
	local err = m.signal(nil)
	local sel = m.signal(1)
	local detail = m.signal(nil)
	local sessions = m.signal({})
	local busy = m.signal(nil)
	local toast = T.toast(m)
	local handles = {}

	local function track(h)
		if h then
			handles[#handles + 1] = h
		end
	end

	local function item()
		local list = items()
		return list and list[sel()]
	end

	local function load_detail()
		local it = item()
		if not it or not it.worktree then
			detail(nil)
			return
		end
		local path = it.worktree.path
		local out = { path = path }
		local pending = 2
		local function done()
			pending = pending - 1
			local cur = item()
			if pending == 0 and cur and cur.worktree and cur.worktree.path == path then
				detail(out)
			end
		end
		track(T.job({ "git", "-C", path, "status", "--short", "--untracked-files=all" }, function(stdout)
			out.status = vim.split(vim.trim(stdout or ""), "\n", { trimempty = true })
			done()
		end))
		track(T.job({ "git", "-C", path, "log", "--format=%h%x01%s%x01%cr", "-12", "HEAD" }, function(stdout)
			out.log = {}
			for line in (stdout or ""):gmatch("[^\n]+") do
				local h, s, a = line:match("^(.-)\1(.-)\1(.*)$")
				out.log[#out.log + 1] = { hash = h, subject = s, ago = a }
			end
			done()
		end))
	end

	local function load_sessions()
		track(T.job({ "tuios", "worktree", "ls", "--fast", "--json" }, function(stdout)
			local by_path = {}
			for _, s in ipairs(T.decode(stdout) or {}) do
				if s.path then
					by_path[s.path] = s
				end
			end
			sessions(by_path)
		end))
	end

	local function load()
		track(T.job({ "wt", "-C", root, "list", "--format=json" }, function(stdout, res)
			if not win:valid() then
				return
			end
			local data = T.decode(stdout)
			if not data then
				err(vim.trim(res.stderr or "wt list failed"))
				items({})
				return
			end
			err(nil)
			local prev = item()
			local list = data.items or {}
			items(list)
			if prev then
				for i, it in ipairs(list) do
					if it.branch == prev.branch then
						sel(i)
					end
				end
			end
			sel(math.max(1, math.min(sel(), #list)))
			load_detail()
		end))
		load_sessions()
	end

	local function narrow()
		return view:columns() < 110
	end

	local function body_h()
		return math.max(6, view:rows() - 4)
	end

	local function flags(wt)
		local c = wt and wt.changes or {}
		local out = {}
		if c.conflicted then
			out[#out + 1] = m.inline("✘", hl("red"))
		end
		if c.staged then
			out[#out + 1] = m.inline("+", hl("green"))
		end
		if c.modified then
			out[#out + 1] = m.inline("!", hl("yellow"))
		end
		if c.untracked then
			out[#out + 1] = m.inline("?", hl("sky"))
		end
		if #out == 0 then
			out[1] = m.inline("·", hl("Dim"))
		end
		return m.inline({ width = 4, out })
	end

	local function counts(a, b)
		local out = {}
		if a and a > 0 then
			out[#out + 1] = m.inline("↑" .. a, hl("green"))
		end
		if b and b > 0 then
			out[#out + 1] = m.inline((#out > 0 and " " or "") .. "↓" .. b, hl("yellow"))
		end
		return out
	end

	local function Row(i, it)
		local st = STATE[it.display and it.display.state] or { " ", "Muted", "" }
		local wt = it.worktree
		local db = it.default_branch or {}
		local dim = st[3] == "empty" or st[3] == "merged"
		local sess = wt and sessions()[wt.path]
		local agent = sess and AGENT[sess.state]
		local function on()
			return sel() == i
		end
		return m.block({
			style = function()
				return on() and hl("Sel") or nil
			end,
			m.flex({
				gap = 1,
				white_space = "nowrap",
				m.inline(function()
					return on() and "▎" or " "
				end, function()
					return on() and hl("SelBar") or nil
				end),
				m.inline(st[1], hl("b" .. st[2])),
				flags(wt),
				T.nowrap(m, it.branch or "(detached)", function()
					return dim and hl("Muted") or on() and hl("btext") or hl("text")
				end),
				agent and m.inline(agent[1] .. " " .. sess.session, hl(agent[2])) or nil,
				m.inline(counts(db.ahead, db.behind)),
				m.inline(("%4s"):format(T.ago(it.head and it.head.committed_at)), hl("Muted")),
			}),
			m.flex({
				gap = 1,
				white_space = "nowrap",
				padding_left = 9,
				T.nowrap(m, it.head and it.head.subject or "", hl("Muted")),
				m.inline(it.head and it.head.short_sha or "", hl("Dim")),
			}),
		})
	end

	local function List()
		return T.card(m, "Worktrees", ic(0xf126), "green", {
			function()
				local list = items()
				if err() then
					return m.block({ m.inline("✗ ", hl("red")), m.inline(err(), hl("Muted")) })
				end
				if not list then
					return m.block({
						m.loader({ name = "dots", style = hl("green") }),
						m.inline(" wt list", hl("Muted")),
					})
				end
				local avail = math.floor((body_h() - 3) / 2)
				local first = math.max(1, math.min(sel() - math.floor(avail / 2), #list - avail + 1))
				local out = {}
				for i = first, math.min(#list, first + avail - 1) do
					out[#out + 1] = Row(i, list[i])
				end
				return out
			end,
		}, {
			grow = narrow() and 1 or 2,
			basis = 0,
			height = body_h,
			badge = m.inline(function()
				return #(items() or {}) .. " trees", hl("Muted")
			end),
		})
	end

	local function Stat(icon, color, label, value)
		return m.flex({
			gap = 1,
			white_space = "nowrap",
			m.inline(icon, hl(color)),
			m.inline(("%-9s"):format(label), hl("Muted")),
			T.nowrap(m, value, hl("text")),
		})
	end

	local function Detail()
		return T.card(
			m,
			function()
				local it = item()
				return it and it.branch or "Worktree"
			end,
			ic(0xe725),
			"mauve",
			{
				function()
					local it = item()
					if not it then
						return m.block("Select a worktree", hl("Muted"))
					end
					local wt = it.worktree or {}
					local db = it.default_branch or {}
					local up = it.upstream
					local diff = wt.changes and wt.changes.diff or {}
					local st = STATE[it.display and it.display.state] or { " ", "Muted", "up to date" }
					local sess = sessions()[wt.path or ""]
					local out = {
						Stat(ic(0xf07b), "blue", "path", home(wt.path)),
						Stat(st[1], st[2], "state", st[3] ~= "" and st[3] or "up to date"),
						m.flex({
							gap = 1,
							white_space = "nowrap",
							m.inline(ic(0xf062), hl("green")),
							m.inline(("%-9s"):format("vs main"), hl("Muted")),
							m.inline(counts(db.ahead, db.behind)),
							db.diff and m.inline(
								("  +%d -%d"):format(db.diff.added or 0, db.diff.deleted or 0),
								hl("Dim")
							) or nil,
						}),
						Stat(
							ic(0xf0c2),
							"sky",
							"upstream",
							up and (up.remote .. "/" .. up.branch .. "  ↑" .. up.ahead .. " ↓" .. up.behind)
								or "none"
						),
						m.flex({
							gap = 1,
							white_space = "nowrap",
							m.inline(ic(0xf044), hl("yellow")),
							m.inline(("%-9s"):format("dirty"), hl("Muted")),
							m.inline(("+%d"):format(diff.added or 0), hl("green")),
							m.inline(("-%d"):format(diff.deleted or 0), hl("red")),
						}),
						Stat(
							ic(0xf489),
							"mauve",
							"tuios",
							sess and (sess.session .. " · " .. (sess.state ~= "" and sess.state or "shell"))
								or "no session"
						),
					}
					local d = detail()
					if not d then
						out[#out + 1] = m.block({
							margin_top = 1,
							m.loader({ name = "dots", style = hl("mauve") }),
							m.inline(" reading", hl("Muted")),
						})
						return out
					end
					local room = body_h() - 12
					if #(d.status or {}) > 0 then
						out[#out + 1] = m.block({ margin_top = 1, m.inline(ic(0xf044) .. " Changes", hl("Muted")) })
						local n = math.min(#d.status, math.max(1, math.floor(room / 2)))
						for k = 1, n do
							local code, path = d.status[k]:match("^(..)%s(.*)$")
							out[#out + 1] = m.flex({
								gap = 1,
								padding_left = 2,
								white_space = "nowrap",
								m.inline(code or "", hl(code and code:match("%?") and "sky" or "yellow")),
								T.nowrap(m, path or d.status[k], hl("subtext")),
							})
						end
						if #d.status > n then
							out[#out + 1] =
								m.block({ padding_left = 2, m.inline("+" .. (#d.status - n) .. " more", hl("Dim")) })
						end
						room = room - n - 2
					end
					out[#out + 1] = m.block({ margin_top = 1, m.inline(ic(0xf417) .. " Commits", hl("Muted")) })
					for k = 1, math.min(#(d.log or {}), math.max(1, room)) do
						local c = d.log[k]
						out[#out + 1] = m.flex({
							gap = 1,
							padding_left = 2,
							white_space = "nowrap",
							m.inline(c.hash, hl("peach")),
							T.nowrap(m, c.subject, hl("text")),
							m.inline(c.ago, hl("Dim")),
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
			ic(0xf126),
			"Worktrees",
			"green",
			m.inline("  " .. home(root), hl("Muted")),
			m.inline(function()
				return busy()
						and { m.loader({ name = "dots", style = hl("yellow") }), m.inline(" " .. busy(), hl("yellow")) }
					or ""
			end)
		),
		m.block({
			padding = { 0, 1 },
			function()
				if narrow() then
					return List()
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
				{ "⏎", "open" },
				{ "c", "create" },
				{ "d", "remove" },
				{ "t", "tuios" },
				{ "r", "review" },
				{ "y", "yank path" },
				{ "R", "refresh" },
			}),
		}),
		toast.view(),
	}))

	load()
	local stop = T.every(10000, load)

	local function move(d)
		local n = #(items() or {})
		if n == 0 then
			return
		end
		local nxt = math.max(1, math.min(n, sel() + d))
		if nxt ~= sel() then
			sel(nxt)
			detail(nil)
			load_detail()
		end
	end

	local function path()
		local it = item()
		return it and it.worktree and it.worktree.path
	end

	local function open()
		local p = path()
		if not p then
			return
		end
		win:close()
		vim.cmd.tcd(vim.fn.fnameescape(p))
		local ok, as = pcall(require, "auto-session")
		if ok and as.session_exists_for_cwd and as.session_exists_for_cwd() then
			as.restore_session(nil, { show_message = false })
			return
		end
		local sok, snacks = pcall(require, "snacks")
		if sok and snacks.picker then
			snacks.picker.files({ cwd = p })
		end
	end

	local function run(label, cmd, ok_msg)
		busy(label)
		track(T.job(cmd, function(out, res)
			busy(nil)
			if out then
				toast.show("✓  " .. ok_msg, "green")
			else
				toast.show("✗  " .. vim.trim((res.stderr or ""):gsub("\27%[[%d;]*m", "")):gsub("\n.*", ""), "red")
			end
			load()
		end))
	end

	local function create()
		vim.ui.input({ prompt = "New branch: " }, function(branch)
			branch = branch and vim.trim(branch)
			if not branch or branch == "" then
				return
			end
			run(
				"creating " .. branch,
				{ "wt", "-C", root, "switch", "--create", branch, "--no-cd", "--yes", "--format", "json" },
				"Created " .. branch
			)
		end)
	end

	local function remove()
		local it = item()
		if not it or not it.worktree or it.worktree.main then
			return toast.show("The main worktree stays", "yellow")
		end
		vim.ui.select(
			{ "Remove worktree", "Remove, keep branch", "Force remove (discard changes)" },
			{ prompt = "Remove " .. it.branch .. "?" },
			function(choice)
				if not choice then
					return
				end
				local cmd = { "wt", "-C", root, "remove", it.branch, "--yes", "--foreground" }
				if choice:match("keep") then
					table.insert(cmd, "--no-delete-branch")
				elseif choice:match("^Force") then
					vim.list_extend(cmd, { "--force", "--force-delete" })
				end
				run("removing " .. it.branch, cmd, "Removed " .. it.branch)
			end
		)
	end

	local function tuios()
		local it = item()
		local p = path()
		if not p then
			return
		end
		local sess = sessions()[p]
		local name = sess and sess.session or (it.branch or vim.fs.basename(p)):gsub("[^%w%-_]", "-")
		track(T.job({ "tuios", "switch-session", "--create", "--cwd", p, name }, function(out, res)
			toast.show(
				out and ("✓  tuios → " .. name) or ("✗  " .. vim.trim(res.stderr or "tuios failed")),
				out and "green" or "red"
			)
		end))
	end

	local function review()
		local p = path()
		if p then
			win:close()
			require("ui.review").open({ cwd = p })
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
	map("<CR>", open)
	map("c", create)
	map("d", remove)
	map("t", tuios)
	map("r", review)
	map("y", function()
		local p = path()
		if p then
			vim.fn.setreg("+", p)
			toast.show("✓  Copied " .. home(p), "green")
		end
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
