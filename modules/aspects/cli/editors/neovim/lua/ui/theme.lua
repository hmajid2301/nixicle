local M = {}

function M.ic(n)
	return vim.fn.nr2char(n)
end

local function stylix(key, fallback)
	local colors = nixInfo and nixInfo(nil, "info", "colors") or nil
	return (colors and colors[key]) or fallback
end

M.c = {
	crust = "#11111b",
	mantle = "#181825",
	base = stylix("base00", "#1e1e2e"),
	surface0 = stylix("base01", "#313244"),
	surface1 = stylix("base02", "#45475a"),
	surface2 = "#585b70",
	overlay = stylix("base03", "#6c7086"),
	subtext = stylix("base04", "#a6adc8"),
	text = stylix("base05", "#cdd6f4"),
	rosewater = stylix("base06", "#f5e0dc"),
	lavender = stylix("base07", "#b4befe"),
	red = stylix("base08", "#f38ba8"),
	peach = stylix("base09", "#fab387"),
	yellow = stylix("base0A", "#f9e2af"),
	green = stylix("base0B", "#a6e3a1"),
	teal = stylix("base0C", "#94e2d5"),
	blue = stylix("base0D", "#89b4fa"),
	mauve = stylix("base0E", "#cba6f7"),
	flamingo = stylix("base0F", "#f2cdcd"),
	sky = "#89dceb",
	sapphire = "#74c7ec",
	pink = "#f5c2e7",
}

local function groups()
	local c = M.c
	local g = {
		Card = { bg = c.mantle },
		CardBorder = { fg = c.surface0 },
		CardFocus = { fg = c.blue },
		CardTitle = { fg = c.lavender, bold = true },
		Sel = { bg = c.surface0 },
		SelBar = { fg = c.blue, bg = c.surface0 },
		Muted = { fg = c.overlay },
		Dim = { fg = c.surface2 },
		Key = { fg = c.crust, bg = c.blue, bold = true },
		KeyDim = { fg = c.subtext, bg = c.surface0, bold = true },
		Track = { fg = c.surface0, bg = c.surface0 },
		NavOn = { fg = c.crust, bg = c.blue, bold = true },
		NavKeyOn = { fg = c.blue, bg = c.crust, bold = true },
		NavOff = { fg = c.subtext, bg = c.surface0 },
		NavKeyOff = { fg = c.text, bg = c.surface1, bold = true },
		Done = { fg = c.overlay, strikethrough = true },
		DiffAdd = { bg = "#263a31" },
		DiffDel = { bg = "#3c2633" },
		DiffAddSign = { fg = c.green, bg = "#263a31" },
		DiffDelSign = { fg = c.red, bg = "#3c2633" },
		Range = { bg = "#33395a" },
		RangeBar = { fg = c.mauve, bg = "#33395a" },
		Comment = { fg = c.text, bg = c.mantle },
		CommentBorder = { fg = c.mauve },
		LogoShine = { fg = "#ffffff", bold = true },
		LogoGlow = { fg = c.yellow },
	}
	for name, col in pairs(c) do
		g[name] = { fg = col }
		g["b" .. name] = { fg = col, bold = true }
		g["bg" .. name] = { fg = c.crust, bg = col, bold = true }
	end
	local heat = { c.surface0, "#2e4a6b", "#3f6fb5", "#5e9fd6", "#89c4ea" }
	for i, col in ipairs(heat) do
		g["Heat" .. (i - 1)] = { fg = col }
	end
	return g
end

local applied = false
function M.setup()
	if applied then
		return
	end
	applied = true
	Mochi.util.theme("Nix", groups, { accent = "Function" })
end

function M.hl(name)
	return "MochiNix." .. name
end

