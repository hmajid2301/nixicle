local m = require("mochi")
local T = require("ui.theme")
local D = require("ui.diff")
local F = require("ui.forge")
local A = require("ui.agent_pick")

local ic = T.ic
local hl = T.hl

local M = {}

local STATUS = {
	M = { "M", "yellow" },
	A = { "A", "green" },
	D = { "D", "red" },
	R = { "R", "blue" },
}

local MAX_BODY = 12
local STORE = vim.fn.stdpath("state") .. "/nixicle/pr-drafts.json"

local drafts
local asks = {}

local function load_drafts()
	if drafts then
		return drafts
	end
	local fd = io.open(STORE)
	drafts = fd and T.decode(fd:read("*a")) or {}
	if fd then
		fd:close()
	end
	return drafts
end

local function save_drafts()
	vim.fn.mkdir(vim.fs.dirname(STORE), "p")
	for k, v in pairs(drafts) do
		if #v.comments == 0 then
			drafts[k] = nil
		end
	end
	local fd = io.open(STORE, "w")
	if fd then
		fd:write(vim.json.encode(drafts))
		fd:close()
	end
end

local function wrap(text, width)
	local out = {}
	for para in ((text or ""):gsub("\r", "") .. "\n"):gmatch("(.-)\n") do
		if vim.fn.strdisplaywidth(para) <= width or para:match("^%s") then
			out[#out + 1] = para
		else
			local line = ""
			for word in para:gmatch("%S+") do
				if line ~= "" and vim.fn.strdisplaywidth(line .. " " .. word) > width then
					out[#out + 1] = line
					line = word
				else
					line = line == "" and word or (line .. " " .. word)
				end
			end
			out[#out + 1] = line
		end
	end
	while #out > 1 and vim.trim(out[#out]) == "" do
		out[#out] = nil
	end
	if #out > MAX_BODY then
		out = vim.list_slice(out, 1, MAX_BODY)
		out[#out + 1] = "…"
	end
	return out
end

local function editor(title, text, done)
	local prev = vim.api.nvim_get_current_win()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].filetype = "markdown"
	vim.bo[buf].bufhidden = "wipe"
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text or "", "\n"))
	local w = math.min(90, vim.o.columns - 8)
	local h = math.min(14, vim.o.lines - 6)
	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		width = w,
		height = h,
		row = math.floor((vim.o.lines - h) / 2),
		col = math.floor((vim.o.columns - w) / 2),
		border = "rounded",
		title = " " .. title .. " ",
		title_pos = "center",
		footer = " <C-s> save  q cancel ",
		footer_pos = "center",
		zindex = 200,
	})
	vim.wo[win].wrap = true
	local finished = false
	local function close(save)
		if finished then
			return
		end
		finished = true
		local body = save and vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")) or nil
		if vim.api.nvim_win_is_valid(win) then
			vim.api.nvim_win_close(win, true)
		end
		if vim.api.nvim_win_is_valid(prev) then
			vim.api.nvim_set_current_win(prev)
		end
		if body then
			done(body)
		end
	end
	vim.keymap.set({ "n", "i" }, "<C-s>", function()
		vim.cmd.stopinsert()
		close(true)
	end, { buffer = buf })
	vim.keymap.set("n", "q", function()
		close(false)
	end, { buffer = buf })
	vim.api.nvim_create_autocmd("WinClosed", {
		pattern = tostring(win),
		once = true,
		callback = function()
			vim.schedule(function()
				close(false)
			end)
		end,
	})
	if (vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or "") == "" then
		vim.cmd.startinsert()
	end
end

local function reader(title, text)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].filetype = "markdown"
	vim.bo[buf].bufhidden = "wipe"
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text ~= "" and text or "_No description._", "\n"))
	vim.bo[buf].modifiable = false
	local w = math.min(100, vim.o.columns - 8)
	local h = math.floor(vim.o.lines * 0.7)
	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		width = w,
		height = h,
		row = math.floor((vim.o.lines - h) / 2),
		col = math.floor((vim.o.columns - w) / 2),
		border = "rounded",
		title = " " .. title .. " ",
		title_pos = "center",
		footer = " q close ",
		footer_pos = "center",
		zindex = 200,
	})
	vim.wo[win].wrap = true
	vim.wo[win].conceallevel = 2
	vim.keymap.set("n", "q", function()
		pcall(vim.api.nvim_win_close, win, true)
	end, { buffer = buf, nowait = true })
end

local current

local function sh(cmd)
	local res = vim.system(cmd, { text = true }):wait()
	return res.code == 0 and vim.trim(res.stdout or "") or nil
end

local function clone_of(ref)
	local name = ref.path:match("[^/]+$")
	local home = vim.uv.os_homedir()
	for _, dir in ipairs({ vim.fn.getcwd(), home .. "/projects/" .. name, home .. "/Projects/" .. name, home .. "/" .. name }) do
		local url = vim.uv.fs_stat(dir) and sh({ "git", "-C", dir, "remote", "get-url", "origin" })
		local o = url and F.from_remote(url)
		if o and o.path:lower() == ref.path:lower() then
			local common = sh({ "git", "-C", dir, "rev-parse", "--path-format=absolute", "--git-common-dir" })
			return common and common:gsub("/%.git$", "") or dir
		end
	end
end

local function pr_ref(ref)
	return ref.forge == "gitlab" and ("refs/merge-requests/%d/head"):format(ref.number)
		or ("refs/pull/%d/head"):format(ref.number)
end

local function worktree_of(root, branch)
	local list = sh({ "git", "-C", root, "worktree", "list", "--porcelain" }) or ""
	for block in (list .. "\n\n"):gmatch("(.-)\n\n") do
		if (block .. "\n"):find("\nbranch refs/heads/" .. branch .. "\n", 1, true) then
			return block:match("^worktree (.-)\n")
		end
	end
end

local function anchor_of(l)
	return { side = l.new and "new" or "old", line = l.new or l.old, old = l.old, new = l.new, op = l.op, np = l.np }
end

