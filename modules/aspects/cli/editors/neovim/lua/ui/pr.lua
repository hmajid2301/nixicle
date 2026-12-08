local m = require("mochi")
local T = require("ui.theme")
local D = require("ui.diff")

local ic = T.ic
local hl = T.hl

local M = {}

local EVENTS = {
	{ "Comment", "COMMENT" },
	{ "Approve", "APPROVED" },
	{ "Request changes", "REQUEST_CHANGES" },
}

local STATUS = {
	M = { "M", "yellow" },
	A = { "A", "green" },
	D = { "D", "red" },
	R = { "R", "blue" },
}

local drafts = {}

local function api(path, done)
	return T.forgejo("/api/v1" .. path, done)
end

local current

function M.open(opts)
	opts = opts or {}
	if not (opts.owner and opts.repo and opts.number) then
		return M.pick()
	end
	if current and current.win:valid() then
		return
	end
	local key = ("%s/%s#%d"):format(opts.owner, opts.repo, opts.number)
	local base = ("/repos/%s/%s/pulls/%d"):format(opts.owner, opts.repo, opts.number)
	drafts[key] = drafts[key] or { comments = {}, next_id = 1 }
	local state = drafts[key]

	T.setup()
	local view, win = T.screen({ press_key = false })
	vim.bo[win.buf].filetype = "nixpr"
	current = { win = win }

	local pr = m.signal(nil)
	local files = m.signal(nil)
	local remote = m.signal({})
	local pending = m.signal(state.comments)
	local err = m.signal(nil)
	local fi = m.signal(1)
	local cursor = m.signal(1)
	local scroll = m.signal(1)
	local full = m.signal(false)
	local viewed = m.signal({})
	local busy = m.signal(nil)
	local toast = T.toast(m)
	local handles = {}

	local function track(h)
		if h then
			handles[#handles + 1] = h
		end
	end

	local function file()
		return (files() or {})[fi()]
	end

	local rows = m.memo(function()
		local f = file()
		local out = {}
		if not f then
			return out
		end
		local notes = {}
		local function add(path, side, line, c)
			local k = path .. ":" .. side .. ":" .. line
			notes[k] = notes[k] or {}
			table.insert(notes[k], c)
		end
		for _, c in ipairs(remote()) do
			add(c.path, c.side, c.line, c)
		end
		for _, c in ipairs(pending()) do
			add(c.path, c.side, c.line, { draft = true, id = c.id, body = c.body, user = "you" })
		end
		for hi, h in ipairs(f.hunks) do
			if hi > 1 then
				out[#out + 1] = { kind = "gap" }
			end
			out[#out + 1] = { kind = "hunk", hunk = h }
			for _, l in ipairs(h.lines) do
				out[#out + 1] = { kind = "line", hunk = h, line = l }
				local side, n = l.new and "new" or "old", l.new or l.old
				for _, c in ipairs(notes[f.path .. ":" .. side .. ":" .. n] or {}) do
					out[#out + 1] = { kind = "note", note = c }
				end
			end
		end
		return out
	end)

	local function diff_rows()
		return math.max(4, view:rows() - 7)
	end

	local function ensure_visible()
		local c, s, h = cursor(), scroll(), diff_rows()
		if c < s then
			s = math.max(1, c - 1)
		elseif c >= s + h then
			s = c - h + 1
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

	local function goto_file(n)
		local list = files() or {}
		if #list == 0 then
			return
		end
		fi(((n - 1) % #list) + 1)
		scroll(1)
		cursor(first_line(1, 1) or 1)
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

	local function load_comments(reviews)
		local out, left = {}, 0
		for _, r in ipairs(reviews) do
			if (r.comments_count or 0) > 0 then
				left = left + 1
				track(api(("%s/reviews/%d/comments"):format(base, r.id), function(stdout)
					for _, c in ipairs(T.decode(stdout) or {}) do
						local pos = (c.position or 0) > 0 and c.position or nil
						out[#out + 1] = {
							path = c.path,
							side = pos and "new" or "old",
							line = pos or c.original_position or 0,
							body = c.body or "",
							user = c.user and c.user.login or "?",
							state = r.state,
						}
					end
					left = left - 1
					if left == 0 then
						remote(out)
					end
				end))
			end
		end
		if left == 0 then
			remote(out)
		end
	end

	local function load()
		err(nil)
		track(api(base, function(stdout, e)
			local p = T.decode(stdout)
			if not p then
				return err(e or "cannot load the pull request")
			end
			pr(p)
		end))
		track(api(base .. ".diff", function(stdout, e)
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
		track(api(base .. "/reviews", function(stdout)
			load_comments(T.decode(stdout) or {})
		end))
	end

	local function comment()
		local row = rows()[cursor()]
		local f = file()
		if not (row and row.kind == "line" and f) then
			return
		end
		local l = row.line
		local side, n = l.new and "new" or "old", l.new or l.old
		vim.ui.input({ prompt = ("Comment %s:%d: "):format(f.path, n) }, function(text)
			text = text and vim.trim(text)
			if not text or text == "" then
				return
			end
			local list = vim.list_slice(pending())
			list[#list + 1] = { id = state.next_id, path = f.path, side = side, line = n, body = text }
			state.next_id = state.next_id + 1
			state.comments = list
			pending(list)
			toast.show(ic(0xf075) .. "  Draft on " .. f.path:match("[^/]*$") .. ":" .. n, "mauve")
		end)
	end

	local function delete_draft()
		local f = file()
		local cur = rows()[cursor()]
		if not (cur and cur.kind == "line" and f) then
			return
		end
		local l = cur.line
		local side, n = l.new and "new" or "old", l.new or l.old
		local keep = {}
		for _, c in ipairs(pending()) do
			if not (c.path == f.path and c.side == side and c.line == n) then
				keep[#keep + 1] = c
			end
		end
		if #keep ~= #pending() then
			state.comments = keep
			pending(keep)
			toast.show("Removed draft", "yellow")
		end
	end

	local function submit()
		local p = pr()
		if not p then
			return
		end
		local labels = {}
		for _, e in ipairs(EVENTS) do
			labels[#labels + 1] = e[1]
		end
		vim.ui.select(labels, { prompt = ("Submit review (%d comments)"):format(#pending()) }, function(choice)
			if not choice then
				return
			end
			local event
			for _, e in ipairs(EVENTS) do
				if e[1] == choice then
					event = e[2]
				end
			end
			vim.ui.input({ prompt = "Review summary: " }, function(body)
				if body == nil then
					return
				end
				if event == "COMMENT" and vim.trim(body) == "" and #pending() == 0 then
					return toast.show("Nothing to send", "yellow")
				end
				local comments = {}
				for _, c in ipairs(pending()) do
					comments[#comments + 1] = {
						path = c.path,
						body = c.body,
						new_position = c.side == "new" and c.line or 0,
						old_position = c.side == "old" and c.line or 0,
					}
				end
				busy("submitting")
				track(T.forgejo(
					"/api/v1" .. base .. "/reviews",
					function(stdout, e)
						busy(nil)
						if not stdout then
							return toast.show("✗  " .. (e or "submit failed"), "red")
						end
						state.comments = {}
						pending({})
						toast.show("✓  " .. choice .. " sent", "green")
						load()
					end,
					true,
					{
						method = "POST",
						body = { event = event, body = body, commit_id = p.head and p.head.sha, comments = comments },
					}
				))
			end)
		end)
	end

	local function open_file()
		local row = rows()[cursor()]
		local f = file()
		if not (row and row.kind == "line" and f) then
			return
		end
		local root = vim.trim(vim.fn.system({ "git", "rev-parse", "--show-toplevel" }))
		local path = root .. "/" .. f.path
		if vim.v.shell_error ~= 0 or not vim.uv.fs_stat(path) then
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
			ic(0xf407),
			("%s #%d"):format(opts.repo, opts.number),
			"mauve",
			m.inline(function()
				local p = pr()
				if not p then
					return m.inline("  loading", hl("Muted"))
				end
				return {
					m.inline("  " .. (p.title or ""), hl("btext")),
					m.inline("  " .. (p.user and p.user.login or ""), hl("sapphire")),
					m.inline(
						("  %s ← %s"):format(p.base and p.base.ref or "", p.head and p.head.ref or ""),
						hl("mauve")
					),
				}
			end),
			m.inline(function()
				if busy() then
					return { m.loader({ name = "dots", style = hl("yellow") }), m.inline(" " .. busy(), hl("yellow")) }
				end
				local p = pr()
				return p
						and {
							m.inline(("%d files "):format(p.changed_files or 0), hl("Muted")),
							m.inline("+" .. (p.additions or 0), hl("bgreen")),
							m.inline(" -" .. (p.deletions or 0), hl("bred")),
						}
					or ""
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
				local counts = {}
				for _, c in ipairs(remote()) do
					counts[c.path] = (counts[c.path] or 0) + 1
				end
				for _, c in ipairs(pending()) do
					counts[c.path] = (counts[c.path] or 0) + 1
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
							counts[f.path] and m.inline(ic(0xf075) .. counts[f.path], hl("mauve")) or nil,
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

	local function Row(row, i)
		if row.kind == "gap" then
			return m.block(" ")
		elseif row.kind == "hunk" then
			return T.nowrap(m, {
				m.inline(" " .. row.hunk.header .. " ", hl("sky")),
				m.inline(row.hunk.context or "", hl("Muted")),
			})
		elseif row.kind == "note" then
			local c = row.note
			return m.flex({
				gap = 1,
				white_space = "nowrap",
				margin_left = 14,
				style = hl("Comment"),
				m.inline(c.draft and " DRAFT " or (" " .. ic(0xf075) .. " "), c.draft and hl("bgmauve") or hl("mauve")),
				m.inline(c.user, hl("bsapphire")),
				T.nowrap(m, (c.body or ""):gsub("\n", " "), hl("text")),
			})
		end
		local l = row.line
		local on = cursor() == i
		local base = l.sign == "+" and hl("DiffAdd") or l.sign == "-" and hl("DiffDel") or nil
		return m.flex({
			white_space = "nowrap",
			overflow_x = "hidden",
			style = on and hl("Sel") or base,
			m.inline(on and "▎" or " ", on and hl("SelBar") or nil),
			m.inline(("%5s %5s "):format(l.old or "", l.new or ""), hl("Muted")),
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
				m.inline({
					m.inline(" f ", hl("KeyDim")),
					m.inline(function()
						return full() and " exit" or " fullscreen"
					end, hl("Muted")),
				}),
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
				local list, out = rows(), {}
				for i = scroll(), math.min(#list, scroll() + diff_rows() - 1) do
					out[#out + 1] = Row(list[i], i)
				end
				return out
			end,
		})
	end

	view:render(m.block({
		position = "relative",
		overflow_x = "clip",
		Header(),
		function()
			local show_list = not full() and view:columns() >= 100
			return m.flex({ show_list and FileList() or nil, DiffPane() })
		end,
		m.flex({
			justify = "between",
			padding = { 0, 1 },
			white_space = "nowrap",
			m.inline(function()
				return {
					m.inline(ic(0xf075) .. " " .. #remote() .. " posted  ", hl("Muted")),
					m.inline(
						#pending() .. " draft" .. (#pending() == 1 and "" or "s"),
						#pending() > 0 and hl("bmauve") or hl("Muted")
					),
				}
			end),
			m.button({
				on_press = submit,
				m.inline(" Submit review ", hl("NavOn")),
				m.inline(" S ", hl("NavKeyOn")),
			}),
		}),
		T.Hints(m, {
			{ "c", "comment" },
			{ "D", "drop draft" },
			{ "x", "viewed" },
			{ "]h/]f", "next" },
			{ "o", "open file" },
			{ "gx", "browser" },
			{ "R", "refresh" },
		}),
		toast.view(),
	}))

	load()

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
	map("<C-d>", function()
		move(math.floor(diff_rows() / 2))
	end)
	map("<C-u>", function()
		move(-math.floor(diff_rows() / 2))
	end)
	map("gg", function()
		set_cursor(first_line(1, 1))
	end)
	map("G", function()
		set_cursor(first_line(#rows(), -1))
	end)
	map("]h", function()
		next_hunk(1)
	end)
	map("[h", function()
		next_hunk(-1)
	end)
	map("]f", function()
		goto_file(fi() + 1)
	end)
	map("[f", function()
		goto_file(fi() - 1)
	end)
	map("<Tab>", function()
		goto_file(fi() + 1)
	end)
	map("<S-Tab>", function()
		goto_file(fi() - 1)
	end)
	map("x", function()
		local f = file()
		if f then
			local v = vim.deepcopy(viewed())
			v[f.path] = not v[f.path] or nil
			viewed(v)
			if v[f.path] then
				goto_file(fi() + 1)
			end
		end
	end)
	map("c", comment)
	map("D", delete_draft)
	map("S", submit)
	map("f", function()
		full(not full())
	end)
	map("o", open_file)
	map("gx", function()
		local p = pr()
		if p then
			vim.ui.open(p.html_url)
		end
	end)
	map("R", load)
	map("q", function()
		win:close()
	end)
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
	api("/repos/issues/search?type=pulls&state=open&limit=50", function(stdout, e)
		local list = T.decode(stdout)
		if not list then
			return vim.notify("PRReview: " .. (e or "cannot list pull requests"), vim.log.levels.WARN)
		end
		local items = {}
		for _, p in ipairs(list) do
			local repo = p.repository or {}
			items[#items + 1] = {
				label = p.title or "",
				keywords = (repo.full_name or "") .. " " .. p.number,
				prefix = {
					{ ("%-22s"):format((repo.name or ""):sub(1, 22)), hl("sapphire") },
					{ ("#%-4d "):format(p.number), hl("Muted") },
				},
				suffix = { { (p.user and p.user.login or "") .. " " .. T.ago(p.updated_at), hl("Dim") } },
				value = { owner = repo.owner, repo = repo.name, number = p.number },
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

function M.command(args)
	local owner, repo, num = (args or ""):match("^([^/%s]+)/([^#%s]+)#?(%d+)$")
	if owner then
		return M.open({ owner = owner, repo = repo, number = tonumber(num) })
	end
	num = (args or ""):match("^#?(%d+)$")
	if num then
		local url = vim.trim(vim.fn.system({ "git", "remote", "get-url", "origin" }))
		owner, repo = url:match("[:/]([^/:]+)/([^/]-)%.git$")
		if not owner then
			owner, repo = url:match("[:/]([^/:]+)/([^/]+)$")
		end
		if owner then
			return M.open({ owner = owner, repo = repo, number = tonumber(num) })
		end
	end
	M.pick()
end

return M