function M.card(m, title, icon, icon_hl, children, props)
	props = props or {}
	local p = {
		border = "rounded",
		border_style = M.hl("CardBorder"),
		padding = { 0, 1 },
		min_width = 0,
		overflow_x = "hidden",
		m.flex({
			justify = "between",
			gap = 1,
			m.block({
				grow = 1,
				basis = 0,
				min_width = 0,
				white_space = "nowrap",
				overflow_x = "hidden",
				text_overflow = "…",
				m.inline(icon .. " ", M.hl(icon_hl or "blue")),
				m.inline(title, M.hl("CardTitle")),
			}),
			m.inline({ white_space = "nowrap", props.badge or m.inline("") }),
		}),
	}
	p[#p + 1] = children
	for k, v in pairs(props) do
		if k ~= "badge" then
			p[k] = v
		end
	end
	return m.block(p)
end

function M.nowrap(m, text, style, extra)
	local props = {
		text,
		style = style,
		grow = 1,
		basis = 0,
		white_space = "nowrap",
		overflow_x = "hidden",
		text_overflow = "…",
	}
	for k, v in pairs(extra or {}) do
		props[k] = v
	end
	return m.block(props)
end

function M.every(ms, fn)
	local t = assert(vim.uv.new_timer())
	t:start(ms, ms, vim.schedule_wrap(fn))
	return function()
		if not t:is_closing() then
			t:stop()
			t:close()
		end
	end
end

function M.screen(opts)
	local win = Mochi.window({
		position = "float",
		width = 0,
		height = 0,
		border = "none",
		enter = true,
		minimal = true,
		backdrop = false,
	})
	local view = Mochi.view(win, vim.tbl_extend("force", { hide_cursor = true }, opts or {}))
	win:on("WinClosed", function()
		view:destroy()
	end, { win = true })
	return view, win
end

function M.job(cmd, on_done, opts)
	local ok, handle = pcall(vim.system, cmd, vim.tbl_extend("force", { text = true }, opts or {}), function(res)
		vim.schedule(function()
			on_done(res.code == 0 and res.stdout or nil, res)
		end)
	end)
	if not ok then
		vim.schedule(function()
			on_done(nil, { code = -1, stderr = tostring(handle) })
		end)
		return nil
	end
	return handle
end

function M.ago(iso)
	if not iso or iso == "" then
		return ""
	end
	local y, mo, d, h, mi, s = iso:match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
	if not y then
		return ""
	end
	local t = os.time({ year = y, month = mo, day = d, hour = h, min = mi, sec = s })
	local utc_offset = os.time() - os.time(os.date("!*t"))
	local diff = os.time() - (t + utc_offset)
	if diff < 3600 then
		return math.max(1, math.floor(diff / 60)) .. "m"
	elseif diff < 86400 then
		return math.floor(diff / 3600) .. "h"
	end
	return math.floor(diff / 86400) .. "d"
end

M.FORGEJO = "forgejo.haseebmajid.dev"

function M.forgejo_token()
	local fd = io.open(vim.uv.os_homedir() .. "/.local/share/forgejo-cli/keys.json")
	if not fd then
		return nil
	end
	local ok, data = pcall(vim.json.decode, fd:read("*a"))
	fd:close()
	local host = ok and data.hosts and data.hosts[M.FORGEJO]
	return host and host.token
end

function M.forgejo(path, done, retry, req)
	local token = M.forgejo_token()
	if not token then
		return done(nil, "run `fj auth login`")
	end
	local cmd = {
		"curl",
		"-fsS",
		"--max-time",
		"15",
		"-H",
		"Authorization: token " .. token,
	}
	if req then
		vim.list_extend(cmd, { "-X", req.method or "POST", "-H", "Content-Type: application/json" })
		if req.body then
			vim.list_extend(cmd, { "--data-binary", "@-" })
		end
	end
	cmd[#cmd + 1] = ("https://%s%s"):format(M.FORGEJO, path)
	return M.job(cmd, function(stdout, res)
		local denied = (res.stderr or ""):match("40[13]")
		if not stdout and denied and retry ~= false then
			return M.job({ "fj", "-H", M.FORGEJO, "whoami" }, function()
				M.forgejo(path, done, false, req)
			end)
		end
		if not stdout then
			return done(nil, denied and "run `fj auth login`" or vim.trim(res.stderr or "forgejo unreachable"))
		end
		done(stdout)
	end, req and req.body and { stdin = vim.json.encode(req.body) } or nil)
end

function M.Row(m, props)
	local hovered = m.signal(false)
	return m.button({
		width = "full",
		on_press = props.on_press,
		on_hover = function(h)
			hovered(h)
			if h and props.on_select then
				props.on_select()
			end
		end,
		style = function()
			return (hovered() or (props.selected and props.selected())) and M.hl("Sel") or nil
		end,
		m.flex({
			gap = 1,
			m.inline(function()
				return (hovered() or (props.selected and props.selected())) and "▎" or " "
			end, function()
				return (hovered() or (props.selected and props.selected())) and M.hl("SelBar") or nil
			end),
			props.children,
			props.hint ~= false and m.inline(function()
				return hovered() and (props.hint or "↵") or " "
			end, M.hl("Muted")) or nil,
		}),
	})
end

function M.toast(m)
	local msg = m.signal(nil)
	local timer
	local api = {}
	function api.show(text, kind)
		msg({ text, kind or "green" })
		timer = timer or assert(vim.uv.new_timer())
		timer:stop()
		timer:start(
			2500,
			0,
			vim.schedule_wrap(function()
				msg(nil)
			end)
		)
	end
	function api.close()
		if timer and not timer:is_closing() then
			timer:stop()
			timer:close()
		end
	end
	function api.view()
		return m.show(function()
			return msg() ~= nil
		end, function()
			return m.block({
				position = "absolute",
				top = 1,
				right = 2,
				z = 20,
				border = "rounded",
				border_style = M.hl(msg()[2]),
				style = M.hl("Card"),
				padding = { 0, 1 },
				m.inline(msg()[1], M.hl("b" .. msg()[2])),
			})
		end)
	end
	return api
end

function M.TopBar(m, icon, title, color, left, right)
	return m.flex({
		justify = "between",
		style = M.hl("Card"),
		padding = { 0, 1 },
		white_space = "nowrap",
		m.block({
			grow = 1,
			basis = 0,
			min_width = 0,
			white_space = "nowrap",
			overflow_x = "hidden",
			text_overflow = "…",
			m.inline(" " .. icon .. " " .. title .. " ", M.hl("bg" .. color)),
			left or m.inline(""),
		}),
		right or m.inline(""),
	})
end

function M.Hints(m, keys)
	local out = {}
	for _, k in ipairs(keys) do
		out[#out + 1] = m.inline(" " .. k[1] .. " ", M.hl("KeyDim"))
		out[#out + 1] = m.inline(" " .. k[2] .. "  ", M.hl("Muted"))
	end
	return m.flex({ justify = "center", white_space = "nowrap", overflow_x = "hidden", m.inline(out) })
end

function M.decode(stdout)
	local ok, v = pcall(vim.json.decode, stdout or "")
	return ok and v or nil
end

return M
