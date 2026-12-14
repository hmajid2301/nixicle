local M = {}

function M.lang_for(path)
	local ft = vim.filetype.match({ filename = path })
	if not ft then
		return nil
	end
	local lang = vim.treesitter.language.get_lang(ft) or ft
	local ok = pcall(vim.treesitter.language.add, lang)
	return ok and lang or nil
end

function M.parse(text)
	local files, file, hunk = {}, nil, nil
	local old_no, new_no = 0, 0
	for line in (text .. "\n"):gmatch("(.-)\n") do
		local b = line:match("^diff %-%-git a/.- b/(.*)$")
		if b then
			file = { path = b, status = "M", header = { line }, hunks = {}, adds = 0, dels = 0 }
			files[#files + 1] = file
			hunk = nil
		elseif file and not hunk and not line:match("^@@") then
			file.header[#file.header + 1] = line
			if line:match("^new file mode") then
				file.status = "A"
			elseif line:match("^deleted file mode") then
				file.status = "D"
			elseif line:match("^rename from ") then
				file.old_path = line:match("^rename from (.*)$")
			elseif line:match("^rename to ") then
				file.path = line:match("^rename to (.*)$")
				file.status = "R"
			elseif line:match("^Binary files") then
				file.binary = true
			end
		elseif file then
			local os_, oc, ns, nc, ctx = line:match("^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@ ?(.*)$")
			if os_ then
				old_no, new_no = tonumber(os_), tonumber(ns)
				hunk = {
					header = ("@@ -%s,%s +%s,%s @@"):format(os_, oc ~= "" and oc or "1", ns, nc ~= "" and nc or "1"),
					context = ctx,
					raw = { line },
					lines = {},
					file = file,
				}
				hunk.key = file.path .. hunk.header
				file.hunks[#file.hunks + 1] = hunk
			elseif hunk and line ~= "" or (hunk and line == "") then
				local sign = line:sub(1, 1)
				hunk.raw[#hunk.raw + 1] = line
				if sign == "+" then
					hunk.lines[#hunk.lines + 1] =
						{ sign = "+", text = line:sub(2), new = new_no, op = old_no, np = new_no }
					new_no = new_no + 1
					file.adds = file.adds + 1
				elseif sign == "-" then
					hunk.lines[#hunk.lines + 1] =
						{ sign = "-", text = line:sub(2), old = old_no, op = old_no, np = new_no }
					old_no = old_no + 1
					file.dels = file.dels + 1
				elseif sign == " " or line == "" then
					hunk.lines[#hunk.lines + 1] =
						{ sign = " ", text = line:sub(2), old = old_no, new = new_no, op = old_no, np = new_no }
					old_no, new_no = old_no + 1, new_no + 1
				end
			end
		end
	end
	return files
end

return M
