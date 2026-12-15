local T = require("ui.theme")

local M = {}

local TIMEOUT = 30000

local function job(cmd, done, stdin)
	return T.job(cmd, function(stdout, res)
		if not stdout then
			local msg = vim.trim(res.stderr or "")
			return done(nil, msg ~= "" and msg or (cmd[1] .. " failed"))
		end
		done(stdout)
	end, { timeout = TIMEOUT, stdin = stdin and vim.json.encode(stdin) or nil })
end

local function json(cmd, done, stdin)
	return job(cmd, function(stdout, e)
		if not stdout then
			return done(nil, e)
		end
		local v = T.decode(stdout)
		if v == nil then
			return done(nil, "invalid JSON from " .. cmd[1])
		end
		done(v)
	end, stdin)
end

local function chain(steps, done)
	local i = 0
	local function step(_, e)
		if e then
			return done(nil, e)
		end
		i = i + 1
		if not steps[i] then
			return done(true)
		end
		steps[i](step)
	end
	step()
end

local function uri(s)
	return (s:gsub("[^%w%-%._~]", function(c)
		return ("%%%02X"):format(c:byte())
	end))
end

local github = {
	name = "github",
	icon = 0xf09b,
	color = "text",
	events = {
		{ "Comment", "COMMENT" },
		{ "Approve", "APPROVE" },
		{ "Request changes", "REQUEST_CHANGES" },
	},
}

local function gh(ref, rest)
	return ("repos/%s/pulls/%d%s"):format(ref.path, ref.number, rest or "")
end

function github.list(done)
	return json({
		"gh",
		"search",
		"prs",
		"--state=open",
		"--involves=@me",
		"--sort=updated",
		"--limit=50",
		"--json",
		"number,title,repository,author,updatedAt",
	}, function(list, e)
		if not list then
			return done(nil, e)
		end
		local out = {}
		for _, p in ipairs(list) do
			out[#out + 1] = {
				ref = { forge = "github", host = "github.com", path = p.repository.nameWithOwner, number = p.number },
				title = p.title,
				author = p.author and p.author.login or "",
				updated = p.updatedAt,
			}
		end
		done(out)
	end)
end

function github.pr(ref, done)
	return json({ "gh", "api", gh(ref) }, function(p, e)
		if not p then
			return done(nil, e)
		end
		done({
			title = p.title,
			author = p.user and p.user.login,
			base = p.base and p.base.ref,
			head = p.head and p.head.ref,
			sha = p.head and p.head.sha,
			url = p.html_url,
			body = p.body,
		})
	end)
end

function github.diff(ref, done)
	return job({ "gh", "api", "-H", "Accept: application/vnd.github.v3.diff", gh(ref) }, done)
end

local THREADS = [[
query($owner: String!, $name: String!, $number: Int!, $endCursor: String) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      reviewThreads(first: 100, after: $endCursor) {
        nodes { id isResolved comments(first: 1) { nodes { databaseId } } }
        pageInfo { hasNextPage endCursor }
      }
    }
  }
}]]

local function github_threads(ref, done)
	local owner, name = ref.path:match("^([^/]+)/(.+)$")
	return json({
		"gh",
		"api",
		"graphql",
		"--paginate",
		"--slurp",
		"-f",
		"owner=" .. owner,
		"-f",
		"name=" .. name,
		"-F",
		"number=" .. ref.number,
		"-f",
		"query=" .. THREADS,
	}, function(pages)
		local by_root = {}
		for _, page in ipairs(pages or {}) do
			local pr = vim.tbl_get(page, "data", "repository", "pullRequest", "reviewThreads", "nodes") or {}
			for _, t in ipairs(pr) do
				local root = vim.tbl_get(t, "comments", "nodes", 1, "databaseId")
				if root then
					by_root[tostring(root)] = { node = t.id, resolved = t.isResolved }
				end
			end
		end
		done(by_root)
	end)
end

function github.comments(ref, done)
	return json({ "gh", "api", "--paginate", "--slurp", gh(ref, "/comments?per_page=100") }, function(pages, e)
		if not pages then
			return done(nil, e)
		end
		github_threads(ref, function(by_root)
			local out = {}
			for _, page in ipairs(pages) do
				for _, c in ipairs(page) do
					local thread = tostring(c.in_reply_to_id or c.id)
					local t = by_root[thread] or {}
					out[#out + 1] = {
						thread = thread,
						node = t.node,
						reply = c.in_reply_to_id or c.id,
						path = c.path,
						side = c.side == "LEFT" and "old" or "new",
						line = c.line ~= vim.NIL and c.line or c.original_line or 0,
						start = c.start_line ~= vim.NIL and c.start_line or nil,
						outdated = c.line == vim.NIL or nil,
						resolved = t.resolved or nil,
						body = c.body or "",
						user = c.user and c.user.login or "?",
						created = c.created_at,
					}
				end
			end
			done(out)
		end)
	end)
