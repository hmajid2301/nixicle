vim.opt.runtimepath:prepend("modules/aspects/cli/editors/neovim")
local V = require("ui.review_view")
local m = require("mochi")
local T = require("ui.theme")
T.setup()
local changed = { path = "src/example.lua", status = "M", adds = 1, dels = 0, lang = "lua" }
local binary = { path = "image.png", binary = true, adds = 0, dels = 0 }
local hunk = { header = "@@ -0,0 +1 @@", file = changed }
local row = { kind = "line", id = "line", idx = 1, hunk = hunk, line = { new = 1, sign = "+", text = "return 42" } }

for _, mode in ipairs({ "Working Tree", "Pull Request" }) do
	local mappings = {}
	local view, win = V.open()
	assert(view ~= nil and V.open() == nil, "only one review can open at a time")
	local file = m.signal(changed)
	local width = m.signal(120)
	local fullscreen = m.signal(false)
	local notice = m.signal(nil)
	local action = mode == "Working Tree" and "Apply hunks" or "Submit review"
	local selection = m.signal(true)
	V.render(view, {
		header = m.block("Review · " .. mode),
		footer = { m.block(action) },
		height = function()
			return 12
		end,
		show_list = function()
			return width() >= 100 and not fullscreen()
		end,
		files = function()
			return { changed, binary }
		end,
		file = file,
		file_index = function()
			return file() == changed and 1 or 2
		end,
		goto_file = function(i)
			file(i == 1 and changed or binary)
		end,
		file_summary = function()
			return "2 files"
		end,
		file_status = function()
			return {}
		end,
		visible = function()
			return file() == changed and { row } or {}
		end,
		cursor_row = function()
			return row
		end,
		rows = function()
			return { row, { kind = "hunk" }, row }
		end,
		range = function()
			if selection() then
				return 1, 3
			end
		end,
		selection_hint = "c comment",
		annotation = function()
			return m.inline("!")
		end,
		diff_hints = function()
			return m.inline("Source hints")
		end,
		notice = function()
			return notice() and m.block(notice())
		end,
	})
	local function content()
		return table.concat(vim.api.nvim_buf_get_lines(win.buf, 0, -1, false), "\n")
	end
	local function expect(text, present)
		assert(
			vim.wait(500, function()
				return (content():find(text, 1, true) ~= nil) == present
			end),
			text .. "\n" .. content()
		)
	end
	expect("Files", true)
	expect("example.lua", true)
	expect("return 42", true)
	expect("+ return 42", true)
	expect(action, true)
	expect("VISUAL · 2 lines", true)
	selection(false)
	expect("VISUAL · 2 lines", false)
	expect(mode == "Working Tree" and "Submit review" or "Apply hunks", false)
	width(80)
	expect("Files", false)
	expect("return 42", true)
	width(120)
	fullscreen(true)
	expect("Files", false)
	file(binary)
	expect("Binary file, nothing to show", true)
	notice("Forge unavailable")
	expect("Forge unavailable", true)
	file(changed)
	for _, msg in ipairs({ "Fetching diff", "Forge unavailable", "No changes to review" }) do
		notice(msg)
		expect(msg, true)
	end
	local key = mode == "Working Tree" and "W" or "S"
	local moved, acted = false, false
	V.bind({
		map = function(_, _, lhs, fn)
			mappings[lhs] = fn
		end,
	}, {
		move = function(n)
			moved = n == 1
		end,
	}, {
		[key] = function()
			acted = true
		end,
	})
	mappings.j()
	mappings[key]()
	assert(moved and acted and not mappings[mode == "Working Tree" and "S" or "W"])
	win:close()
end
local function screen_contains(buf, text)
	assert(
		vim.wait(500, function()
			return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"):find(text, 1, true) ~= nil
		end),
		text .. "\n" .. table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
	)
end

local function keys(buf)
	local out = {}
	for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
		out[map.lhs] = map.callback
	end
	return out
end

