local m = require("mochi")
local T = require("ui.theme")

local M = {}

local ICON = {
	"........kk.....kkk....kk........",
	".......kbbk...ksssk..kssk.......",
	".......kbbbk..ksssskksssk...k...",
	".......kbbbk...kssskksssk..kyk..",
	"........kbbbk..ksssssssk..kywyk.",
	".....kkkkbbbk...kssssssk...kyk..",
	"....kwwwwwwwwkkkksssssk.....k...",
	"...kwwbbbbbbbbbbbsssssk...k.....",
	"...kwbbbbbbbbbbbbbssssk..kbk....",
	"...kbbbbbbbbbbbbbbbsssk.kbbbk...",
	"....kiskiksskkkkkkksssskkbbbk...",
	"....kimkssssk......kssskbbbbk...",
	".kkkkskkssssk......kssssbbbkkk..",
	"kwwwwwwwwssk.kk...kkkswwwwwwwwk.",
	"kwssssssssskkisk.kiskssbbbbbbbk.",
	"ksssssssssk.kssk.ksskkbbbbbbbbbk",
	"ksssssssssk.ksmk.ksmkkbbbbbbbbbk",
	".ksssssssbbkkkk..kkkkbbbbbbbbbk.",
	".kiskssssbbpppikkipppbbbkikkisk.",
	".kimkssssbbbkkkiikkkbbbbkskkimk.",
	".kiksssskbbbk..kkkkkbbbk.k.kik..",
	".kskssskkbbbbkkwwwwwwbkkkkkksk..",
	"..kksssk.kbbbsssssssssssssssk...",
	"....ksk..kbbbbsssssssssssssk....",
	"...k.k...kbbbbsssssssssssssk....",
	"..kyk....kbbbbbkkkksssskkisk....",
	".kywyk..kbbbbbbk...kssskkimk....",
	"..kyk...kbbbbbbbk..kssskkskk....",
	"...k...kbbbkkbbbk...kssskkkyk...",
	".......kbbbkkbbbbk..kssskkywyk..",
	".......kbbk..kbbbk...kssk.kyk...",
	"........kk....kkk.....kk...k....",
}

local PALETTE = {
	k = "#11111b",
	b = "#3f6fb5",
	m = "#5e9fd6",
	s = "#89c4ea",
	i = "#eaf6ff",
	w = "#ffffff",
	y = "#f9e2af",
	p = "#f5a6c8",
}

local LETTERS = {
	"███╗   ██╗███████╗ ██████╗ ██╗   ██╗██╗███╗   ███╗",
	"████╗  ██║██╔════╝██╔═══██╗██║   ██║██║████╗ ████║",
	"██╔██╗ ██║█████╗  ██║   ██║██║   ██║██║██╔████╔██║",
	"██║╚██╗██║██╔══╝  ██║   ██║╚██╗ ██╔╝██║██║╚██╔╝██║",
	"██║ ╚████║███████╗╚██████╔╝ ╚████╔╝ ██║██║ ╚═╝ ██║",
	"╚═╝  ╚═══╝╚══════╝ ╚═════╝   ╚═══╝  ╚═╝╚═╝     ╚═╝",
}

local STEPS = 32

local function hex(n)
	return ("#%06x"):format(n)
end

local function mix(a, b, f)
	local out = 0
	for shift = 16, 0, -8 do
		local ca = bit.band(bit.rshift(a, shift), 255)
		local cb = bit.band(bit.rshift(b, shift), 255)
		out = bit.bor(out, bit.lshift(math.floor(ca + (cb - ca) * f + 0.5), shift))
	end
	return out
end

local function to_int(h)
	return tonumber(h:sub(2), 16)
end

