local m = require("mochi")
local T = require("ui.theme")

local ic = T.ic
local hl = T.hl

local M = {}

local KIND = {
	approval = { ic(0xf0e1e), "red", 0 },
	plan = { ic(0xf0ca1), "red", 0 },
	question = { "?", "peach", 0 },
	ask = { "?", "peach", 0 },
	errored = { "✗", "red", 1 },
	resume = { ic(0xf0450), "yellow", 2 },
	mail = { ic(0xf01ee), "sky", 3 },
	held_mail = { ic(0xf01ee), "sky", 3 },
	outbox = { ic(0xf01ee), "Muted", 3 },
	finished = { "✓", "green", 4 },
}

local BLOCKING = { approval = true, plan = true, question = true, ask = true }

local ACTION = {
	approve = { "a", "approve", "bggreen" },
	approve_always = { "A", "always", "bgteal" },
	deny = { "d", "deny", "bgred" },
}

local function kind_of(k)
	return KIND[k or ""] or { "·", "Muted", 5 }
end

local function tuios(args, done)
	return T.job(vim.list_extend({ "tuios" }, args), done)
end

local function strip(s)
	return ((s or ""):gsub("\27%[[%d;?]*[A-Za-z]", ""):gsub("%s+$", ""))
end

local function waited(since)
	if not since or since == 0 then
		return ""
	end
	local s = math.max(0, os.time() - math.floor(since / 1e9))
	if s < 60 then
		return s .. "s"
	elseif s < 3600 then
		return math.floor(s / 60) .. "m"
	elseif s < 86400 then
		return math.floor(s / 3600) .. "h"
	end
	return math.floor(s / 86400) .. "d"
end

local current

