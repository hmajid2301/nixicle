local m = require("mochi")
local T = require("ui.theme")
local hl, ic = T.hl, T.ic

local M = {}
local active
local status = { M = "yellow", A = "green", D = "red", R = "blue", U = "green" }

function M.open()
	if active and vim.api.nvim_win_is_valid(active) then
		return
	end
	T.setup()
	local view, win = T.screen({ press_key = false })
	vim.bo[win.buf].filetype = "nixreview"
	active = win.win
	return view, win
end

local function status_icon(file, suffix)
	local key = file.status == "?" and "U" or file.status
	local color = status[key]
	return m.inline((color and key or "M") .. (suffix or ""), hl("b" .. (color or "yellow")))
end

local function file_list(s)
	return m.block({
		width = 34,
		min_width = 0,
		height = s.height,
		border = "rounded",
		border_style = hl("CardBorder"),
		padding = { 0, 1 },
		overflow = "hidden",
		m.flex({
			justify = "between",
			m.inline({ m.inline(ic(0xf0219) .. " ", hl("blue")), m.inline("Files", hl("CardTitle")) }),
			m.inline(s.file_summary, hl("Muted")),
		}),
		function()
			local out = {}
			for i, f in ipairs(s.files() or {}) do
				local on = i == s.file_index()
				local state = s.file_status(f)
				local dir, name = f.path:match("^(.*/)([^/]+)$")
				out[#out + 1] = m.button({
					width = "full",
					on_press = function()
						s.goto_file(i)
					end,
					style = on and hl("Sel") or nil,
					m.flex({
						gap = 1,
						m.inline(on and "▎" or " ", on and hl("SelBar") or nil),
						status_icon(f),
						m.block({
							grow = 1,
							basis = 0,
							min_width = 0,
							white_space = "nowrap",
							overflow_x = "hidden",
							text_overflow = "…",
							m.inline(dir or "", hl("Muted")),
							m.inline(name or f.path, state.dim and hl("Done") or on and hl("btext") or hl("text")),
						}),
						state.badge,
						m.inline(
							state.done and "✓" or state.partial and "◐" or "○",
							hl(state.done and "green" or "Muted")
						),
					}),
				})
				if state.details then
					out[#out + 1] = state.details
				end
			end
			return out
		end,
	})
end

local function diff_row(s, item)
	local row = item()
	if row.kind == "gap" then
		return m.block(" ")
	elseif row.kind == "hunk" then
		return m.flex({
			justify = "between",
			white_space = "nowrap",
			overflow_x = "hidden",
			T.nowrap(m, {
				m.inline(" " .. row.hunk.header .. " ", hl("sky")),
				m.inline(row.hunk.context or "", hl("Muted")),
			}),
			s.hunk_badge and s.hunk_badge(row.hunk) or nil,
		})
	elseif row.kind ~= "line" then
		return s.special_row and s.special_row(row)
	end
	local l = row.line
	local function selected()
		local cursor = s.cursor_row()
		return cursor and cursor.id == row.id
	end
	local function in_range()
		local lo, hi = s.range()
		return lo and item().idx >= lo and item().idx <= hi
	end
	local function dim()
		return s.dim_line and s.dim_line(row)
	end
	return m.flex({
		white_space = "nowrap",
		overflow_x = "hidden",
		style = function()
			return in_range() and hl("Range")
				or selected() and hl("Sel")
				or l.sign == "+" and hl("DiffAdd")
				or l.sign == "-" and hl("DiffDel")
				or nil
		end,
		m.inline(function()
			return (selected() or in_range()) and "▎" or " "
		end, function()
			return in_range() and hl("RangeBar") or selected() and hl("SelBar") or nil
		end),
		m.inline(("%5s %5s"):format(l.old or "", l.new or ""), function()
			return hl(dim() and "Dim" or "Muted")
		end),
		s.annotation and s.annotation(row) or m.inline("  "),
		m.inline(
			" " .. l.sign .. " ",
			hl(l.sign == "+" and "DiffAddSign" or l.sign == "-" and "DiffDelSign" or "Muted")
		),
		m.block({
			grow = 1,
			basis = 0,
			min_width = 0,
			overflow_x = "hidden",
			style = function()
				return dim() and hl("Done") or nil
			end,
			m.code({ l.text == "" and " " or l.text, lang = row.hunk.file.lang }),
		}),
	})
end

local function diff_pane(s)
	return m.block({
		grow = 1,
		basis = 0,
		min_width = 0,
		height = s.height,
		border = "rounded",
		border_style = hl("CardBorder"),
		overflow = "hidden",
		m.flex({
			justify = "between",
			padding = { 0, 1 },
			white_space = "nowrap",
			function()
				local f = s.file()
				if f then
					return T.nowrap(m, {
						status_icon(f, " "),
						m.inline(f.path, hl("btext")),
						m.inline(("  +%d -%d"):format(f.adds, f.dels), hl("Muted")),
						f.truncated and m.inline("  truncated", hl("yellow")) or nil,
					})
				end
			end,
			m.inline(function()
				local lo, hi = s.range()
				if not lo then
					return s.diff_hints()
				end
				local rows, count = s.rows(), 0
				for i = lo, hi do
					if rows[i] and rows[i].kind == "line" then
						count = count + 1
					end
				end
				return {
					m.inline((" VISUAL · %d lines "):format(count), hl("bgblue")),
					m.inline("  " .. s.selection_hint, hl("Muted")),
				}
			end),
		}),
		function()
			local notice = s.notice and s.notice()
			if notice then
				return notice
			end
			local f = s.file()
			if f and f.binary then
				return m.block({ padding = { 1, 2 }, m.inline("Binary file, nothing to show", hl("Muted")) })
			end
		end,
		m.each(s.visible, function(item)
			return diff_row(s, item)
		end, {
			key = function(r)
				return r.id
			end,
		}),
	})
end

function M.render(view, s)
	view:render(m.block({
		position = "relative",
		overflow_x = "clip",
		s.header,
		function()
			return m.flex({ s.show_list() and file_list(s) or nil, diff_pane(s) })
		end,
		s.footer,
		s.toast,
	}))
end

function M.bind(win, nav, actions)
	local function map(lhs, fn)
		win:map("n", lhs, fn, { nowait = true })
	end
	local function motion(keys, fn, step)
		if fn then
			for _, key in ipairs(keys) do
				map(key, function()
					fn(step)
				end)
			end
		end
	end
	motion({ "j", "<Down>" }, nav.move, 1)
	motion({ "k", "<Up>" }, nav.move, -1)
	motion({ "<C-d>" }, nav.scroll, 1)
	motion({ "<C-u>" }, nav.scroll, -1)
	motion({ "gg" }, nav.edge, 1)
	motion({ "G" }, nav.edge, -1)
	motion({ "]h" }, nav.hunk, 1)
	motion({ "[h" }, nav.hunk, -1)
	motion({ "]f", "<Tab>" }, nav.file, 1)
	motion({ "[f", "<S-Tab>" }, nav.file, -1)
	for key, fn in pairs(actions) do
		map(key, fn)
	end
end

return M
