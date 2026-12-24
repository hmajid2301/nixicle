local m = require("mochi")
local T = require("ui.theme")
local V = require("ui.review_view")
local D = require("ui.diff")
local A = require("ui.agent_pick")

local ic = T.ic
local hl = T.hl

local M = {}

local MAX_LINES = 4000
local store = {}

local function git(root, args, input)
	local cmd = vim.list_extend({ "git", "-C", root, "-c", "core.quotepath=off" }, args)
	local res = vim.system(cmd, { text = true, stdin = input }):wait()
	return res.code == 0, res.stdout or "", vim.trim(res.stderr or "")
end

local function untracked_file(root, path)
	local fd = io.open(root .. "/" .. path, "rb")
	if not fd then
		return nil
	end
	local data = fd:read(MAX_LINES * 200) or ""
	fd:close()
	local file = { path = path, status = "?", untracked = true, header = {}, hunks = {}, adds = 0, dels = 0 }
	if data:find("\0", 1, true) then
		file.binary = true
		return file
	end
	local hunk = { header = "@@ new file @@", context = "untracked", raw = {}, lines = {}, file = file }
	hunk.key = path .. hunk.header
	local n = 0
	for line in (data:gsub("\n$", "") .. "\n"):gmatch("(.-)\n") do
		n = n + 1
		if n > MAX_LINES then
			break
		end
		hunk.lines[#hunk.lines + 1] = { sign = "+", text = line, new = n }
	end
	file.adds = #hunk.lines
	file.hunks[1] = hunk
	return file
end

local function load(root)
	local _, diff = git(root, {
		"diff",
		"--no-color",
		"--no-ext-diff",
		"--src-prefix=a/",
		"--dst-prefix=b/",
		"-U3",
	})
	local files = D.parse(diff)
	local _, others = git(root, { "ls-files", "--others", "--exclude-standard", "-z" })
	for path in others:gmatch("[^%z]+") do
		local f = untracked_file(root, path)
		if f then
			files[#files + 1] = f
		end
	end
	for _, f in ipairs(files) do
		f.lang = D.lang_for(f.path)
		local seen = {}
		for _, h in ipairs(f.hunks) do
			local body = {}
			for _, l in ipairs(h.lines) do
				if l.sign ~= " " then
					body[#body + 1] = l.sign .. l.text
				end
			end
			local k = f.path .. ":" .. vim.fn.sha256(table.concat(body, "\n")):sub(1, 16)
			seen[k] = (seen[k] or 0) + 1
			h.key = seen[k] > 1 and (k .. ":" .. seen[k]) or k
		end
		local total = 0
		for _, h in ipairs(f.hunks) do
			total = total + #h.lines
			if total > MAX_LINES then
				h.lines = vim.list_slice(h.lines, 1, math.max(0, #h.lines - (total - MAX_LINES)))
				f.truncated = true
			end
		end
	end
	local _, staged = git(root, { "diff", "--cached", "--name-only" })
	local n = 0
	for _ in staged:gmatch("[^\n]+") do
		n = n + 1
	end
	return files, n
end

local function line_no(l)
	return l.new or l.old or 0
end

local function markdown(root, files, state)
	local _, branch = git(root, { "branch", "--show-current" })
	local out = {
		("# Code review: %s (%s)"):format(vim.fs.basename(root), vim.trim(branch)),
		"",
		os.date("%Y-%m-%d %H:%M"),
		"",
	}
	local by_file = {}
	for _, c in ipairs(state.comments) do
		by_file[c.path] = by_file[c.path] or {}
		table.insert(by_file[c.path], c)
	end
	for _, f in ipairs(files) do
		for _, c in ipairs(by_file[f.path] or {}) do
			vim.list_extend(out, {
				("## %s:%s"):format(c.path, c.label),
				"",
				"```" .. (f.lang or ""),
			})
			vim.list_extend(out, c.code)
			vim.list_extend(out, { "```", "", c.text, "" })
		end
	end
	for path, list in pairs(by_file) do
		local seen = false
		for _, f in ipairs(files) do
			seen = seen or f.path == path
		end
		if not seen then
			for _, c in ipairs(list) do
				vim.list_extend(out, { ("## %s:%s"):format(c.path, c.label), "", c.text, "" })
			end
		end
	end
	local rejected = {}
	for _, f in ipairs(files) do
		for _, h in ipairs(f.hunks) do
			if state.marks[h.key] == "rejected" then
				rejected[#rejected + 1] = ("- %s %s %s"):format(f.path, h.header, h.context or "")
			end
		end
	end
	if #rejected > 0 then
		vim.list_extend(out, { "## Rejected changes", "" })
		vim.list_extend(out, rejected)
		out[#out + 1] = ""
	end
	return table.concat(out, "\n")
end

function M.notes(files, state)
	local out = {}
	for _, c in ipairs(state.comments) do
		out[#out + 1] = {
			path = c.path,
			line = c.no,
			side = c.sign == "-" and "old" or "new",
			text = c.label == tostring(c.no) and c.text or ("Lines %s: %s"):format(c.label, c.text),
		}
	end
	for _, f in ipairs(files) do
		for _, h in ipairs(f.hunks) do
			if state.marks[h.key] == "rejected" then
				for _, l in ipairs(h.lines) do
					if l.sign ~= " " then
						out[#out + 1] = {
							path = f.path,
							line = line_no(l),
							side = l.sign == "-" and "old" or "new",
							text = "Rejected: undo this hunk.",
						}
						break
					end
				end
			end
		end
	end
	return out
end

function M.open(opts)
	opts = opts or {}
	local ok_root, root_out = git(opts.cwd or vim.fn.getcwd(), { "rev-parse", "--show-toplevel" })
	if not ok_root then
		vim.notify("Review: not inside a git repository", vim.log.levels.WARN)
		return
	end
	local root = vim.trim(root_out)
	local _, gitdir = git(root, { "rev-parse", "--absolute-git-dir" })
	local review_file = vim.trim(gitdir) .. "/agent-review.md"
	store[root] = store[root] or { marks = {}, comments = {}, next_id = 1, file = 1 }
	local state = store[root]

	local view, win = V.open()
	if not view then
		return
	end

	local files = m.signal({})
	local staged = m.signal(0)
	local fi = m.signal(1)
	local cursor = m.signal(1)
	local anchor = m.signal(nil)
	local scroll = m.signal(1)
	local marks = m.signal(state.marks)
	local comments = m.signal(state.comments)
	local full = m.signal(false)
	local toast = m.signal(nil)
	local toast_timer
	local _, branch_out = git(root, { "branch", "--show-current" })
	local branch = vim.trim(branch_out)

	local function flash(msg, kind)
		toast({ msg, kind or "green" })
		toast_timer = toast_timer or assert(vim.uv.new_timer())
		toast_timer:stop()
		toast_timer:start(
			2500,
			0,
			vim.schedule_wrap(function()
				toast(nil)
			end)
		)
	end

	local function file()
		return files()[fi()]
	end

	local function save()
		state.marks = marks()
		state.comments = comments()
		if #state.comments == 0 then
			os.remove(review_file)
			return
		end
		local fd = io.open(review_file, "w")
		if fd then
			fd:write(markdown(root, files(), state))
			fd:close()
		end
	end

	local rows = m.memo(function()
		local f = file()
		local out = {}
		if not f then
			return out
		end
		local diff = {}
		for hi, h in ipairs(f.hunks) do
			if hi > 1 then
				diff[#diff + 1] = { kind = "gap", id = h.key .. ":gap" }
			end
			diff[#diff + 1] = { kind = "hunk", id = h.key, hunk = h }
			for li, l in ipairs(h.lines) do
				diff[#diff + 1] = { kind = "line", id = h.key .. ":" .. li, hunk = h, line = l }
			end
		end
		local at = {}
		for _, c in ipairs(comments()) do
			if c.path == f.path then
				local best, dist = 0, math.huge
				for i, r in ipairs(diff) do
					if r.kind == "line" and r.line.sign == c.sign and r.line.text == c.line_text then
						local d = math.abs(line_no(r.line) - c.no)
						if d < dist then
							best, dist = i, d
						end
					end
				end
				at[best] = at[best] or {}
				table.insert(at[best], c)
			end
		end
		local function attach(i)
			for _, c in ipairs(at[i] or {}) do
				out[#out + 1] = { kind = "comment", id = "c" .. c.id, comment = c, outdated = i == 0 }
			end
		end
		attach(0)
		for i, r in ipairs(diff) do
			out[#out + 1] = r
			attach(i)
		end
		for i, r in ipairs(out) do
			r.idx = i
		end
		return out
	end)

	local function height_of(row)
		return row.kind == "comment" and 3 or 1
	end

	local function body_rows()
		return math.max(4, view:rows() - 5)
	end

	local function diff_rows()
		return body_rows() - 2
	end

	local visible = m.memo(function()
		local list, out, used = rows(), {}, 0
		local avail = diff_rows()
		for i = scroll(), #list do
			local h = height_of(list[i])
			if used + h > avail then
				break
			end
			used = used + h
			out[#out + 1] = list[i]
		end
		return out
	end)

	local function ensure_visible()
		local list = rows()
		local c, s = cursor(), scroll()
		local avail = diff_rows()
		if c < s then
			s = c
			while s > 1 and list[s - 1].kind ~= "line" and list[s - 1].kind ~= "comment" do
				s = s - 1
			end
		end
		local function span(from)
			local used = 0
			for i = from, math.min(#list, c + 1) do
				used = used + height_of(list[i])
			end
			return used
		end
		while s < c and span(s) > avail do
			s = s + 1
		end
		scroll(s)
	end

	local function first_line(from, dir)
		local list = rows()
		local i = from
		while list[i] and list[i].kind ~= "line" do
			i = i + dir
		end
		return list[i] and i or nil
	end

	local function set_cursor(i)
		if i then
			cursor(i)
			ensure_visible()
		end
	end

	local function move(d)
		local list = rows()
		local i = cursor()
		local steps = math.abs(d)
		local dir = d > 0 and 1 or -1
		local last = i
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

	local function goto_file(n)
		local list = files()
		if #list == 0 then
			return
		end
		fi(((n - 1) % #list) + 1)
		state.file = fi()
		anchor(nil)
		scroll(1)
		cursor(first_line(1, 1) or 1)
		ensure_visible()
	end

	local function hunk_at()
		local row = rows()[cursor()]
		return row and row.hunk
	end

	local function next_hunk(dir, pending_only)
		local list = rows()
		local cur = hunk_at()
		local i = cursor() + dir
		while list[i] do
			local r = list[i]
			if r.kind == "hunk" and r.hunk ~= cur and (not pending_only or not marks()[r.hunk.key]) then
				return set_cursor(first_line(i, 1))
			end
			i = i + dir
		end
		if dir < 0 and cur then
			for j, r in ipairs(list) do
				if r.kind == "hunk" and r.hunk == cur then
					return set_cursor(first_line(j, 1))
				end
			end
		end
		return false
	end

	local function next_pending()
		if next_hunk(1, true) ~= false then
			return
		end
		local list = files()
		for k = 1, #list do
			local n = (fi() - 1 + k) % #list + 1
			for _, h in ipairs(list[n].hunks) do
				if not marks()[h.key] then
					goto_file(n)
					for i, r in ipairs(rows()) do
						if r.kind == "hunk" and r.hunk == h then
							return set_cursor(first_line(i, 1))
						end
					end
				end
			end
		end
	end

	local function mark(value)
		local h = hunk_at()
		if not h then
			return
		end
		local next_marks = vim.deepcopy(marks())
		next_marks[h.key] = value
		marks(next_marks)
		save()
		if value then
			next_pending()
		end
	end

	local function totals()
		local total, acc, rej = 0, 0, 0
		local mk = marks()
		for _, f in ipairs(files()) do
			for _, h in ipairs(f.hunks) do
				total = total + 1
				if mk[h.key] == "accepted" then
					acc = acc + 1
				elseif mk[h.key] == "rejected" then
					rej = rej + 1
				end
			end
		end
		return total, acc, rej
	end

	local function reload()
		local list, n = load(root)
		files(list)
		staged(n)
		local keep = {}
		for _, f in ipairs(list) do
			for _, h in ipairs(f.hunks) do
				keep[h.key] = marks()[h.key]
			end
		end
		marks(keep)
		goto_file(math.min(state.file or 1, math.max(1, #list)))
		save()
	end

	local function apply()
		local applied, errors = 0, {}
		local mk = marks()
		for _, f in ipairs(files()) do
			local acc, rej = {}, {}
			for _, h in ipairs(f.hunks) do
				if mk[h.key] == "accepted" then
					acc[#acc + 1] = h
				elseif mk[h.key] == "rejected" then
					rej[#rej + 1] = h
				end
			end
			if f.untracked then
				if #acc > 0 then
					local ok, _, err = git(root, { "add", "--", f.path })
					applied = applied + (ok and 1 or 0)
					if not ok then
						errors[#errors + 1] = err
					end
				elseif #rej > 0 then
					if vim.fn.confirm(("Delete untracked %s?"):format(f.path), "&Yes\n&No", 2) == 1 then
						os.remove(root .. "/" .. f.path)
						applied = applied + 1
					end
				end
			else
				local function patch(list)
					local out = vim.list_slice(f.header)
					for _, h in ipairs(list) do
						vim.list_extend(out, h.raw)
					end
					return table.concat(out, "\n") .. "\n"
				end
				if #acc > 0 then
					local ok, _, err = git(root, { "apply", "--cached", "--recount", "-" }, patch(acc))
					applied = applied + (ok and #acc or 0)
					if not ok then
						errors[#errors + 1] = f.path .. ": " .. err
					end
				end
				if #rej > 0 then
					local ok, _, err = git(root, { "apply", "-R", "--recount", "-" }, patch(rej))
					applied = applied + (ok and #rej or 0)
					if not ok then
						errors[#errors + 1] = f.path .. ": " .. err
					end
				end
			end
		end
		save()
		reload()
		if #errors > 0 then
			flash("✗  " .. errors[1]:gsub("\n.*", ""), "red")
		elseif applied == 0 then
			flash("Nothing marked yet: y accept, n reject", "yellow")
		else
			flash(("✓  Applied %d change%s"):format(applied, applied == 1 and "" or "s"), "green")
		end
	end

	local function range()
		local a = anchor() or cursor()
		return math.min(a, cursor()), math.max(a, cursor())
	end

	local function comment_popup()
		local f = file()
		local lo, hi = range()
		local list = rows()
		local first, last, code = nil, nil, {}
		local last_line
		for i = lo, hi do
			local r = list[i]
			if r and r.kind == "line" then
				first = first or line_no(r.line)
				last = line_no(r.line)
				last_line = r.line
				code[#code + 1] = r.line.sign .. r.line.text
			end
		end
		if not last_line then
			return
		end
		local label = first == last and tostring(first) or (first .. "-" .. last)
		local value = m.signal("")
		local width = math.min(80, vim.o.columns - 6)
		local preview = vim.list_slice(code, 1, 4)
		local pop = Mochi.window({
			position = "float",
			relative = "editor",
			width = width,
			height = #preview + 5,
			border = "rounded",
			title = " " .. ic(0xf075) .. " Comment on " .. f.path .. ":" .. label .. " ",
			title_pos = "center",
			enter = true,
			minimal = true,
			dim = 0.5,
			zindex = 80,
		})
		local pview = Mochi.view(pop, { hide_cursor = true, press_key = false })
		local closed = false
		local function close()
			if closed then
				return
			end
			closed = true
			vim.cmd.stopinsert()
			pview:destroy()
			pop:close()
		end
		pop:on("WinClosed", function()
			closed = true
			pview:destroy()
		end, { win = true })
		local function submit(text)
			text = vim.trim(text or "")
			if text ~= "" then
				local list2 = vim.list_slice(comments())
				list2[#list2 + 1] = {
					id = state.next_id,
					path = f.path,
					sign = last_line.sign,
					line_text = last_line.text,
					no = last,
					label = label,
					code = code,
					text = text,
				}
				state.next_id = state.next_id + 1
				comments(list2)
				anchor(nil)
				save()
				flash(ic(0xf075) .. "  Comment on " .. label, "mauve")
			end
			close()
			ensure_visible()
		end
		local code_rows = {}
		for i, l in ipairs(preview) do
			local sign = l:sub(1, 1)
			code_rows[i] = m.flex({
				white_space = "nowrap",
				overflow_x = "hidden",
				style = sign == "+" and hl("DiffAdd") or sign == "-" and hl("DiffDel") or nil,
				m.inline(" " .. sign .. " ", sign == "+" and hl("green") or sign == "-" and hl("red") or hl("Muted")),
				m.code({ l:sub(2), lang = f.lang }),
			})
		end
		pview:render(m.block({
			padding = { 0, 1 },
			code_rows,
			m.input({
				value = value,
				margin_top = 1,
				placeholder = "What should the agent change?",
				auto_focus = true,
				esc = "blur",
				border = "rounded",
				border_style = hl("CardBorder"),
				focus_border_style = hl("CommentBorder"),
				on_submit = submit,
				on_cancel = close,
			}),
		}))
		pop:map("n", "q", close)
		pop:map("n", "<Esc>", close)
		pop:map("n", "<CR>", function()
			submit(value())
		end)
	end

	local function delete_comment()
		local list = rows()
		local i = cursor()
		if not list[i] then
			return
		end
		local drop = {}
		while list[i + 1] and list[i + 1].kind == "comment" do
			i = i + 1
			drop[list[i].comment] = true
		end
		if next(drop) == nil then
			for _, r in ipairs(list) do
				if r.outdated then
					drop[r.comment] = true
				end
			end
		end
		local keep, removed = {}, 0
		for _, c in ipairs(comments()) do
			if drop[c] then
				removed = removed + 1
			else
				keep[#keep + 1] = c
			end
		end
		if removed > 0 then
			comments(keep)
			save()
			flash("Removed " .. removed .. " comment" .. (removed == 1 and "" or "s"), "yellow")
		end
	end

	local function target()
		local row = rows()[cursor()]
		local f = file()
		if not (row and f and row.line) then
			return
		end
		local l = row.line
		if not l.new then
			for _, other in ipairs(row.hunk.lines) do
				if other.new and other.old and l.old and other.old > l.old then
					return f, other.new
				end
			end
			local _, ns = row.hunk.header:match("%-(%d+),?%d* %+(%d+)")
			return f, tonumber(ns) or 1
		end
		return f, l.new
	end

	local function open_real()
		local f, lnum = target()
		if not f or f.status == "D" then
			return
		end
		win:close()
		vim.cmd.edit(vim.fn.fnameescape(root .. "/" .. f.path))
		pcall(vim.api.nvim_win_set_cursor, 0, { lnum, 0 })
		vim.cmd("normal! zz")
	end

	local function peek()
		local f, lnum = target()
		if not f or f.status == "D" then
			return
		end
		local w = math.floor(vim.o.columns * 0.8)
		local h = math.floor(vim.o.lines * 0.75)
		local scratch = vim.api.nvim_create_buf(false, true)
		vim.bo[scratch].bufhidden = "wipe"
		local fw = vim.api.nvim_open_win(scratch, true, {
			relative = "editor",
			width = w,
			height = h,
			row = math.floor((vim.o.lines - h) / 2) - 1,
			col = math.floor((vim.o.columns - w) / 2),
			border = "rounded",
			title = " " .. f.path .. "  ·  q back ",
			title_pos = "center",
			zindex = 70,
		})
		vim.cmd.edit(vim.fn.fnameescape(root .. "/" .. f.path))
		pcall(vim.api.nvim_win_set_cursor, fw, { lnum, 0 })
		vim.cmd("normal! zz")
		local buf = vim.api.nvim_get_current_buf()
		local had_q = vim.fn.maparg("q", "n", false, true).buffer == 1
		if not had_q then
			vim.keymap.set("n", "q", function()
				pcall(vim.api.nvim_win_close, fw, false)
			end, { buffer = buf, nowait = true, desc = "Back to review" })
		end
		vim.api.nvim_create_autocmd("WinClosed", {
			pattern = tostring(fw),
			once = true,
			callback = function()
				if not had_q and vim.api.nvim_buf_is_valid(buf) then
					pcall(vim.keymap.del, "n", "q", { buffer = buf })
				end
				vim.schedule(function()
					if win:valid() then
						vim.api.nvim_set_current_win(win.win)
					end
				end)
			end,
		})
	end

	local function yank()
		local md = markdown(root, files(), { marks = marks(), comments = comments() })
		vim.fn.setreg("+", md)
		vim.fn.setreg('"', md)
		flash("✓  Review copied (" .. #comments() .. " comments)", "green")
	end

	local function send()
		local _, _, rej = totals()
		if #comments() == 0 and rej == 0 then
			return flash("Nothing to send: c comment, n reject", "yellow")
		end
		local notes = M.notes(files(), { marks = marks(), comments = comments() })
		A.with(root, function(a)
			A.review(a, notes, function(ok, e)
				if not win:valid() then
					return
				end
				if not ok then
					return flash("✗  " .. (e ~= "" and e or "review send failed"), "red")
				end
				flash(ic(0xf06a9) .. "  Sent " .. #notes .. " notes to " .. a.name .. ", R reloads", "teal")
			end)
		end, function(e)
			flash("✗  " .. e, "red")
		end)
	end

	local function Badge(h)
		return m.inline(function()
			local s = marks()[h.key]
			if s == "accepted" then
				return m.inline(" " .. ic(0xf00c) .. " ACCEPTED ", hl("bggreen"))
			elseif s == "rejected" then
				return m.inline(" " .. ic(0xf00d) .. " REJECTED ", hl("bgred"))
			end
			return m.inline(" PENDING ", hl("KeyDim"))
		end)
	end

	local function comment_row(row)
		local c = row.comment
		return m.block({
			margin_left = 12,
			margin_right = 2,
			border = "rounded",
			border_style = hl("CommentBorder"),
			style = hl("Comment"),
			padding = { 0, 1 },
			white_space = "nowrap",
			overflow_x = "hidden",
			text_overflow = "…",
			m.inline(ic(0xf075) .. " " .. c.label .. "  ", hl("bmauve")),
			row.outdated and m.inline("outdated  ", hl("yellow")) or "",
			m.inline(c.text, hl("text")),
		})
	end

	local function Header()
		return m.flex({
			justify = "between",
			style = hl("Card"),
			padding = { 0, 1 },
			white_space = "nowrap",
			m.block({
				grow = 1,
				basis = 0,
				min_width = 0,
				white_space = "nowrap",
				overflow_x = "hidden",
				text_overflow = "…",
				m.inline(" " .. ic(0xf06a9) .. " Review · Working Tree ", hl("bgmauve")),
				m.inline("  " .. vim.fs.basename(root), hl("btext")),
				m.inline("  " .. ic(0xe725) .. " " .. branch, hl("mauve")),
				m.inline(function()
					return staged() > 0 and ("   " .. staged() .. " staged") or ""
				end, hl("green")),
			}),
			m.inline(function()
				local a, d = 0, 0
				for _, f in ipairs(files()) do
					a, d = a + f.adds, d + f.dels
				end
				return {
					m.inline(#files() .. " files ", hl("Muted")),
					m.inline("+" .. a, hl("bgreen")),
					m.inline(" -" .. d, hl("bred")),
				}
			end),
		})
	end

	local function Footer()
		return m.block({
			m.flex({
				justify = "between",
				padding = { 0, 1 },
				gap = 2,
				white_space = "nowrap",
				m.inline(function()
					local total, acc, rej = totals()
					local done = acc + rej
					return {
						m.progress({
							value = total > 0 and done / total or 0,
							width = 16,
							style = hl("green"),
							track = hl("Track"),
						}),
						m.inline(("  %d of %d reviewed   "):format(done, total), hl("text")),
						m.inline("✓ " .. acc .. "  ", hl("green")),
						m.inline("✗ " .. rej .. "  ", hl("red")),
						m.inline("○ " .. (total - done), hl("Muted")),
						m.inline(function()
							return #comments() > 0 and ("   " .. ic(0xf075) .. " " .. #comments()) or ""
						end, hl("mauve")),
					}
				end),
				m.flex({
					gap = 2,
					m.button({
						on_press = function()
							for _, f in ipairs(files()) do
								for _, h in ipairs(f.hunks) do
									if not marks()[h.key] then
										marks()[h.key] = "accepted"
									end
								end
							end
							marks(vim.deepcopy(marks()))
							save()
						end,
						m.inline(" Accept all ", hl("KeyDim")),
						m.inline(" A ", hl("Key")),
					}),
					m.button({
						on_press = apply,
						m.inline(function()
							local _, acc, rej = totals()
							return (" Apply %d ✓ %d ✗ "):format(acc, rej)
						end, hl("NavOn")),
						m.inline(" W ", hl("NavKeyOn")),
					}),
				}),
			}),
			m.flex({
				justify = "center",
				white_space = "nowrap",
				overflow_x = "hidden",
				function()
					local keys = {
						{ "y/n", "accept/reject" },
						{ "u", "undo" },
						{ "v", "select" },
						{ "c", "comment" },
						{ "K", "peek (LSP)" },
						{ "o", "open" },
						{ "]h/]f", "next" },
						{ "Y", "copy review" },
						{ "Q", "send to agent" },
					}
					local out = {}
					for _, k in ipairs(keys) do
						out[#out + 1] = m.inline(" " .. k[1] .. " ", hl("KeyDim"))
						out[#out + 1] = m.inline(" " .. k[2] .. "  ", hl("Muted"))
					end
					return out
				end,
			}),
		})
	end

	V.render(view, {
		header = Header(),
		footer = { Footer() },
		height = body_rows,
		show_list = function()
			return #files() > 0 and not full() and view:columns() >= 100
		end,
		files = files,
		file = file,
		file_index = fi,
		goto_file = goto_file,
		file_summary = function()
			return #files() .. " changed"
		end,
		file_status = function(f)
			local done = 0
			for _, h in ipairs(f.hunks) do
				done = done + (marks()[h.key] and 1 or 0)
			end
			return {
				done = #f.hunks > 0 and done == #f.hunks,
				partial = done > 0,
				details = m.flex({
					padding_left = 4,
					gap = 1,
					m.inline("+" .. f.adds, hl("green")),
					m.inline("-" .. f.dels, hl("red")),
					m.inline(#f.hunks .. " hunks", hl("Dim")),
				}),
			}
		end,
		visible = visible,
		rows = rows,
		cursor_row = function()
			return rows()[cursor()]
		end,
		range = function()
			if anchor() then
				return range()
			end
		end,
		special_row = comment_row,
		hunk_badge = Badge,
		dim_line = function(row)
			return marks()[row.hunk.key] == "rejected"
		end,
		selection_hint = "c comment",
		diff_hints = function()
			return { m.inline(" f ", hl("KeyDim")), m.inline(full() and " exit" or " fullscreen", hl("Muted")) }
		end,
		notice = function()
			if #files() == 0 then
				return m.block({ padding = { 1, 2 }, m.inline("No changes to review", hl("Muted")) })
			end
		end,
		toast = m.show(function()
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
				m.inline(toast()[1], hl("b" .. toast()[2])),
			})
		end),
	})

	reload()

	local actions = {}
	local function map(lhs, fn)
		actions[lhs] = fn
	end
	map("y", function()
		mark("accepted")
	end)
	map("n", function()
		mark("rejected")
	end)
	map("u", function()
		mark(nil)
	end)
	map("A", function()
		for _, f in ipairs(files()) do
			for _, h in ipairs(f.hunks) do
				if not marks()[h.key] then
					marks()[h.key] = "accepted"
				end
			end
		end
		marks(vim.deepcopy(marks()))
		save()
	end)
	map("v", function()
		anchor(anchor() == nil and cursor() or nil)
	end)
	map("V", function()
		anchor(anchor() == nil and cursor() or nil)
	end)
	map("c", comment_popup)
	map("D", delete_comment)
	map("<Esc>", function()
		if anchor() then
			anchor(nil)
		else
			full(false)
		end
	end)
	map("f", function()
		full(not full())
	end)
	map("K", peek)
	map("o", open_real)
	map("gd", open_real)
	map("<CR>", open_real)
	map("W", apply)
	map("Y", yank)
	map("Q", send)
	map("gA", function()
		A.pick(root, function(a, e)
			if a then
				flash(ic(0xf06a9) .. "  Sending to " .. a.name, "teal")
			elseif e then
				flash("✗  " .. e, "red")
			end
		end)
	end)
	map("R", reload)
	map("q", function()
		win:close()
	end)

	V.bind(win, {
		move = move,
		scroll = function(dir)
			move(dir * math.floor(diff_rows() / 2))
		end,
		edge = function(dir)
			set_cursor(first_line(dir == 1 and 1 or #rows(), dir))
		end,
		hunk = next_hunk,
		file = function(dir)
			goto_file(fi() + dir)
		end,
	}, actions)

	win:on("WinClosed", function()
		if toast_timer and not toast_timer:is_closing() then
			toast_timer:stop()
			toast_timer:close()
		end
	end, { win = true })
	return view
end

return M