end

function github.resolve(_, node, resolved, done)
	local op = resolved and "resolveReviewThread" or "unresolveReviewThread"
	return json({
		"gh",
		"api",
		"graphql",
		"-f",
		"id=" .. node,
		"-f",
		("query=mutation($id: ID!) { %s(input: { threadId: $id }) { thread { isResolved } } }"):format(op),
	}, done)
end

local function gh_side(side)
	return side == "old" and "LEFT" or "RIGHT"
end

function github.submit(ref, pr, event, body, drafts, done)
	local comments, steps = {}, {}
	for _, c in ipairs(drafts) do
		if c.reply then
			steps[#steps + 1] = function(next)
				json(
					{ "gh", "api", "-X", "POST", gh(ref, ("/comments/%d/replies"):format(c.reply)), "--input", "-" },
					next,
					{ body = c.body }
				)
			end
		else
			comments[#comments + 1] = {
				path = c.path,
				line = c.line,
				side = gh_side(c.side),
				start_line = c.start and c.start.line or nil,
				start_side = c.start and gh_side(c.start.side) or nil,
				body = c.body,
			}
		end
	end
	if #comments > 0 or event ~= "COMMENT" or vim.trim(body) ~= "" then
		table.insert(steps, 1, function(next)
			json({ "gh", "api", "-X", "POST", gh(ref, "/reviews"), "--input", "-" }, next, {
				commit_id = pr.sha,
				event = event,
				body = body,
				comments = comments,
			})
		end)
	end
	chain(steps, done)
end

local gitlab = {
	name = "gitlab",
	icon = 0xf296,
	color = "peach",
	events = {
		{ "Comment", "COMMENT" },
		{ "Approve", "APPROVE" },
	},
}

local function glab(ref, rest, ...)
	local cmd = { "glab", "api", "--hostname", ref.host or "gitlab.com" }
	vim.list_extend(cmd, { ... })
	cmd[#cmd + 1] = ("projects/%s/merge_requests/%d%s"):format(uri(ref.path), ref.number, rest or "")
	return cmd
end

local function gitlab_query(scope, done)
	return json({ "glab", "api", "merge_requests?state=opened&per_page=50&" .. scope }, done)
end

function gitlab.list(done)
	return json({ "glab", "api", "user" }, function(me, e)
		if not me then
			return done(nil, e)
		end
		local seen, out, left, failed = {}, {}, 2, nil
		local function add(list, err)
			failed = failed or err
			for _, p in ipairs(list or {}) do
				local key = p.references and p.references.full or tostring(p.id)
				if not seen[key] then
					seen[key] = true
					out[#out + 1] = {
						ref = {
							forge = "gitlab",
							host = (p.web_url or ""):match("^https?://([^/]+)") or "gitlab.com",
							path = key:match("^(.*)!%d+$") or "",
							number = p.iid,
						},
						title = p.title,
						author = p.author and p.author.username or "",
						updated = p.updated_at,
					}
				end
			end
			left = left - 1
			if left == 0 then
				if #out == 0 and failed then
					return done(nil, failed)
				end
				table.sort(out, function(a, b)
					return (a.updated or "") > (b.updated or "")
				end)
				done(out)
			end
		end
		gitlab_query("scope=created_by_me", add)
		gitlab_query("scope=all&reviewer_username=" .. uri(me.username), add)
	end)
end

function gitlab.pr(ref, done)
	return json(glab(ref), function(p, e)
		if not p then
			return done(nil, e)
		end
		done({
			title = p.title,
			author = p.author and p.author.username,
			base = p.target_branch,
			head = p.source_branch,
			sha = p.diff_refs and p.diff_refs.head_sha,
			refs = p.diff_refs,
			url = p.web_url,
			body = p.description,
		})
	end)
end

function gitlab.diff(ref, done)
	return json(glab(ref, "/diffs?per_page=100", "--paginate"), function(list, e)
		if not list then
			return done(nil, e)
		end
		local out = {}
		for _, f in ipairs(list) do
			out[#out + 1] = ("diff --git a/%s b/%s"):format(f.old_path, f.new_path)
			if f.new_file then
				out[#out + 1] = "new file mode " .. (f.b_mode or "100644")
			elseif f.deleted_file then
				out[#out + 1] = "deleted file mode " .. (f.a_mode or "100644")
			elseif f.renamed_file then
				out[#out + 1] = "rename from " .. f.old_path
				out[#out + 1] = "rename to " .. f.new_path
			end
			if f.too_large or f.collapsed then
				out[#out + 1] = "Binary files differ"
			else
				out[#out + 1] = (f.diff or ""):gsub("\n$", "")
			end
		end
		done(table.concat(out, "\n"))
	end)
end

function gitlab.comments(ref, done)
	return json(glab(ref, "/discussions?per_page=100", "--paginate"), function(list, e)
		if not list then
			return done(nil, e)
		end
		local function num(v)
			return v ~= vim.NIL and v or nil
		end
		local out = {}
		for _, d in ipairs(list) do
			local root = d.notes and d.notes[1]
			local pos = root and root.position
			if pos and pos ~= vim.NIL and not root.system then
				local new, old = num(pos.new_line), num(pos.old_line)
				local range = num(pos.line_range)
				local first = range and num(range.start)
				local start = first and (num(first.new_line) or num(first.old_line)) or nil
				for _, n in ipairs(d.notes) do
					if not n.system then
						out[#out + 1] = {
							thread = d.id,
							node = d.id,
							reply = d.id,
							path = new and pos.new_path or pos.old_path,
							side = new and "new" or "old",
							line = new or old or 0,
							start = start,
							resolved = root.resolved or nil,
							body = n.body or "",
							user = n.author and n.author.username or "?",
							created = n.created_at,
						}
					end
				end
			end
		end
		done(out)
	end)
end

function gitlab.resolve(ref, node, resolved, done)
	return json(
		glab(ref, ("/discussions/%s?resolved=%s"):format(node, tostring(resolved)), "-X", "PUT"),
		done
	)
end

local function sha1(text)
	local res = vim.system({ "sha1sum" }, { stdin = text, text = true }):wait()
	return (res.stdout or ""):match("^%x+") or ""
end

local function gl_point(c, at)
	return {
		line_code = ("%s_%d_%d"):format(sha1(c.path), at.op or at.old or 0, at.np or at.new or 0),
		type = at.new and not at.old and "new" or at.old and not at.new and "old" or nil,
		new_line = at.new,
		old_line = at.old,
	}
end

function gitlab.submit(ref, pr, event, body, drafts, done)
	local refs = pr.refs or {}
	local steps = {}
	for _, c in ipairs(drafts) do
		steps[#steps + 1] = function(next)
			if c.reply then
				return json(
					glab(ref, "/draft_notes", "-X", "POST", "--input", "-"),
					next,
					{ note = c.body, in_reply_to_discussion_id = c.reply }
				)
			end
			local position = {
				position_type = "text",
				base_sha = refs.base_sha,
				start_sha = refs.start_sha,
				head_sha = refs.head_sha,
				old_path = c.old_path or c.path,
				new_path = c.path,
				old_line = c.old,
				new_line = c.new,
			}
			if c.start then
				position.line_range = { start = gl_point(c, c.start), ["end"] = gl_point(c, c) }
			end
			json(glab(ref, "/draft_notes", "-X", "POST", "--input", "-"), next, { note = c.body, position = position })
		end
	end
	if vim.trim(body) ~= "" then
		steps[#steps + 1] = function(next)
			json(glab(ref, "/draft_notes", "-X", "POST", "--input", "-"), next, { note = body })
		end
	end
	if #steps > 0 then
		steps[#steps + 1] = function(next)
			job(glab(ref, "/draft_notes/bulk_publish", "-X", "POST"), next)
		end
	end
	if event == "APPROVE" then
		steps[#steps + 1] = function(next)
			json(glab(ref, "/approve", "-X", "POST", "--input", "-"), next, { sha = refs.head_sha })
		end
	end
	chain(steps, done)
end

local forgejo = {
	name = "forgejo",
	icon = 0xf335,
	color = "peach",
	events = {
		{ "Comment", "COMMENT" },
		{ "Approve", "APPROVED" },
		{ "Request changes", "REQUEST_CHANGES" },
	},
}

local function fj(ref, rest)
	return ("/api/v1/repos/%s/pulls/%d%s"):format(ref.path, ref.number, rest or "")
end

local function fj_json(path, done, req)
	return T.forgejo(path, function(stdout, e)
		if not stdout then
			return done(nil, e)
		end
		local v = T.decode(stdout)
		if v == nil then
			return done(nil, "invalid JSON from forgejo")
		end
		done(v)
	end, true, req)
end

function forgejo.list(done)
	return fj_json("/api/v1/repos/issues/search?type=pulls&state=open&limit=50", function(list, e)
		if not list then
			return done(nil, e)
		end
		local out = {}
		for _, p in ipairs(list) do
			local repo = p.repository or {}
			out[#out + 1] = {
				ref = { forge = "forgejo", host = T.FORGEJO, path = repo.full_name, number = p.number },
				title = p.title,
				author = p.user and p.user.login or "",
				updated = p.updated_at,
			}
		end
		done(out)
	end)
end

function forgejo.pr(ref, done)
	return fj_json(fj(ref), function(p, e)
		if not p then
			return done(nil, e)
		end
		done({
			title = p.title,
			author = p.user and p.user.login,
			base = p.base and p.base.ref,
			head = p.head and p.head.ref,
			sha = p.head and p.head.sha,
			url = p.html_url,
			body = p.body,
		})
	end)
end

function forgejo.diff(ref, done)
	return T.forgejo(fj(ref, ".diff"), done)
end

function forgejo.comments(ref, done)
	return fj_json(fj(ref, "/reviews"), function(reviews, e)
		if not reviews then
			return done(nil, e)
		end
		local out, left = {}, 0
		for _, r in ipairs(reviews) do
			if (r.comments_count or 0) > 0 then
				left = left + 1
				fj_json(fj(ref, ("/reviews/%d/comments"):format(r.id)), function(list)
					for _, c in ipairs(list or {}) do
						local pos = (c.position or 0) > 0 and c.position or nil
						local side, line = pos and "new" or "old", pos or c.original_position or 0
						out[#out + 1] = {
							id = c.id,
							thread = ("%s:%s:%d"):format(c.path, side, line),
							path = c.path,
							side = side,
							line = line,
							resolved = (c.resolver and c.resolver ~= vim.NIL) or nil,
							body = c.body or "",
							user = c.user and c.user.login or "?",
							created = c.created_at,
						}
					end
					left = left - 1
					if left == 0 then
						table.sort(out, function(a, b)
							return (a.created or "") < (b.created or "")
						end)
						done(out)
					end
				end)
			end
		end
		if left == 0 then
			done(out)
		end
	end)
end

function forgejo.submit(ref, pr, event, body, drafts, done)
	local comments = {}
	for _, c in ipairs(drafts) do
		local at = c.start or c
		local extra = c.start and c.start.side == c.side and c.line - c.start.line or 0
		comments[#comments + 1] = {
			path = c.path,
			body = c.body,
			new_position = at.side == "new" and at.line or 0,
			old_position = at.side == "old" and at.line or 0,
			extra_lines_count = extra > 0 and extra or nil,
		}
	end
	return fj_json(fj(ref, "/reviews"), done, {
		method = "POST",
		body = { event = event, body = body, commit_id = pr.sha, comments = comments },
	})
end

M.providers = { github = github, gitlab = gitlab, forgejo = forgejo }
M.order = { "forgejo", "github", "gitlab" }

function M.get(ref)
	return M.providers[ref.forge]
end

local function forge_of(host)
	if host:match("github") then
		return "github"
	elseif host:match("gitlab") then
		return "gitlab"
	end
	return "forgejo"
end

function M.from_remote(url)
	url = vim.trim(url):gsub("%.git$", ""):gsub("/$", "")
	local rest = url:gsub("^%w+://", ""):gsub("^[^@/]+@", "")
	local host, path = rest:match("^([^/:]+):%d+/(.+)$")
	if not host then
		host, path = rest:match("^([^/:]+)[:/](.+)$")
	end
	if not host then
		return nil
	end
	return { forge = forge_of(host), host = host, path = path }
end

function M.from_url(url)
	local host, path, n = url:match("^https?://([^/]+)/(.-)/%-/merge_requests/(%d+)")
	if host then
		return { forge = "gitlab", host = host, path = path, number = tonumber(n) }
	end
	host, path, n = url:match("^https?://([^/]+)/([^/]+/[^/]+)/pulls?/(%d+)")
	if host then
		return { forge = forge_of(host), host = host, path = path, number = tonumber(n) }
	end
end

function M.list_all(done)
	local out, errs, left = {}, {}, #M.order
	for _, name in ipairs(M.order) do
		M.providers[name].list(function(list, e)
			if list then
				vim.list_extend(out, list)
			else
				errs[#errs + 1] = name .. ": " .. (e or "failed")
			end
			left = left - 1
			if left == 0 then
				table.sort(out, function(a, b)
					return (a.updated or "") > (b.updated or "")
				end)
				done(out, errs)
			end
		end)
	end
end

return M
