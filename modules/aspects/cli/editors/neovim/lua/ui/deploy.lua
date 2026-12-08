local m = require("mochi")
local T = require("ui.theme")

local ic = T.ic
local hl = T.hl

local M = {}

local REPO = vim.uv.os_homedir() .. "/nixicle"

local HOSTS = {
	desktop = { icon = 0xf108, role = "workstation", color = "blue", user = "haseeb" },
	framework = { icon = 0xf109, role = "laptop", color = "mauve", user = "haseeb" },
	dell = { icon = 0xf109, role = "work laptop", color = "sapphire", user = "haseeb" },
	nas = { icon = 0xf01bc, role = "homelab storage", color = "teal", user = "nixos" },
	vps = { icon = 0xf048b, role = "public services", color = "peach", user = "nixos" },
	vm = { icon = 0xf1b2, role = "test vm", color = "overlay", user = "haseeb" },
}

local function hosts()
	local out = {}
	local dir = REPO .. "/hosts"
	for name, kind in vim.fs.dir(dir) do
		if kind == "directory" then
			out[#out + 1] = name
		end
	end
	table.sort(out)
	return out
end

local current

function M.open()
	if current and current.win:valid() then
		return
	end
	T.setup()
	local view, win = T.screen({ press_key = false })
	vim.bo[win.buf].filetype = "nixdeploy"
	current = { win = win }

	local names = hosts()
	local self_name = vim.uv.os_gethostname()
	local status = m.signal({})
	local ci = m.signal({})
	local revision = m.signal({})
	local sel = m.signal(1)
	local local_rev = m.signal(nil)
	local head = m.signal(nil)
	local toast = T.toast(m)
	local handles = {}

	local function track(h)
		if h then
			handles[#handles + 1] = h
		end
	end

	local function host()
		return names[sel()]
	end

	local function load_tailscale()
		track(T.job({ "tailscale", "status", "--json" }, function(stdout)
			local data = T.decode(stdout)
			if not data then
				return
			end
			local out = {}
			local function add(p, is_self)
				local name = (p.HostName or ""):lower()
				out[name] = {
					online = is_self or p.Online,
					ip = p.TailscaleIPs and p.TailscaleIPs[1] or "",
					os = p.OS,
					last_seen = p.LastSeen,
					relay = p.Relay,
					direct = p.CurAddr and p.CurAddr ~= "",
					rx = p.RxBytes,
					tx = p.TxBytes,
					is_self = is_self,
				}
			end
			add(data.Self or {}, true)
			for _, p in pairs(data.Peer or {}) do
				add(p, false)
			end
			status(out)
		end))
	end

	local function load_ci()
		T.forgejo("/api/v1/repos/hmajid2301/nixicle/actions/tasks?limit=60", function(stdout)
			local data = T.decode(stdout)
			if not data then
				return
			end
			local out = {}
			for _, t in ipairs(data.workflow_runs or {}) do
				local h = (t.name or ""):match("^build %((.-)%)$")
				if h and not out[h] then
					out[h] = { status = t.status, at = t.updated_at, run = t.run_number, url = t.url, sha = t.head_sha }
				end
			end
			ci(out)
		end)
	end

	local function load_revisions()
		local cur = vim.uv.fs_readlink("/run/current-system") or ""
		local_rev(cur:match("nixos%-system%-[^-]+%-(.+)$"))
		track(T.job({ "git", "-C", REPO, "log", "-1", "--format=%h %s" }, function(stdout)
			head(stdout and vim.trim(stdout) or nil)
		end))
		local out = {}
		out[self_name] = { system = cur, version = local_rev() }
		revision(out)
	end

	local function refresh()
		load_tailscale()
		load_ci()
		load_revisions()
	end

	local function info(name)
		return HOSTS[name] or { icon = 0xf233, role = "host", color = "text", user = "nixos" }
	end

	local function HostCard(i, name)
		local meta = info(name)
		local function on()
			return sel() == i
		end
		return m.block({
			border = "rounded",
			border_style = function()
				return on() and hl("CardFocus") or hl("CardBorder")
			end,
			style = function()
				return on() and hl("Card") or nil
			end,
			padding = { 0, 1 },
			min_width = 0,
			overflow_x = "hidden",
			m.flex({
				justify = "between",
				gap = 1,
				white_space = "nowrap",
				m.inline({
					m.inline(ic(meta.icon) .. "  ", hl(meta.color)),
					m.inline(name, hl("btext")),
					m.inline(name == self_name and "  (this)" or "", hl("Muted")),
				}),
				m.inline(function()
					local s = status()[name]
					if not s then
						return m.inline(" ○ unknown ", hl("KeyDim"))
					end
					return s.online and m.inline(" ● online ", hl("bggreen"))
						or m.inline(" ○ offline ", hl("bgred"))
				end),
			}),
			m.show(function()
				return view:rows() >= 30
			end, m.block(meta.role, hl("Muted"))),
			m.flex({
				gap = 1,
				white_space = "nowrap",
				m.inline(ic(0xf0318), hl("Dim")),
				m.inline(function()
					local s = status()[name]
					if not s then
						return "not on tailnet"
					end
					if s.online or s.is_self then
						return s.ip .. (s.direct and "  direct" or s.relay and ("  relay " .. s.relay) or "")
					end
					return s.ip .. "  seen " .. T.ago(s.last_seen) .. " ago"
				end, hl("subtext")),
			}),
			m.flex({
				gap = 1,
				white_space = "nowrap",
				overflow_x = "hidden",
				m.inline(ic(0xf0e7), hl("Dim")),
				function()
					local c = ci()[name]
					if not c then
						return m.inline("no CI build", hl("Muted"))
					end
					local ok = c.status == "success"
					local running = c.status == "running" or c.status == "waiting"
					return m.inline({
						running and m.loader({ name = "dots", style = hl("yellow") })
							or m.inline(ok and "✓" or "✗", ok and hl("green") or hl("red")),
						m.inline(" build #" .. c.run .. " ", hl("subtext")),
						m.inline(T.ago(c.at) .. " ago", hl("Muted")),
					})
				end,
			}),
			m.flex({
				gap = 1,
				white_space = "nowrap",
				overflow_x = "hidden",
				m.inline(ic(0xf1b2), hl("Dim")),
				T.nowrap(m, function()
					local r = revision()[name]
					return r and r.version or "ssh to read generation"
				end, function()
					return revision()[name] and hl("subtext") or hl("Dim")
				end),
			}),
		})
	end

	local function columns()
		local w = view:columns()
		return w >= 150 and 3 or w >= 90 and 2 or 1
	end

	view:render(m.block({
		position = "relative",
		overflow_x = "clip",
		height = function()
			return view:rows()
		end,
		T.TopBar(
			m,
			ic(0xf0450),
			"Deploy",
			"peach",
			m.inline({
				m.inline("  nixicle ", hl("btext")),
				m.inline(function()
					return head() or ""
				end, hl("Muted")),
			}),
			m.inline(function()
				local on, total = 0, 0
				for _, n in ipairs(names) do
					total = total + 1
					on = on + ((status()[n] or {}).online and 1 or 0)
				end
				return { m.inline(" " .. on .. "/" .. total .. " online ", hl("bggreen")) }
			end)
		),
		m.block({
			padding = function()
				return view:rows() >= 30 and { 1, 2 } or { 0, 1 }
			end,
			function()
				local cols_n = columns()
				local card_h = view:rows() >= 30 and 7 or 6
				local fit = math.max(1, math.floor((view:rows() - 9) / card_h)) * cols_n
				local sel_row = math.floor((sel() - 1) / cols_n)
				local first_row = math.max(0, sel_row - math.floor(fit / cols_n) + 1)
				local cards = {}
				for i, n in ipairs(names) do
					local row = math.floor((i - 1) / cols_n)
					if row >= first_row and #cards < fit then
						cards[#cards + 1] = HostCard(i, n)
					end
				end
				local cols = {}
				for _ = 1, columns() do
					cols[#cols + 1] = "1fr"
				end
				return m.grid({ columns = cols, gap = { 0, 2 }, cards })
			end,
			m.block({
				margin_top = 1,
				border = "rounded",
				border_style = hl("CardBorder"),
				padding = { 0, 1 },
				m.flex({
					justify = "between",
					white_space = "nowrap",
					m.inline({ m.inline(ic(0xf0450) .. " ", hl("peach")), m.inline("Actions", hl("CardTitle")) }),
					m.inline(function()
						return "for " .. (host() or "")
					end, hl("Muted")),
				}),
				m.flex({
					gap = 3,
					wrap = true,
					m.inline({ m.inline(" b ", hl("Key")), m.inline(" build", hl("text")) }),
					m.inline({ m.inline(" d ", hl("Key")), m.inline(" deploy-rs", hl("text")) }),
					m.inline({ m.inline(" s ", hl("KeyDim")), m.inline(" ssh", hl("text")) }),
					m.inline({ m.inline(" g ", hl("KeyDim")), m.inline(" read generation", hl("text")) }),
					m.inline({ m.inline(" o ", hl("KeyDim")), m.inline(" CI run", hl("text")) }),
				}),
			}),
		}),
		m.block({
			position = "absolute",
			bottom = 0,
			left = 0,
			right = 0,
			T.Hints(m, { { "h/j/k/l", "host" }, { "R", "refresh" }, { "q", "close" } }),
		}),
		toast.view(),
	}))

	refresh()
	local stop = T.every(15000, load_tailscale)

	local function terminal(cmd)
		vim.cmd("botright split | resize 18")
		vim.cmd.terminal(cmd)
		vim.cmd.startinsert()
	end

	local function build()
		local h = host()
		terminal(("cd %s && task build HOST=%s"):format(vim.fn.shellescape(REPO), h))
	end

	local function deploy()
		local h = host()
		local meta = info(h)
		local s = status()[h]
		if s and not s.online then
			toast.show("✗  " .. h .. " is offline", "red")
			return
		end
		local cmd = ("cd %s && nix develop -c deploy .#%s --hostname %s --ssh-user %s --remote-build --skip-checks"):format(
			vim.fn.shellescape(REPO),
			h,
			h,
			meta.user
		)
		vim.ui.select({ "No", "Yes, activate " .. h }, {
			prompt = ("deploy-rs %s as %s (remote build)?"):format(h, meta.user),
		}, function(choice)
			if choice and choice:match("^Yes") then
				terminal(cmd)
			end
		end)
	end

	local function read_generation()
		local h = host()
		if h == self_name then
			return
		end
		toast.show("ssh " .. h .. "…", "yellow")
		track(T.job({
			"ssh",
			"-o",
			"BatchMode=yes",
			"-o",
			"ConnectTimeout=5",
			info(h).user .. "@" .. h,
			"readlink /run/current-system",
		}, function(stdout, res)
			if not stdout then
				local msg = (res.stderr or ""):match("login%.tailscale%.com") and "approve Tailscale SSH first (s)"
					or vim.trim(res.stderr or "ssh failed"):gsub("\n.*", "")
				toast.show("✗  " .. msg, "red")
				return
			end
			local r = vim.deepcopy(revision())
			r[h] = { version = vim.trim(stdout):match("nixos%-system%-[^-]+%-(.+)$") }
			revision(r)
			toast.show("✓  " .. h .. " generation read", "green")
		end))
	end

	local function move(d)
		sel(math.max(1, math.min(#names, sel() + d)))
	end

	local function map(lhs, fn)
		win:map("n", lhs, fn, { nowait = true })
	end
	map("j", function()
		move(columns())
	end)
	map("k", function()
		move(-columns())
	end)
	map("l", function()
		move(1)
	end)
	map("h", function()
		move(-1)
	end)
	map("<Tab>", function()
		sel(sel() % #names + 1)
	end)
	map("b", build)
	map("d", deploy)
	map("<CR>", deploy)
	map("s", function()
		terminal("ssh " .. info(host()).user .. "@" .. host())
	end)
	map("g", read_generation)
	map("o", function()
		local c = ci()[host()]
		if c then
			vim.ui.open(c.url)
		end
	end)
	map("R", refresh)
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