function M.open(ref)
	ref = ref or {}
	local provider = ref.forge and F.get(ref)
	if not (provider and ref.path and ref.number) then
		return M.pick()
	end
	if current and current.win:valid() then
		return
	end
	local key = ("%s:%s#%d"):format(ref.forge, ref.path, ref.number)
	local store = load_drafts()
	store[key] = store[key] or { comments = {}, next_id = 1 }
	local state = store[key]

	T.setup()
	local view, win = T.screen({ press_key = false })
	vim.bo[win.buf].filetype = "nixpr"
	current = { win = win }

	local pr = m.signal(nil)
	local files = m.signal(nil)
	local remote = m.signal({})
	local pending = m.signal(state.comments)
	asks[key] = asks[key] or { list = {}, next_id = 1 }
	local ai = m.signal(asks[key].list)
	local err = m.signal(nil)
	local fi = m.signal(1)
	local cursor = m.signal(1)
	local anchor = m.signal(nil)
	local scroll = m.signal(1)
	local full = m.signal(false)
	local folded = m.signal(false)
	local viewed = m.signal({})
	local busy = m.signal(nil)
	local toast = T.toast(m)
	local handles = {}
	local clone = clone_of(ref)
	local branch = "pr-" .. ref.number
	local worktree = m.signal(clone and worktree_of(clone, branch))

	local function track(h)
		if h then
			handles[#handles + 1] = h
		end
	end

	local function file()
		return (files() or {})[fi()]
	end

	local function show_list()
		return not full() and view:columns() >= 100
	end

	local function body_width()
		local pane = view:columns() - (show_list() and 36 or 0) - 2
		return math.max(20, pane - 14 - 2 - 4)
	end

	local function persist(list)
		state.comments = list
		pending(list)
		save_drafts()
	end

	local threads = m.memo(function()
		local by, order = {}, {}
		local function add(k, c)
			if not by[k] then
				by[k] = {
					key = k,
					path = c.path,
					side = c.side,
					line = c.line,
					start = c.start,
					reply = c.reply,
					node = c.node,
					items = {},
				}
				order[#order + 1] = by[k]
			end
			local t = by[k]
			t.items[#t.items + 1] = c
			t.resolved = t.resolved or c.resolved
			t.outdated = t.outdated or c.outdated
			t.draft = t.draft or c.draft
		end
		for _, c in ipairs(remote()) do
			add(c.thread or ("%s:%s:%d"):format(c.path, c.side, c.line), c)
		end
		for _, c in ipairs(pending()) do
			local d = {
				draft = true,
				id = c.id,
				body = c.body,
				user = "you",
				path = c.path,
				side = c.side,
				line = c.line,
				start = c.start and c.start.line,
			}
			add(c.thread or ("draft:" .. c.id), d)
		end
		for _, q in ipairs(ai()) do
			add("ai:" .. q.id, {
				ai = true,
				user = "you",
				body = q.question,
				path = q.path,
				side = q.side,
				line = q.line,
				start = q.start,
			})
			local t = by["ai:" .. q.id]
			t.ai = q
			t.items[#t.items + 1] = {
				ai = true,
				user = q.agent,
				body = q.answer or (q.status == "asking" and "thinking…" or ""),
				status = q.status,
				path = q.path,
				side = q.side,
				line = q.line,
			}
		end
		return order
	end)

	local function label(t)
		local s = t.start and t.start ~= t.line and (t.start .. "-" .. t.line) or tostring(t.line)
		return (t.side == "old" and "L-" or "L") .. s
	end

	local function thread_height(t)
		if folded() then
			return 3
		end
		local h, w = 2, body_width()
		for _, c in ipairs(t.items) do
			h = h + 1 + #wrap(c.body, w)
		end
		return h
	end

	local rows = m.memo(function()
		local f = file()
		local out = {}
		if not f then
			return out
		end
		local at = {}
		for _, t in ipairs(threads()) do
			if t.path == f.path then
				local k = t.side .. ":" .. t.line
				at[k] = at[k] or {}
				table.insert(at[k], t)
			end
		end
		local fold = folded()
		for hi, h in ipairs(f.hunks) do
			if hi > 1 then
				out[#out + 1] = { kind = "gap", id = h.key .. ":gap", h = 1 }
			end
			out[#out + 1] = { kind = "hunk", id = h.key, hunk = h, h = 1 }
			for li, l in ipairs(h.lines) do
				local here = {}
				if l.new then
					vim.list_extend(here, at["new:" .. l.new] or {})
				end
				if l.old and (l.sign == "-" or not at["new:" .. (l.new or 0)]) then
					vim.list_extend(here, at["old:" .. l.old] or {})
				end
				local mine = false
				for _, t in ipairs(here) do
					mine = mine or t.draft
				end
				out[#out + 1] = {
					kind = "line",
					id = ("%s:%d:%d:%s"):format(h.key, li, #here, tostring(mine)),
					hunk = h,
					line = l,
					threads = here,
					mine = mine,
					h = 1,
				}
				for _, t in ipairs(here) do
					local sig = #t.items .. ":" .. (fold and "f" or "o") .. ":" .. t.items[#t.items].body:len()
					out[#out + 1] =
						{ kind = "thread", id = "t:" .. t.key .. ":" .. sig, thread = t, h = thread_height(t) }
				end
			end
		end
		for i, r in ipairs(out) do
			r.idx = i
		end
		return out
	end)

	local function diff_rows()
		return math.max(4, view:rows() - 7)
	end

	local visible = m.memo(function()
		local list, out, used = rows(), {}, 0
		local avail = diff_rows()
		for i = scroll(), #list do
			if used + list[i].h > avail and #out > 0 then
				break
			end
			used = used + list[i].h
			out[#out + 1] = list[i]
		end
		return out
	end)

	local function ensure_visible()
		local list = rows()
		local c, s, avail = cursor(), scroll(), diff_rows()
		if c < s then
			s = c
			while s > 1 and (list[s - 1].kind == "hunk" or list[s - 1].kind == "gap") do
				s = s - 1
			end
		end
		local last = c
		while list[last + 1] and list[last + 1].kind == "thread" do
			last = last + 1
		end
		local function span(from, to)
			local used = 0
			for i = from, to do
				used = used + list[i].h
			end
			return used
		end
		while s < c and span(s, last) > avail do
			s = s + 1
		end
		scroll(s)
	end

	local function set_cursor(i)
		if i then
			cursor(i)
			ensure_visible()
		end
	end

	local function first_line(from, dir)
		local list = rows()
		local i = from
		while list[i] and list[i].kind ~= "line" do
			i = i + dir
		end
		return list[i] and i or nil
	end

	local function move(d)
		local list = rows()
		local i, last = cursor(), cursor()
		local dir = d > 0 and 1 or -1
		local steps = math.abs(d)
		while steps > 0 do
			i = i + dir
			if not list[i] then
				break
			end
			if list[i].kind == "line" then
				last = i
				steps = steps - 1
			end
		end
		set_cursor(last)
	end

	local function goto_file(n, line)
		local list = files() or {}
		if #list == 0 then
			return
		end
		fi(((n - 1) % #list) + 1)
		anchor(nil)
		scroll(1)
		cursor(first_line(1, 1) or 1)
		if line then
			for i, r in ipairs(rows()) do
				if r.kind == "line" then
					local a = anchor_of(r.line)
					if
						a.line == line.line and (a.side == line.side or line.side == "old" and r.line.old == line.line)
					then
						cursor(i)
						break
					end
				end
			end
		end
		ensure_visible()
	end

	local function next_hunk(dir)
		local list = rows()
		local cur = list[cursor()] and list[cursor()].hunk
		local i = cursor() + dir
		while list[i] do
			if list[i].kind == "hunk" and list[i].hunk ~= cur then
				return set_cursor(first_line(i, 1))
			end
			i = i + dir
		end
	end

	local function next_thread(dir)
		local list = rows()
		local i = cursor() + dir
		while list[i] do
			if list[i].kind == "line" and #list[i].threads > 0 then
				return set_cursor(i)
			end
			i = i + dir
		end
		local all = files() or {}
		for k = 1, #all - 1 do
			local n = (fi() - 1 + k * dir) % #all + 1
			for _, t in ipairs(threads()) do
				if t.path == all[n].path then
					goto_file(n)
					local r = rows()
					local j = dir > 0 and 1 or #r
					while r[j] do
						if r[j].kind == "line" and #r[j].threads > 0 then
							return set_cursor(j)
						end
						j = j + dir
					end
				end
			end
		end
		toast.show("No more threads", "yellow")
	end

	local function load()
		err(nil)
		track(provider.pr(ref, function(p, e)
			if not win:valid() then
				return
			end
			if not p then
				return err(e or "cannot load the pull request")
			end
			pr(p)
		end))
		track(provider.diff(ref, function(stdout, e)
			if not win:valid() then
				return
			end
			if not stdout then
				files({})
				return err(e or "cannot load the diff")
			end
			local list = D.parse(stdout)
			for _, f in ipairs(list) do
				f.lang = D.lang_for(f.path)
			end
			files(list)
			goto_file(math.min(fi(), math.max(1, #list)))
		end))
		track(provider.comments(ref, function(list, e)
			if not win:valid() then
				return
			end
			if not list then
				return toast.show("✗  comments: " .. (e or "failed"), "red")
			end
			remote(list)
			ensure_visible()
		end))
	end

	local function range()
		local a = anchor() or cursor()
		return math.min(a, cursor()), math.max(a, cursor())
	end

	local function selection()
		local f = file()
		local list = rows()
		local lo, hi = range()
		local first, last, code = nil, nil, {}
		for i = lo, hi do
			local r = list[i]
			if r and r.kind == "line" then
				if first and r.hunk ~= first.hunk then
					return nil, "A range must stay inside one hunk"
				end
				first = first or r
				last = r
				code[#code + 1] = r.line
			end
		end
		if not (f and last) then
			return nil
		end
		return { file = f, first = first, last = last, code = code }
	end

	local function draft_at(sel)
		local e = anchor_of(sel.last.line)
		for _, c in ipairs(pending()) do
			if not c.thread and c.path == sel.file.path and c.side == e.side and c.line == e.line then
				return c
			end
		end
	end

	local function upsert(match, make, body)
		local list = {}
		for _, c in ipairs(pending()) do
			if not match(c) then
				list[#list + 1] = c
			end
		end
		if body ~= "" then
			local c = make()
			c.id = state.next_id
			c.body = body
			state.next_id = state.next_id + 1
			list[#list + 1] = c
		end
		persist(list)
	end

	local function comment(prefill)
		local sel, e = selection()
		if not sel then
			return e and toast.show(e, "yellow")
		end
		local existing = draft_at(sel)
		local fin = anchor_of(sel.last.line)
		local start = sel.first ~= sel.last and anchor_of(sel.first.line) or nil
		local where = sel.file.path:match("[^/]*$") .. ":" .. (start and (start.line .. "-") or "") .. fin.line
		local text = existing and existing.body or prefill or ""
		editor(ic(0xf075) .. " " .. sel.file.path .. ":" .. where:match(":(.*)$"), text, function(body)
			upsert(function(c)
				return c == existing
			end, function()
				return vim.tbl_extend("force", fin, {
					path = sel.file.path,
					old_path = sel.file.old_path,
					start = start,
				})
			end, body)
			anchor(nil)
			if body == "" then
				return toast.show("Removed draft", "yellow")
			end
			toast.show(ic(0xf075) .. "  Draft on " .. where, "mauve")
		end)
	end

	local function suggest()
		local sel, e = selection()
		if not sel then
			return e and toast.show(e, "yellow")
		end
		local text = {}
		for _, l in ipairs(sel.code) do
			if l.new then
				text[#text + 1] = l.text
			end
		end
		if not sel.last.line.new then
			return toast.show("Suggestions end on a new line", "yellow")
		end
		comment("```suggestion\n" .. table.concat(text, "\n") .. "\n```")
	end

	local function with_thread(fn)
		local row = rows()[cursor()]
		local list = row and row.threads or {}
		if #list == 0 then
			return toast.show("No thread on this line", "yellow")
		end
		if #list == 1 then
			return fn(list[1])
		end
		vim.ui.select(list, {
			prompt = "Thread",
			format_item = function(t)
				return t.items[1].user .. ": " .. (t.items[1].body:gsub("\n.*", ""))
			end,
		}, function(t)
			if t then
				fn(t)
			end
		end)
	end

	local promote

	local function reply()
		with_thread(function(t)
			if t.ai then
				return promote()
			end
			if t.key:match("^draft:") then
				return comment()
			end
			local existing
			for _, c in ipairs(pending()) do
				if c.thread == t.key then
					existing = c
				end
			end
			local root = t.items[1]
			editor(ic(0xf112) .. " Reply to " .. root.user, existing and existing.body or "", function(body)
				local line
				for _, r in ipairs(rows()) do
					if r.kind == "line" and vim.tbl_contains(r.threads, t) then
						line = r.line
					end
				end
				upsert(function(c)
					return c == existing
				end, function()
					local a = line and anchor_of(line) or { side = t.side, line = t.line }
					return vim.tbl_extend("force", a, {
						path = t.path,
						old_path = file() and file().old_path,
						thread = t.key,
						reply = t.reply,
					})
				end, body)
				toast.show(body == "" and "Removed reply" or (ic(0xf112) .. "  Reply drafted"), "mauve")
			end)
		end)
	end

	local function set_ai(list)
		asks[key].list = list
		ai(list)
	end

	local function update_ai(id, patch)
		local list = {}
		for _, q in ipairs(ai()) do
			list[#list + 1] = q.id == id and vim.tbl_extend("force", q, patch) or q
		end
		set_ai(list)
		ensure_visible()
	end

	local function context(sel, thread)
		local p = pr() or {}
		local out = {
			("Pull request %s #%d: %s (%s ← %s)"):format(
				ref.path,
				ref.number,
				p.title or "",
				p.base or "?",
				p.head or "?"
			),
			p.url and ("URL: " .. p.url) or nil,
			"",
		}
		if sel then
			local first, last = sel.first.line, sel.last.line
			out[#out + 1] = ("File %s, lines %s-%s of the diff:"):format(
				sel.file.path,
				first.new or first.old,
				last.new or last.old
			)
			out[#out + 1] = "```diff"
			for _, l in ipairs(sel.code) do
				out[#out + 1] = l.sign .. l.text
			end
			out[#out + 1] = "```"
		end
		if thread and not thread.ai then
			out[#out + 1] = ""
			out[#out + 1] = "Review thread on this code:"
			for _, c in ipairs(thread.items) do
				out[#out + 1] = ("- %s: %s"):format(c.user, (c.body:gsub("\n", "\n  ")))
			end
		end
		return table.concat(
			vim.tbl_filter(function(x)
				return x ~= nil
			end, out),
			"\n"
		)
	end

	local function ask_agent()
		local sel, e = selection()
		if not sel then
			return toast.show(e or "Put the cursor on a diff line", "yellow")
		end
		local row = rows()[cursor()]
		local thread = row and row.threads and row.threads[1]
		local ctx = context(sel, thread)
		A.with(vim.fn.getcwd(), function(a)
			editor(ic(0xf06a9) .. " Ask " .. a.name .. " · <C-s> send", "\n\n---\n" .. ctx, function(body)
				local question = vim.trim((body:gsub("\n%-%-%-\n.*$", "")))
				if question == "" then
					return toast.show("Nothing asked", "yellow")
				end
				local fin = anchor_of(sel.last.line)
				local id = asks[key].next_id
				asks[key].next_id = id + 1
				local list = vim.list_slice(ai())
				list[#list + 1] = {
					id = id,
					path = sel.file.path,
					side = fin.side,
					line = fin.line,
					start = sel.first ~= sel.last and anchor_of(sel.first.line).line or nil,
					question = question,
					agent = a.name,
					status = "asking",
				}
				set_ai(list)
				anchor(nil)
				ensure_visible()
				local cmd = {
					"tuios",
					"ask-agent",
					"-s",
					a.session,
					"-w",
					a.window,
					"--json",
					"--timeout",
					"600000",
					"--lines",
					"400",
				}
				if vim.env.TUIOS_PANE_ID then
					vim.list_extend(cmd, { "--from", vim.env.TUIOS_PANE_ID })
				end
				cmd[#cmd + 1] = question .. "\n\n" .. ctx .. "\n\nAnswer briefly; I am reviewing this pull request."
				track(T.job(cmd, function(stdout, res)
					if not win:valid() then
						return
					end
					local v = T.decode(stdout)
					local answer = v and (v.reply or v.answer or v.text) or vim.trim(stdout or "")
					if not stdout or answer == "" then
						local msg = v and v.error
							or vim.trim(res.stderr or "") ~= "" and vim.trim(res.stderr)
							or "no answer"
						update_ai(id, { status = "error", answer = "✗ " .. msg:gsub("\n.*", "") })
						return toast.show("✗  " .. a.name .. ": " .. msg:gsub("\n.*", ""), "red")
					end
					update_ai(id, { status = "done", answer = vim.trim(answer) })
					toast.show(ic(0xf06a9) .. "  " .. a.name .. " answered", "teal")
				end))
			end)
		end, function(err2)
			toast.show("✗  " .. err2, "red")
		end)
	end

	local function ai_thread_here()
		local row = rows()[cursor()]
		for _, t in ipairs(row and row.threads or {}) do
			if t.ai then
				return t
			end
		end
	end

	function promote()
		local t = ai_thread_here()
		if not t or t.ai.status ~= "done" then
			return toast.show("No agent answer on this line", "yellow")
		end
		local row = rows()[cursor()]
		local f = file()
		local fin = anchor_of(row.line)
		editor(ic(0xf075) .. " Draft from " .. t.ai.agent, t.ai.answer, function(body)
			upsert(function()
				return false
			end, function()
				return vim.tbl_extend("force", fin, { path = f.path, old_path = f.old_path })
			end, body)
			if body ~= "" then
				local keep = vim.tbl_filter(function(q)
					return q.id ~= t.ai.id
				end, ai())
				set_ai(keep)
				toast.show(ic(0xf075) .. "  Answer kept as draft", "mauve")
			end
		end)
	end

	local function dismiss_ai()
		local t = ai_thread_here()
		if t then
			set_ai(vim.tbl_filter(function(q)
				return q.id ~= t.ai.id
			end, ai()))
			ensure_visible()
			return true
		end
	end

	local function handoff()
		local open = {}
		for _, t in ipairs(threads()) do
			if not t.ai and not t.resolved and not t.key:match("^draft:") then
				open[#open + 1] = t
			end
		end
		if #open == 0 then
			return toast.show("No open threads to hand off", "yellow")
		end
		local out = {
			("Address these %d open review threads on %s #%d (%s):"):format(
				#open,
				ref.path,
				ref.number,
				(pr() or {}).url or ""
			),
			"",
		}
		for _, t in ipairs(open) do
			out[#out + 1] = ("## %s:%s%s"):format(t.path, label(t), t.outdated and " (outdated)" or "")
			for _, c in ipairs(t.items) do
				out[#out + 1] = ("- %s: %s"):format(c.user, (c.body:gsub("\n", "\n  ")))
			end
			out[#out + 1] = ""
		end
		A.with(vim.fn.getcwd(), function(a)
			editor(ic(0xf06a9) .. " Queue for " .. a.name .. " · <C-s> send", table.concat(out, "\n"), function(body)
				if body == "" then
					return
				end
				track(A.queue(a, body, function(ok, e)
					if ok then
						toast.show(ic(0xf06a9) .. "  Queued " .. #open .. " threads for " .. a.name, "teal")
					else
						toast.show("✗  " .. (e ~= "" and e or "queue failed"), "red")
					end
				end))
			end)
		end, function(err2)
			toast.show("✗  " .. err2, "red")
		end)
	end

	local function thread_markdown(t)
		local out = { ("# %s:%s"):format(t.path, label(t)), "" }
		if t.resolved then
			out[#out + 1] = "_resolved_"
		end
		for _, c in ipairs(t.items) do
			vim.list_extend(out, {
				("## %s%s %s"):format(c.draft and "(draft) " or "", c.user, T.ago(c.created)),
				"",
			})
			vim.list_extend(out, vim.split(c.body, "\n"))
			out[#out + 1] = ""
		end
		return table.concat(out, "\n")
	end

	local function read_thread()
		with_thread(function(t)
			reader(ic(0xf086) .. " Thread " .. t.path:match("[^/]*$") .. ":" .. label(t), thread_markdown(t))
		end)
	end

	local function resolve()
		with_thread(function(t)
			if not (provider.resolve and t.node) then
				return toast.show(provider.name .. " threads cannot be resolved from here", "yellow")
			end
			local want = not t.resolved
			busy(want and "resolving" or "reopening")
			track(provider.resolve(ref, t.node, want, function(ok, e)
				if not win:valid() then
					return
				end
				busy(nil)
				if not ok then
					return toast.show("✗  " .. (e or "resolve failed"), "red")
				end
				toast.show(want and "✓  Resolved" or "Reopened", "green")
				load()
			end))
		end)
	end

	local function delete_draft()
		local row = rows()[cursor()]
		if not (row and row.kind == "line") then
			return
		end
		local f = file()
		local a = anchor_of(row.line)
		local keep, n = {}, 0
		for _, c in ipairs(pending()) do
			if c.path == f.path and c.side == a.side and c.line == a.line then
				n = n + 1
			else
				keep[#keep + 1] = c
			end
		end
		if n > 0 then
			persist(keep)
			toast.show(("Removed %d draft%s"):format(n, n == 1 and "" or "s"), "yellow")
		end
	end

	local function pick_thread()
		local items = {}
		local index = {}
		for n, f in ipairs(files() or {}) do
			index[f.path] = n
		end
		for _, t in ipairs(threads()) do
			local root = t.items[1]
			local tags = (t.draft and " draft" or "")
				.. (t.resolved and " resolved" or "")
				.. (t.outdated and " outdated" or "")
			items[#items + 1] = {
				label = (root.body:gsub("%s+", " ")),
				keywords = t.path .. " " .. root.user,
				prefix = {
					{ ("%-28s"):format((t.path:match("[^/]*$") .. ":" .. label(t)):sub(1, 28)), hl("sapphire") },
					{ ("%-12s"):format(root.user:sub(1, 12)), hl("mauve") },
				},
				suffix = { { #t.items .. ic(0xf075) .. tags, hl("Dim") } },
				value = t,
			}
		end
		if #items == 0 then
			return toast.show("No comments yet", "yellow")
		end
		Mochi.picker({
			title = " " .. ic(0xf086) .. " Threads ",
			items = items,
			width = 0.7,
			dim = 0.5,
			on_select = function(t)
				vim.schedule(function()
					if index[t.path] then
						goto_file(index[t.path], { side = t.side, line = t.line })
					end
				end)
			end,
		})
	end

	local function submit()
		local p = pr()
		if not p then
			return
		end
		local labels = {}
		for _, e in ipairs(provider.events) do
			labels[#labels + 1] = e[1]
		end
		vim.ui.select(labels, { prompt = ("Submit review (%d drafts)"):format(#pending()) }, function(choice)
			if not choice then
				return
			end
			local event
			for _, e in ipairs(provider.events) do
				if e[1] == choice then
					event = e[2]
				end
			end
			editor(choice .. " · review summary (optional)", "", function(body)
				if event == "COMMENT" and body == "" and #pending() == 0 then
					return toast.show("Nothing to send", "yellow")
				end
				busy("submitting")
				provider.submit(ref, p, event, body, pending(), function(ok, e)
					if not win:valid() then
						return
					end
					busy(nil)
					if not ok then
						return toast.show("✗  " .. (e or "submit failed"), "red")
					end
					persist({})
					toast.show("✓  " .. choice .. " sent", "green")
					load()
				end)
			end)
		end)
	end

	local function checkout()
		if not clone then
			return toast.show("No local clone of " .. ref.path .. "; open nvim inside one", "yellow")
		end
		local function ready(path)
			busy(nil)
			worktree(path)
			toast.show("✓  " .. branch .. " in " .. vim.fn.fnamemodify(path, ":~"), "green")
		end
		local function fail(what, res)
			busy(nil)
			toast.show("✗  " .. what .. ": " .. (vim.trim(res.stderr or ""):gsub("\n.*", "")), "red")
		end
		busy("checking out " .. branch)
		local existing = worktree_of(clone, branch)
		if existing then
			return track(T.job({ "git", "-C", existing, "fetch", "origin", pr_ref(ref) }, function(out, res)
				if not out then
					return fail("fetch", res)
				end
				track(T.job({ "git", "-C", existing, "merge", "--ff-only", "FETCH_HEAD" }, function(o2, r2)
					if not o2 then
						return fail("update", r2)
					end
					ready(existing)
				end))
			end))
		end
		track(T.job({ "git", "-C", clone, "fetch", "origin", "+" .. pr_ref(ref) .. ":refs/heads/" .. branch }, function(out, res)
			if not out then
				return fail("fetch", res)
			end
			track(T.job({ "wt", "-C", clone, "switch", branch, "--no-cd", "--yes", "--format=json" }, function(o2, r2)
				local v = T.decode(o2 or r2.stdout)
				if not (v and v.path) then
					return fail("wt switch", r2)
				end
				ready(v.path)
			end))
		end))
	end

	local function open_file()
		local row = rows()[cursor()]
		local f = file()
		if not (row and row.kind == "line" and f) then
			return
		end
		local root = worktree()
		if not root then
			local here = sh({ "git", "rev-parse", "--show-toplevel" })
			local head = here and sh({ "git", "-C", here, "rev-parse", "HEAD" })
			if not (head and pr() and head == pr().sha) then
				return toast.show("This checkout is not the PR head; w checks it out", "yellow")
			end
			root = here
		end
		local path = root .. "/" .. f.path
		if not vim.uv.fs_stat(path) then
			return toast.show("File is not in this checkout", "yellow")
		end
		win:close()
		vim.cmd.edit(vim.fn.fnameescape(path))
		pcall(vim.api.nvim_win_set_cursor, 0, { row.line.new or row.line.old, 0 })
		vim.cmd("normal! zz")
	end

	local function Header()
		return T.TopBar(
			m,
			ic(provider.icon),
			("%s #%d"):format(ref.path, ref.number),
			"mauve",
			m.inline(function()
				local p = pr()
				if not p then
					return m.inline("  loading", hl("Muted"))
				end
				return {
					m.inline("  " .. (p.title or ""), hl("btext")),
					m.inline("  " .. (p.author or ""), hl("sapphire")),
					m.inline(("  %s ← %s"):format(p.base or "", p.head or ""), hl("mauve")),
					m.inline(function()
						return worktree() and ("  " .. ic(0xe725) .. " " .. branch) or ""
					end, hl("green")),
				}
			end),
			m.inline(function()
				if busy() then
					return { m.loader({ name = "dots", style = hl("yellow") }), m.inline(" " .. busy(), hl("yellow")) }
				end
				local list = files()
				if not list then
					return ""
				end
				local adds, dels = 0, 0
				for _, f in ipairs(list) do
					adds, dels = adds + f.adds, dels + f.dels
				end
				return {
					m.inline(("  %d files "):format(#list), hl("Muted")),
					m.inline("+" .. adds, hl("bgreen")),
					m.inline(" -" .. dels, hl("bred")),
				}
			end)
		)
	end

	local function FileList()
		return m.block({
			width = 34,
			min_width = 0,
			height = function()
				return diff_rows() + 2
			end,
			border = "rounded",
			border_style = hl("CardBorder"),
			padding = { 0, 1 },
			overflow = "hidden",
			m.flex({
				justify = "between",
				m.inline({ m.inline(ic(0xf0219) .. " ", hl("blue")), m.inline("Files", hl("CardTitle")) }),
				m.inline(function()
					local n = 0
					for _ in pairs(viewed()) do
						n = n + 1
					end
					return n .. "/" .. #(files() or {}) .. " viewed"
				end, hl("Muted")),
			}),
			function()
				local out = {}
				local counts, mine = {}, {}
				for _, t in ipairs(threads()) do
					counts[t.path] = (counts[t.path] or 0) + 1
					mine[t.path] = mine[t.path] or t.draft
				end
				for n, f in ipairs(files() or {}) do
					local st = STATUS[f.status] or STATUS.M
					local on = n == fi()
					local dir, name = f.path:match("^(.*/)([^/]+)$")
					out[#out + 1] = m.button({
						width = "full",
						on_press = function()
							goto_file(n)
						end,
						style = on and hl("Sel") or nil,
						m.flex({
							gap = 1,
							m.inline(on and "▎" or " ", on and hl("SelBar") or nil),
							m.inline(st[1], hl("b" .. st[2])),
							m.block({
								grow = 1,
								basis = 0,
								min_width = 0,
								white_space = "nowrap",
								overflow_x = "hidden",
								text_overflow = "…",
								m.inline(dir or "", hl("Muted")),
								m.inline(
									name or f.path,
									viewed()[f.path] and hl("Done") or on and hl("btext") or hl("text")
								),
							}),
							counts[f.path] and m.inline(
								ic(0xf075) .. counts[f.path],
								mine[f.path] and hl("bmauve") or hl("Muted")
							) or nil,
							m.inline(
								viewed()[f.path] and "✓" or "○",
								viewed()[f.path] and hl("green") or hl("Muted")
							),
						}),
					})
				end
				return out
			end,
		})
	end

	local function Thread(t)
		local border = t.ai and hl("teal")
			or t.draft and hl("CommentBorder")
			or t.resolved and hl("CardBorder")
			or hl("sapphire")
		local tags = {}
		if t.resolved then
			tags[#tags + 1] = m.inline(" resolved ", hl("bggreen"))
		end
		if t.outdated then
			tags[#tags + 1] = m.inline(" outdated ", hl("bgyellow"))
		end
		if t.ai then
			tags[#tags + 1] = t.ai.status == "asking" and m.loader({ name = "dots", style = hl("teal") })
				or m.inline(t.ai.status == "done" and " p keep  X drop " or " X drop ", hl("KeyDim"))
		end
		local props = {
			margin_left = 14,
			margin_right = 2,
			border = "rounded",
			border_style = border,
			style = hl("Comment"),
			padding = { 0, 1 },
			overflow_x = "hidden",
		}
		if folded() then
			local root = t.items[1]
			props[1] = m.flex({
				gap = 1,
				white_space = "nowrap",
				m.inline(ic(0xf075) .. " " .. #t.items, hl("mauve")),
				m.inline(root.user, hl("bsapphire")),
				T.nowrap(m, (root.body:gsub("%s+", " ")), hl("text")),
				tags,
			})
			return m.block(props)
		end
		local w = body_width()
		for i, c in ipairs(t.items) do
			props[#props + 1] = m.flex({
				justify = "between",
				white_space = "nowrap",
				m.inline({
					m.inline(
						c.ai and (i == 1 and " ASK " or " " .. ic(0xf06a9) .. " ")
							or c.draft and " DRAFT "
							or (i == 1 and ic(0xf075) or ic(0xf112)) .. " ",
						c.ai and (i == 1 and hl("bgteal") or hl("teal")) or c.draft and hl("bgmauve") or hl("mauve")
					),
					m.inline(" " .. c.user, hl("bsapphire")),
					m.inline(c.created and ("  " .. T.ago(c.created)) or "", hl("Dim")),
					i == 1 and m.inline("  " .. label(t), hl("Muted")) or nil,
				}),
				i == 1 and m.inline(tags) or nil,
			})
			local fence = false
			for _, line in ipairs(wrap(c.body, w)) do
				local is_fence = line:match("^%s*```") ~= nil
				props[#props + 1] = m.block({
					white_space = "nowrap",
					overflow_x = "hidden",
					text_overflow = "…",
					m.inline(line == "" and " " or line, (is_fence or fence) and hl("green") or hl("text")),
				})
				if is_fence then
					fence = not fence
				end
			end
		end
		return m.block(props)
	end

	local function Row(item)
		local row = item()
		if row.kind == "gap" then
			return m.block(" ")
		elseif row.kind == "hunk" then
			return T.nowrap(m, {
				m.inline(" " .. row.hunk.header .. " ", hl("sky")),
				m.inline(row.hunk.context or "", hl("Muted")),
			})
		elseif row.kind == "thread" then
			return Thread(row.thread)
		end
		local l = row.line
		local id = row.id
		local function selected()
			local r = rows()[cursor()]
			return r and r.id == id
		end
		local function in_range()
			if not anchor() then
				return false
			end
			local lo, hi = range()
			local i = item().idx
			return i >= lo and i <= hi
		end
		local base = l.sign == "+" and hl("DiffAdd") or l.sign == "-" and hl("DiffDel") or nil
		local has, mine = #row.threads > 0, row.mine
		return m.flex({
			white_space = "nowrap",
			overflow_x = "hidden",
			style = function()
				if in_range() then
					return hl("Range")
				elseif selected() then
					return hl("Sel")
				end
				return base
			end,
			m.inline(function()
				return (selected() or in_range()) and "▎" or " "
			end, function()
				return in_range() and hl("RangeBar") or selected() and hl("SelBar") or nil
			end),
			m.inline(("%5s %5s"):format(l.old or "", l.new or ""), hl("Muted")),
			m.inline(has and (" " .. ic(0xf075)) or "  ", mine and hl("mauve") or hl("sapphire")),
			m.inline(
				" " .. l.sign .. " ",
				l.sign == "+" and hl("DiffAddSign") or l.sign == "-" and hl("DiffDelSign") or hl("Muted")
			),
			m.block({
				grow = 1,
				basis = 0,
				min_width = 0,
				overflow_x = "hidden",
				m.code({ l.text == "" and " " or l.text, lang = row.hunk.file.lang }),
			}),
		})
	end

	local function DiffPane()
		return m.block({
			grow = 1,
			basis = 0,
			min_width = 0,
			height = function()
				return diff_rows() + 2
			end,
			border = "rounded",
			border_style = hl("CardBorder"),
			overflow = "hidden",
			m.flex({
				justify = "between",
				padding = { 0, 1 },
				white_space = "nowrap",
				function()
					local f = file()
					if not f then
						return ""
					end
					local st = STATUS[f.status] or STATUS.M
					return T.nowrap(m, {
						m.inline(st[1] .. " ", hl("b" .. st[2])),
						m.inline(f.path, hl("btext")),
						m.inline(("  +%d -%d"):format(f.adds, f.dels), hl("Muted")),
					})
				end,
				m.inline(function()
					if anchor() then
						local lo, hi = range()
						local n = 0
						for i = lo, hi do
							n = n + ((rows()[i] and rows()[i].kind == "line") and 1 or 0)
						end
						return {
							m.inline(" VISUAL · " .. n .. " lines ", hl("bgblue")),
							m.inline("  c comment  s suggest", hl("Muted")),
						}
					end
					return {
						m.inline(" z ", hl("KeyDim")),
						m.inline(folded() and " unfold" or " fold", hl("Muted")),
						m.inline("  f ", hl("KeyDim")),
						m.inline(full() and " exit" or " fullscreen", hl("Muted")),
					}
				end),
			}),
			function()
				if err() then
					return m.block({ padding = { 1, 2 }, m.inline("✗ " .. err(), hl("red")) })
				end
				if not files() then
					return m.block({
						padding = { 1, 2 },
						m.loader({ name = "dots", style = hl("mauve") }),
						m.inline(" fetching diff", hl("Muted")),
					})
				end
				local f = file()
				if f and f.binary then
					return m.block({ padding = { 1, 2 }, m.inline("Binary file, nothing to show", hl("Muted")) })
				end
				return nil
			end,
			m.each(visible, Row, {
				key = function(r)
					return r.id
				end,
			}),
		})
	end

	view:render(m.block({
		position = "relative",
		overflow_x = "clip",
		Header(),
		function()
			return m.flex({ show_list() and FileList() or nil, DiffPane() })
		end,
		m.flex({
			justify = "between",
			padding = { 0, 1 },
			white_space = "nowrap",
			m.inline(function()
				local open, done = 0, 0
				for _, t in ipairs(threads()) do
					if not t.key:match("^draft:") and not t.ai then
						if t.resolved then
							done = done + 1
						else
							open = open + 1
						end
					end
				end
				return {
					m.inline(ic(0xf086) .. " " .. open .. " open", open > 0 and hl("sapphire") or hl("Muted")),
					m.inline("  " .. done .. " resolved  ", hl("Muted")),
					m.inline(
						#pending() .. " draft" .. (#pending() == 1 and "" or "s"),
						#pending() > 0 and hl("bmauve") or hl("Muted")
					),
				}
			end),
			m.button({
				on_press = submit,
				m.inline(function()
					return (" Submit review · %d "):format(#pending())
				end, hl("NavOn")),
				m.inline(" S ", hl("NavKeyOn")),
			}),
		}),
		T.Hints(m, {
			{ "v", "range" },
			{ "c", "comment" },
			{ "s", "suggest" },
			{ "r", "reply" },
			{ "gr", "resolve" },
			{ "a", "ask AI" },
			{ "Q", "hand off" },
			{ "]c", "thread" },
			{ "↵", "read" },
			{ "t", "list" },
			{ "x", "viewed" },
			{ "w", "worktree" },
		}),
		toast.view(),
	}))

	load()

	local function map(lhs, fn)
		win:map("n", lhs, fn, { nowait = true })
	end
	local keys = {
		j = function()
			move(1)
		end,
		k = function()
			move(-1)
		end,
		["<Down>"] = function()
			move(1)
		end,
		["<Up>"] = function()
			move(-1)
		end,
		["<C-d>"] = function()
			move(math.floor(diff_rows() / 2))
		end,
		["<C-u>"] = function()
			move(-math.floor(diff_rows() / 2))
		end,
		gg = function()
			set_cursor(first_line(1, 1))
		end,
		G = function()
			set_cursor(first_line(#rows(), -1))
		end,
		["]h"] = function()
			next_hunk(1)
		end,
		["[h"] = function()
			next_hunk(-1)
		end,
		["]c"] = function()
			next_thread(1)
		end,
		["[c"] = function()
			next_thread(-1)
		end,
		["]f"] = function()
			goto_file(fi() + 1)
		end,
		["[f"] = function()
			goto_file(fi() - 1)
		end,
		["<Tab>"] = function()
			goto_file(fi() + 1)
		end,
		["<S-Tab>"] = function()
			goto_file(fi() - 1)
		end,
		x = function()
			local f = file()
			if f then
				local v = vim.deepcopy(viewed())
				v[f.path] = not v[f.path] or nil
				viewed(v)
				if v[f.path] then
					goto_file(fi() + 1)
				end
			end
		end,
		v = function()
			anchor(anchor() == nil and cursor() or nil)
		end,
		V = function()
			anchor(anchor() == nil and cursor() or nil)
		end,
		["<Esc>"] = function()
			if anchor() then
				anchor(nil)
			else
				full(false)
			end
		end,
		c = function()
			comment()
		end,
		s = suggest,
		r = reply,
		["<CR>"] = read_thread,
		t = pick_thread,
		z = function()
			folded(not folded())
			ensure_visible()
		end,
		D = delete_draft,
		gr = resolve,
		S = submit,
		i = function()
			local p = pr()
			if p then
				reader(("#%d %s"):format(ref.number, p.title or ""), p.body or "")
			end
		end,
		f = function()
			full(not full())
			ensure_visible()
		end,
		o = open_file,
		w = checkout,
		gx = function()
			local p = pr()
			if p then
				vim.ui.open(p.url)
			end
		end,
		R = load,
		a = ask_agent,
		p = promote,
		X = function()
			if not dismiss_ai() then
				toast.show("No agent answer on this line", "yellow")
			end
		end,
		gA = function()
			A.pick(vim.fn.getcwd(), function(a, e)
				if a then
					toast.show(ic(0xf06a9) .. "  Asking " .. a.name, "teal")
				elseif e then
					toast.show("✗  " .. e, "red")
				end
			end)
		end,
		Q = handoff,
		q = function()
			win:close()
		end,
	}
	for lhs, fn in pairs(keys) do
		map(lhs, fn)
	end
	win:on("WinClosed", function()
		toast.close()
		for _, h in ipairs(handles) do
			pcall(h.kill, h, 15)
		end
		current = nil
	end, { win = true })
	return view
end

function M.pick()
	T.setup()
	vim.notify("PRReview: fetching pull requests…")
	F.list_all(function(list, errs)
		for _, e in ipairs(errs) do
			vim.notify("PRReview: " .. e, vim.log.levels.WARN)
		end
		if #list == 0 then
			return vim.notify("PRReview: no open pull requests", vim.log.levels.WARN)
		end
		local items = {}
		for _, p in ipairs(list) do
			local provider = F.get(p.ref)
			local name = p.ref.path:match("[^/]+$") or p.ref.path
			items[#items + 1] = {
				label = p.title or "",
				keywords = p.ref.forge .. " " .. p.ref.path .. " " .. p.ref.number,
				prefix = {
					{ ic(provider.icon) .. " ", hl(provider.color) },
					{ ("%-22s"):format(name:sub(1, 22)), hl("sapphire") },
					{ ("#%-4d "):format(p.ref.number), hl("Muted") },
				},
				suffix = { { p.author .. " " .. T.ago(p.updated), hl("Dim") } },
				value = p.ref,
			}
		end
		Mochi.picker({
			title = " " .. ic(0xf407) .. " Review a pull request ",
			items = items,
			width = 0.7,
			dim = 0.5,
			on_select = function(v)
				vim.schedule(function()
					M.open(v)
				end)
			end,
		})
	end)
end

local function origin()
	local url = vim.trim(vim.fn.system({ "git", "remote", "get-url", "origin" }))
	return vim.v.shell_error == 0 and F.from_remote(url) or nil
end

function M.command(args)
	args = vim.trim(args or "")
	local ref = F.from_url(args)
	if ref then
		return M.open(ref)
	end
	local path, num = args:match("^([^#%s]+/[^#%s]+)#(%d+)$")
	if path then
		local o = origin() or { forge = "forgejo", host = T.FORGEJO }
		return M.open({ forge = o.forge, host = o.host, path = path, number = tonumber(num) })
	end
	num = args:match("^#?(%d+)$")
	if num then
		local o = origin()
		if o then
			o.number = tonumber(num)
			return M.open(o)
		end
	end
	M.pick()
end

return M