function M.open()
	if current and current.win:valid() then
		return
	end
	T.setup()
	local view, win = T.screen({ press_key = false })
	vim.bo[win.buf].filetype = "nixinbox"
	current = { win = win }

	local items = m.signal(nil)
	local err = m.signal(nil)
	local sel = m.signal(1)
	local peek = m.signal(nil)
	local screen = m.signal(nil)
	local toast = T.toast(m)
	local handles = {}
	local polling = false

	local function track(h)
		if h then
			handles[#handles + 1] = h
		end
	end

	local function item()
		local list = items()
		return list and list[sel()]
	end

	local function key(it)
		return it and (it.session .. "/" .. (it.window or "") .. "/" .. it.id) or ""
	end

	local function load_detail()
		local it = item()
		peek(nil)
		screen(nil)
		if not it or not it.window or it.window == "" then
			return
		end
		local k = key(it)
		if BLOCKING[it.kind] then
			track(tuios({ "peek-prompt", "-s", it.session, "-w", it.window, "--json" }, function(stdout)
				if key(item()) == k then
					peek(T.decode(stdout) or false)
				end
			end))
		end
		track(tuios({ "capture-pane", "-s", it.session, it.window, "--trim", "--lines", "60" }, function(stdout)
			if key(item()) ~= k then
				return
			end
			local lines = {}
			for _, line in ipairs(vim.split(stdout or "", "\n", { plain = true })) do
				lines[#lines + 1] = strip(line)
			end
			screen(lines)
		end))
	end

	local function poll()
		if polling then
			return
		end
		polling = true
		track(tuios({ "list-attention", "--json" }, function(stdout, res)
			polling = false
			if not win:valid() then
				return
			end
			local data = T.decode(stdout)
			if not data then
				err(vim.trim(res.stderr or "tuios daemon not running"))
				items(items() or {})
				return
			end
			err(nil)
			local prev = key(item())
			local list = data.items or {}
			table.sort(list, function(a, b)
				local ka, kb = kind_of(a.kind)[3], kind_of(b.kind)[3]
				if ka ~= kb then
					return ka < kb
				end
				return (a.since or 0) < (b.since or 0)
			end)
			items(list)
			local found
			for i, it in ipairs(list) do
				if key(it) == prev then
					found = i
				end
			end
			sel(math.max(1, math.min(found or sel(), #list)))
			if key(item()) ~= prev or (BLOCKING[(item() or {}).kind] and not peek()) then
				load_detail()
			end
		end))
	end

	local function body_h()
		return math.max(6, view:rows() - 4)
	end

	local function counts()
		local c = { blocking = 0, other = 0 }
		for _, it in ipairs(items() or {}) do
			if BLOCKING[it.kind] or it.kind == "errored" then
				c.blocking = c.blocking + 1
			else
				c.other = c.other + 1
			end
		end
		return c
	end

	local function ItemRow(i, it)
		local on = sel() == i
		local k = kind_of(it.kind)
		return m.flex({
			gap = 1,
			white_space = "nowrap",
			style = on and hl("Sel") or nil,
			m.inline(on and "▎" or " ", on and hl("SelBar") or nil),
			m.inline(k[1], hl(k[2])),
			m.inline(("%-8s"):format(it.kind), hl(k[2])),
			m.inline(it.session, hl("bmauve")),
			T.nowrap(m, (it.name or ""):gsub("%s*%[%x+%]$", ""), on and hl("btext") or hl("text")),
			m.inline(waited(it.since), hl("Muted")),
		})
	end

	local function List()
		return T.card(m, "Waiting on you", ic(0xf01ee), "peach", {
			function()
				local list = items()
				if err() then
					return m.block({ m.inline("✗ ", hl("red")), m.inline(err(), hl("Muted")) })
				end
				if not list then
					return m.block({
						m.loader({ name = "dots", style = hl("peach") }),
						m.inline(" tuios list-attention", hl("Muted")),
					})
				end
				if #list == 0 then
					return m.block({ margin_top = 1, m.inline("  ✓ Inbox empty", hl("green")) })
				end
				local avail = body_h() - 3
				local first = math.max(1, math.min(sel() - math.floor(avail / 2), #list - avail + 1))
				local out = {}
				for i = first, math.min(#list, first + avail - 1) do
					out[#out + 1] = ItemRow(i, list[i])
				end
				return out
			end,
		}, {
			grow = 2,
			basis = 0,
			height = body_h,
			badge = m.inline(function()
				local c = counts()
				return {
					m.inline("! " .. c.blocking .. " ", hl("red")),
					m.inline("· " .. c.other, hl("Muted")),
				}
			end),
		})
	end

	local function Answers(p)
		local out = {}
		for _, a in ipairs(p.actions or {}) do
			local spec = ACTION[a]
			if spec then
				out[#out + 1] = m.inline(" " .. spec[1] .. " " .. spec[2] .. " ", hl(spec[3]))
				out[#out + 1] = m.inline(" ")
			end
		end
		local rows = { m.flex({ gap = 0, white_space = "nowrap", m.inline(out) }) }
		if vim.tbl_contains(p.actions or {}, "choose") then
			for _, o in ipairs(p.options or {}) do
				rows[#rows + 1] = m.flex({
					gap = 1,
					white_space = "nowrap",
					m.inline(" " .. o.n .. " ", hl("Key")),
					T.nowrap(m, o.label, hl("text")),
				})
			end
		end
		if vim.tbl_contains(p.actions or {}, "text") then
			rows[#rows + 1] = m.flex({ gap = 1, m.inline(" t ", hl("Key")), m.inline("type an answer", hl("text")) })
		end
		return m.block({ margin_top = 1, rows })
	end

	local function Detail()
		return T.card(
			m,
			function()
				local it = item()
				return it and (it.session .. " · " .. (it.name or ""):gsub("%s*%[%x+%]$", "")) or "Detail"
			end,
			ic(0xf120),
			"blue",
			{
				function()
					local it = item()
					if not it then
						return m.block("Nothing selected", hl("Muted"))
					end
					local k = kind_of(it.kind)
					local out = {
						m.flex({
							gap = 2,
							white_space = "nowrap",
							m.inline(
								" " .. k[1] .. " " .. it.kind:upper() .. " ",
								hl("bg" .. k[2]:gsub("^Muted$", "overlay"))
							),
							m.inline(it.harness or "", hl("sapphire")),
							m.inline("waiting " .. waited(it.since), hl("Muted")),
							it.risk and m.inline("risk: " .. table.concat(it.risk, ", "), hl("bred")) or nil,
						}),
					}
					if it.summary and it.summary ~= "" then
						out[#out + 1] = m.block({ padding_left = 1, m.inline(it.summary, hl("yellow")) })
					end
					local p = peek()
					local prompt_lines = {}
					if BLOCKING[it.kind] then
						if p == nil then
							out[#out + 1] = m.block({
								m.loader({ name = "dots", style = hl("peach") }),
								m.inline(" peek-prompt", hl("Muted")),
							})
						elseif p and p.answerable then
							for _, l in ipairs(p.lines or {}) do
								prompt_lines[#prompt_lines + 1] = strip(l)
							end
							out[#out + 1] = Answers(p)
						else
							out[#out + 1] = m.block({
								padding_left = 1,
								m.inline(
									(p and p.reason ~= "" and p.reason or "no readable prompt")
										.. ": ⏎ to answer in the pane",
									hl("Muted")
								),
							})
						end
					end
					local lines = #prompt_lines > 0 and prompt_lines or screen() or {}
					local h = math.max(3, body_h() - #out - 4)
					out[#out + 1] = m.block({ margin_top = 1 })
					for i = math.max(1, #lines - h + 1), #lines do
						out[#out + 1] = m.block({
							white_space = "nowrap",
							overflow_x = "hidden",
							padding_left = 1,
							style = hl("Card"),
							m.inline(lines[i] == "" and " " or lines[i], hl(#prompt_lines > 0 and "text" or "subtext")),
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
			ic(0xf01ee),
			"INBOX",
			"peach",
			m.inline(function()
				return "  " .. #(items() or {}) .. " items"
			end, hl("Muted"))
		),
		m.block({
			padding = { 0, 1 },
			function()
				if view:columns() < 120 then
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
				{ "⏎", "jump" },
				{ "a/A/d", "approve/always/deny" },
				{ "1-9", "choose" },
				{ "t", "text" },
				{ "R", "refresh" },
				{ "q", "close" },
			}),
		}),
		toast.view(),
	}))

	poll()
	local stop = T.every(2000, poll)

	local function move(d)
		local n = #(items() or {})
		if n == 0 then
			return
		end
		local nxt = math.max(1, math.min(n, sel() + d))
		if nxt ~= sel() then
			sel(nxt)
			load_detail()
		end
	end

	local function jump()
		local it = item()
		if not it then
			return
		end
		local function focus()
			if it.window and it.window ~= "" then
				tuios({ "focus-window", "-s", it.session, it.window }, function() end)
			end
		end
		if it.session == vim.env.TUIOS_SESSION then
			focus()
			return win:close()
		end
		tuios({ "switch-session", it.session }, function(out, res)
			if out then
				focus()
				win:close()
			else
				toast.show("✗  " .. vim.trim(res.stderr or "switch failed"):gsub("\n.*", ""), "red")
			end
		end)
	end

	local function respond(action, value)
		local it, p = item(), peek()
		if not it or not p or not p.answerable then
			return toast.show("No answerable prompt here", "yellow")
		end
		if not vim.tbl_contains(p.actions or {}, action) then
			return toast.show("This prompt does not take " .. action, "yellow")
		end
		local args = { "respond", "-s", it.session, "-w", it.window, "--prompt-id", p.prompt_id, "--json", action }
		if value then
			args[#args + 1] = value
		end
		tuios(args, function(stdout, res)
			local data = T.decode(stdout) or T.decode(res.stderr)
			if stdout and data and data.success ~= false then
				toast.show("✓  " .. action .. (value and (" " .. value) or "") .. " sent", "green")
			else
				local msg = vim.trim((data and (data.error or data.message)) or res.stderr or "respond failed")
				if msg:match("not_human") or msg:match("not the person") then
					msg = "tuios takes answers from its Inbox only: ⏎ to jump"
				end
				toast.show("✗  " .. msg:gsub("\n.*", ""), "red")
			end
			peek(nil)
			poll()
			load_detail()
		end)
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
	map("<CR>", jump)
	map("a", function()
		respond("approve")
	end)
	map("A", function()
		respond("approve_always")
	end)
	map("d", function()
		respond("deny")
	end)
	for n = 1, 9 do
		map(tostring(n), function()
			respond("choose", tostring(n))
		end)
	end
	map("t", function()
		local p = peek()
		if not p or not vim.tbl_contains(p.actions or {}, "text") then
			return toast.show("This prompt does not take text", "yellow")
		end
		vim.ui.input({ prompt = "Answer: " }, function(text)
			if text and vim.trim(text) ~= "" then
				respond("text", text)
			end
		end)
	end)
	map("R", function()
		poll()
		load_detail()
	end)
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