local function controller_fixtures()
	local root = vim.fn.tempname()
	vim.fn.mkdir(root, "p")
	local ok, failure = xpcall(function()
		assert(vim.system({ "git", "init", "-q", root }):wait().code == 0)
		vim.fn.writefile({ "local fixture_line = 42" }, root .. "/fixture.lua")
		local worktree = require("ui.review")
		assert(worktree.open({ cwd = root }))
		local buf = vim.api.nvim_get_current_buf()
		screen_contains(buf, "fixture_line")
		local local_keys = keys(buf)
		assert(local_keys.W and local_keys.y and local_keys.Q and not local_keys.S and not local_keys.gr)
		local_keys.y()
		screen_contains(buf, "ACCEPTED")
		local_keys.q()
		assert(worktree.open({ cwd = root }))
		buf = vim.api.nvim_get_current_buf()
		screen_contains(buf, "ACCEPTED")
		keys(buf).q()

		local loaded, killed
		package.loaded["ui.forge"] = {
			get = function()
				return {
					icon = 0xf09b,
					pr = function(_, done)
						done({ title = "Fixture PR" })
					end,
					diff = function(_, done)
						loaded = done
						return {
							kill = function()
								killed = true
							end,
						}
					end,
					comments = function(_, done)
						done({})
					end,
				}
			end,
			from_remote = function()
				return nil
			end,
		}
		local pr = require("ui.pr")
		local ref = { forge = "github", path = "mochi-fixture/no-repository", number = 42 }
		assert(pr.open(ref))
		buf = vim.api.nvim_get_current_buf()
		screen_contains(buf, "fetching diff")
		assert(worktree.open({ cwd = root }) == nil)
		loaded(nil, "Fixture unavailable")
		screen_contains(buf, "Fixture unavailable")
		local forge_keys = keys(buf)
		forge_keys.R()
		loaded(table.concat({
			"diff --git a/fixture.lua b/fixture.lua",
			"--- a/fixture.lua",
			"+++ b/fixture.lua",
			"@@ -1 +1 @@",
			"-return 1",
			"+return 43",
		}, "\n"))
		screen_contains(buf, "return 43")
		assert(forge_keys.S and forge_keys.gr and forge_keys.Q and not forge_keys.W and not forge_keys.y)
		forge_keys.q()
		assert(killed, "closing a PR review must cancel its jobs")
		assert(worktree.open({ cwd = root }))
		keys(vim.api.nvim_get_current_buf()).q()
	end, debug.traceback)
	vim.fn.delete(root, "rf")
	assert(ok, failure)
end

controller_fixtures()
local function closed_window()
	local screen = T.screen
	T.screen = function()
		local buf = vim.api.nvim_create_buf(false, true)
		local id = vim.api.nvim_open_win(buf, false, { relative = "editor", row = 0, col = 0, width = 8, height = 1 })
		return {}, { win = id, buf = buf }
	end
	local _, win = V.open()
	T.screen = screen
	vim.api.nvim_win_close(win.win, true)
	vim.api.nvim_buf_delete(win.buf, { force = true })
	return setmetatable({ win }, { __mode = "v" })
end
local weak = closed_window()
collectgarbage("collect")
assert(weak[1] == nil, "shared Review keeps a strong reference to its closed window")
local R = require("ui.review")
local rejected = {
	key = "gone",
	lines = { { sign = " ", text = "a", old = 3, new = 3 }, { sign = "-", text = "b", old = 4 } },
}
local notes = R.notes({ { path = "src/example.lua", hunks = { rejected, { key = "kept", lines = {} } } } }, {
	marks = { gone = "rejected", kept = "accepted" },
	comments = {
		{ path = "src/example.lua", sign = "+", no = 7, label = "7", text = "rename" },
		{ path = "src/example.lua", sign = "-", no = 9, label = "8-9", text = "keep this" },
	},
})
assert(
	vim.deep_equal(notes, {
		{ path = "src/example.lua", line = 7, side = "new", text = "rename" },
		{ path = "src/example.lua", line = 9, side = "old", text = "Lines 8-9: keep this" },
		{ path = "src/example.lua", line = 4, side = "old", text = "Rejected: undo this hunk." },
	}),
	vim.inspect(notes)
)

local A = require("ui.agent_pick")
local job, calls, result = T.job, {}, nil
T.job = function(cmd, done)
	calls[#calls + 1] = cmd
	if #calls == 2 then
		return done(nil, { stderr = "no such line\nmore" })
	end
	done("", {})
end
A.review({ session = "s", window = "w" }, notes, function(ok, e)
	result = { ok, e }
end)
assert(
	vim.deep_equal(calls, {
		{ "tuios", "review", "note", "-s", "s", "-w", "w", "src/example.lua:7", "rename" },
		{
			"tuios",
			"review",
			"note",
			"-s",
			"s",
			"-w",
			"w",
			"--side",
			"old",
			"src/example.lua:9",
			"Lines 8-9: keep this",
		},
	}),
	vim.inspect(calls)
)
assert(vim.deep_equal(result, { false, "no such line" }), vim.inspect(result))
calls = {}
T.job = function(cmd, done)
	calls[#calls + 1] = cmd
	done("", {})
end
A.review({ session = "s", window = "w" }, notes, function(ok)
	result = ok
end)
assert(result == true and #calls == 4 and calls[4][3] == "send", vim.inspect(calls))
T.job = job
print("Shared Review and source fixtures passed")
