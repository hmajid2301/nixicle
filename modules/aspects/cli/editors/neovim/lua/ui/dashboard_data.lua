local T = require("ui.theme")

local M = {}

local ic = T.ic
local FORGEJO = "forgejo.haseebmajid.dev"

local LANGS = {
	{ "go.mod", ic(0xe627), "sky" },
	{ "flake.nix", ic(0xf313), "blue" },
	{ "Cargo.toml", ic(0xe7a8), "peach" },
	{ "package.json", ic(0xe628), "blue" },
	{ "pyproject.toml", ic(0xe606), "yellow" },
	{ "init.lua", ic(0xe620), "blue" },
}

local function lang_of(path)
	for _, l in ipairs(LANGS) do
		if vim.uv.fs_stat(path .. "/" .. l[1]) then
			return l[2], l[3]
		end
	end
	return ic(0xf07b), "lavender"
end

local function short_ago(secs)
	local diff = os.time() - secs
	if diff < 3600 then
		return math.max(1, math.floor(diff / 60)) .. "m"
	elseif diff < 86400 then
		return math.floor(diff / 3600) .. "h"
	end
	return math.floor(diff / 86400) .. "d"
end

local function candidates()
	local home = vim.uv.os_homedir()
	local dirs = { home .. "/nixicle" }
	local root = home .. "/projects"
	if vim.uv.fs_stat(root) then
		for name, kind in vim.fs.dir(root) do
			if kind == "directory" then
				dirs[#dirs + 1] = root .. "/" .. name
			end
		end
	end
	return dirs
end

function M.projects(limit, done)
	local out, pending = {}, 0
	local function finish()
		table.sort(out, function(a, b)
			return a.mtime > b.mtime
		end)
		done(vim.list_slice(out, 1, limit))
	end
	for _, path in ipairs(candidates()) do
		if vim.uv.fs_stat(path .. "/.git") then
			pending = pending + 1
			T.job({
				"git",
				"-C",
				path,
				"status",
				"--porcelain=v2",
				"--branch",
			}, function(stdout)
				local p = { path = path, name = vim.fs.basename(path), dirty = 0, ahead = 0, behind = 0, branch = "" }
				for line in (stdout or ""):gmatch("[^\n]+") do
					local head = line:match("^# branch%.head (.+)")
					local a, b = line:match("^# branch%.ab %+(%d+) %-(%d+)")
					if head then
						p.branch = head
					elseif a then
						p.ahead, p.behind = tonumber(a), tonumber(b)
					elseif not line:match("^#") then
						p.dirty = p.dirty + 1
					end
				end
				local st = vim.uv.fs_stat(path .. "/.git/index") or vim.uv.fs_stat(path .. "/.git")
				p.mtime = st and st.mtime.sec or 0
				p.ago = short_ago(p.mtime)
				p.icon, p.icon_hl = lang_of(path)
				out[#out + 1] = p
				pending = pending - 1
				if pending == 0 then
					finish()
				end
			end)
		end
	end
	if pending == 0 then
		finish()
	end
end

local function forgejo_token()
	local file = vim.uv.os_homedir() .. "/.local/share/forgejo-cli/keys.json"
	local fd = io.open(file)
	if not fd then
		return nil
	end
	local ok, data = pcall(vim.json.decode, fd:read("*a"))
	fd:close()
	local host = ok and data.hosts and data.hosts[FORGEJO]
	return host and host.token
end

local function review_state(pr)
	if pr.draft or pr.isDraft then
		return "draft"
	end
	local d = pr.reviewDecision
	if d == "APPROVED" then
		return "approved"
	elseif d == "CHANGES_REQUESTED" then
		return "changes"
	end
	return "open"
end

function M.prs(source, done)
	if source == "github" then
		return T.job({
			"gh",
			"search",
			"prs",
			"--author",
			"@me",
			"--state",
			"open",
			"--sort",
			"updated",
			"--limit",
			"8",
			"--json",
			"number,title,repository,url,updatedAt,isDraft",
		}, function(stdout, res)
			if not stdout then
				return done(nil, vim.trim(res.stderr or "gh failed"))
			end
			local ok, list = pcall(vim.json.decode, stdout)
			if not ok then
				return done(nil, "bad gh output")
			end
			local out = {}
			for _, p in ipairs(list) do
				out[#out + 1] = {
					num = p.number,
					title = p.title,
					repo = p.repository.name,
					url = p.url,
					ago = T.ago(p.updatedAt),
					state = review_state(p),
				}
			end
			done(out)
		end)
	end
	return M.forgejo_prs(done, true)
end

function M.forgejo_prs(done, retry)
	local token = forgejo_token()
	if not token then
		return done(nil, "run `fj auth login`")
	end
	return T.job({
		"curl",
		"-fsS",
		"--max-time",
		"10",
		"-H",
		"Authorization: token " .. token,
		("https://%s/api/v1/repos/issues/search?type=pulls&state=open&created=true&limit=8"):format(FORGEJO),
	}, function(stdout, res)
		if not stdout and retry and (res.stderr or ""):match("40[13]") then
			return T.job({ "fj", "-H", FORGEJO, "whoami" }, function()
				M.forgejo_prs(done, false)
			end)
		end
		if not stdout then
			return done(nil, (res.stderr or ""):match("40[13]") and "run `fj auth login`" or "forgejo unreachable")
		end
		local ok, list = pcall(vim.json.decode, stdout)
		if not ok or type(list) ~= "table" then
			return done(nil, "bad forgejo output")
		end
		local out = {}
		for _, p in ipairs(list) do
			out[#out + 1] = {
				num = p.number,
				title = p.title,
				repo = p.repository and p.repository.name or "",
				url = p.html_url,
				ago = T.ago(p.updated_at),
				state = (p.title or ""):match("^WIP") and "draft" or "open",
			}
		end
		done(out)
	end)
end

local function jira_config()
	local file = vim.env.JIRA_CONFIG_FILE or (vim.uv.os_homedir() .. "/.config/.jira/.config.yml")
	return vim.uv.fs_stat(file) and file or nil
end

function M.jira_enabled()
	return vim.fn.executable("jira") == 1 and jira_config() ~= nil
end

local STATUS = {
	["to do"] = "todo",
	["open"] = "todo",
	["backlog"] = "todo",
	["selected for development"] = "todo",
	["in progress"] = "prog",
	["in review"] = "review",
	["code review"] = "review",
	["review"] = "review",
	["done"] = "done",
	["closed"] = "done",
	["resolved"] = "done",
}

function M.jira(done)
	if not M.jira_enabled() then
		return done(nil)
	end
	T.job({
		"jira",
		"issue",
		"list",
		"-q",
		"assignee = currentUser() AND sprint in openSprints() ORDER BY status DESC, priority DESC",
		"--raw",
		"--paginate",
		"20",
	}, function(stdout)
		if not stdout then
			return done(nil)
		end
		local ok, list = pcall(vim.json.decode, stdout)
		if not ok or type(list) ~= "table" then
			return done(nil)
		end
		local issues, sprint = {}, nil
		for _, it in ipairs(list) do
			local f = it.fields or {}
			local status = f.status and f.status.name or ""
			issues[#issues + 1] = {
				key = it.key,
				title = f.summary or "",
				status = STATUS[status:lower()] or "prog",
				status_name = status,
				prio = f.priority and f.priority.name or "Medium",
			}
			for _, s in ipairs(f.customfield_10020 or f.sprint and { f.sprint } or {}) do
				if type(s) == "table" and s.state == "active" then
					sprint = { name = s.name, ends = s.endDate }
				end
			end
		end
		done({ issues = issues, sprint = sprint })
	end)
end

function M.todos(limit)
	local dir = vim.uv.os_homedir() .. "/projects/notes/journals/weekly"
	if not vim.uv.fs_stat(dir) then
		return {}
	end
	local latest
	for name, kind in vim.fs.dir(dir) do
		if kind == "file" and name:match("%.md$") and (not latest or name > latest) then
			latest = name
		end
	end
	if not latest then
		return {}
	end
	local out = {}
	for line in io.lines(dir .. "/" .. latest) do
		local indent, text = line:match("^(%s*)%- %[ %] (.+)")
		if text and #indent <= 2 then
			out[#out + 1] = { text = text, file = dir .. "/" .. latest }
			if #out >= limit then
				break
			end
		end
	end
	return out
end

function M.greeting()
	local h = tonumber(os.date("%H"))
	if h < 12 then
		return "Good morning"
	elseif h < 18 then
		return "Good afternoon"
	end
	return "Good evening"
end

function M.plugin_count()
	local n = 0
	for _, p in ipairs(vim.api.nvim_list_runtime_paths()) do
		if p:match("vimplugin") or p:match("/pack/") then
			n = n + 1
		end
	end
	return n
end

return M
