local T = require("ui.theme")

local ic = T.ic
local hl = T.hl

local M = {}

local chosen

function M.pick(cwd, done)
	T.job({ "tuios", "list-agents", "--all-sessions", "--json" }, function(stdout, res)
		local data = T.decode(stdout)
		if not data then
			return done(nil, vim.trim(res.stderr or "") ~= "" and vim.trim(res.stderr) or "tuios is not running")
		end
		local items = {}
		for _, a in ipairs(data.agents or {}) do
			if a.window_id ~= vim.env.TUIOS_PANE_ID then
				local here = a.cwd == cwd
				items[#items + 1] = {
					label = a.name or a.foreground or "agent",
					keywords = (a.session or "") .. " " .. (a.cwd or ""),
					prefix = {
						{
							("%-10s"):format((a.state or "?"):sub(1, 10)),
							hl(a.state == "idle" and "green" or "yellow"),
						},
						{ ("%-16s"):format((a.session or ""):sub(1, 16)), hl("mauve") },
					},
					suffix = { { vim.fn.fnamemodify(a.cwd or "", ":~"), here and hl("sapphire") or hl("Dim") } },
					value = { session = a.session, window = a.window_id, name = a.name or a.foreground or "agent" },
					here = here,
				}
			end
		end
		if #items == 0 then
			return done(nil, "No agent panes in tuios")
		end
		table.sort(items, function(x, y)
			return x.here and not y.here
		end)
		Mochi.picker({
			title = " " .. ic(0xf06a9) .. " Which agent? ",
			items = items,
			width = 0.6,
			dim = 0.5,
			on_select = function(v)
				vim.schedule(function()
					chosen = v
					done(v)
				end)
			end,
		})
	end)
end

function M.with(cwd, fn, err)
	if chosen then
		return fn(chosen)
	end
	M.pick(cwd, function(a, e)
		if a then
			fn(a)
		elseif e then
			err(e)
		end
	end)
end

function M.queue(a, body, done)
	return T.job({ "tuios", "queue", "-s", a.session, "-w", a.window, body }, function(stdout, res)
		done(stdout ~= nil, (vim.trim(res.stderr or ""):gsub("\n.*", "")))
	end)
end

function M.review(a, notes, done)
	local function step(i)
		local n = notes[i]
		local cmd = { "tuios", "review", n and "note" or "send", "-s", a.session, "-w", a.window }
		if n then
			if n.side == "old" then
				vim.list_extend(cmd, { "--side", "old" })
			end
			vim.list_extend(cmd, { n.path .. ":" .. n.line, n.text })
		end
		T.job(cmd, function(stdout, res)
			if not stdout then
				return done(false, (vim.trim(res.stderr or ""):gsub("\n.*", "")))
			end
			if n then
				return step(i + 1)
			end
			done(true)
		end)
	end
	step(1)
end

return M