local defined = false
local function highlights()
	if defined then
		return
	end
	defined = true
	local c = T.c
	local stops = { c.blue, c.sapphire, c.sky, c.teal, c.lavender, c.mauve, c.lavender, c.sky }
	for i = 0, STEPS - 1 do
		local p = i / STEPS * #stops
		local a = to_int(stops[math.floor(p) % #stops + 1])
		local b = to_int(stops[(math.floor(p) + 1) % #stops + 1])
		vim.api.nvim_set_hl(0, "NixLogo" .. i, { fg = hex(mix(a, b, p - math.floor(p))) })
	end
	vim.api.nvim_set_hl(0, "NixLogoShadow", { fg = c.surface1 })
	vim.api.nvim_set_hl(0, "NixLogoShine", { fg = "#ffffff", bold = true })
	vim.api.nvim_set_hl(0, "NixLogoGlow", { fg = c.yellow })
end

local cell_cache = {}
local function cell_hl(top, bot, shine)
	local key = top .. bot .. (shine and "!" or "")
	if cell_cache[key] then
		return cell_cache[key]
	end
	local function col(k)
		if k == "." then
			return T.c.base
		end
		local v = PALETTE[k]
		if shine and k ~= "k" then
			v = hex(mix(to_int(v), 0xffffff, 0.45))
		end
		return v
	end
	local name = "NixIcon_" .. (top == "." and "_" or top) .. (bot == "." and "_" or bot) .. (shine and "S" or "")
	vim.api.nvim_set_hl(0, name, { fg = col(top), bg = col(bot) })
	cell_cache[key] = name
	return name
end

local function star_frame(ch, t, x, y)
	if ch ~= "y" and ch ~= "w" then
		return ch
	end
	local phase = (t + x * 7 + y * 13) % 48
	if phase < 6 then
		return ch == "w" and "y" or "."
	end
	return ch
end

local LETTERS_W = vim.fn.strdisplaywidth(LETTERS[1])
M.full = { width = #ICON[1] + 3 + LETTERS_W, height = #ICON / 2 }
M.letters = { width = LETTERS_W, height = #LETTERS }

function M.Logo(props)
	highlights()
	return m.component(function()
		local tick = m.signal(0)
		local stop = T.every(60, function()
			tick(tick() + 1)
		end)
		m.on_cleanup(stop)
		local shown = props.shown
		local rows = {}
		for i, line in ipairs(LETTERS) do
			rows[i] = vim.fn.split(line, "\\zs")
		end
		local with_icon = props.mode ~= "letters"
		local size = with_icon and M.full or M.letters
		local icon_w, icon_h = #ICON[1], #ICON / 2
		local left = with_icon and icon_w + 3 or 0
		local top = with_icon and math.floor((icon_h - #LETTERS) / 2) or 0
		return m.flex({
			justify = "center",
			m.canvas({
				width = size.width,
				height = size.height,
				display = "block",
				draw = function(ctx)
					local t = tick()
					local reveal = shown()
					local cycle = t % 90
					local band = cycle < 30 and (cycle / 30 * (icon_w + icon_h + 12) - 6) or -100
					for y = 0, with_icon and icon_h - 1 or -1 do
						if reveal * 2 > y then
							for x = 0, icon_w - 1 do
								local a = star_frame(ICON[2 * y + 1]:sub(x + 1, x + 1), t, x, 2 * y)
								local b = star_frame(ICON[2 * y + 2]:sub(x + 1, x + 1), t, x, 2 * y + 1)
								if a ~= "." or b ~= "." then
									local shine = math.abs(x + y - band) < 2
									ctx:set(x, y, "▀", cell_hl(a, b, shine))
								end
							end
						end
					end
					local lband = (with_icon and cycle < 30) and -100 or ((cycle - 30) / 30 * (#rows[1] + 16) - 8)
					for y, chars in ipairs(rows) do
						if reveal >= y then
							for k, ch in ipairs(chars) do
								if ch ~= " " then
									local hl
									if ch ~= "█" then
										hl = "NixLogoShadow"
									else
										local d = math.abs(k - lband - y)
										hl = d < 1.5 and "NixLogoShine"
											or d < 3 and "NixLogoGlow"
											or "NixLogo" .. math.floor(k * 0.6 - t * 0.5) % STEPS
									end
									ctx:set(left + k - 1, top + y - 1, ch, hl)
								end
							end
						end
					end
				end,
			}),
		})
	end)()
end

return M
