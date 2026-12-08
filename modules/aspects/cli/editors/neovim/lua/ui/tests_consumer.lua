local M = {
	results = {},
	running = {},
	started = nil,
	finished = nil,
	revision = 0,
	client = nil,
	subscribers = {},
}

local function bump()
	M.revision = M.revision + 1
	for _, fn in pairs(M.subscribers) do
		pcall(fn)
	end
end

function M.subscribe(key, fn)
	M.subscribers[key] = fn
end

function M.unsubscribe(key)
	M.subscribers[key] = nil
end

function M.consumer(client)
	M.client = client
	client.listeners.run = function(_, _, position_ids)
		M.started = os.time()
		M.finished = nil
		for _, id in ipairs(position_ids or {}) do
			M.running[id] = true
		end
		vim.schedule(bump)
	end
	client.listeners.results = function(_, results, partial)
		for id, r in pairs(results or {}) do
			M.results[id] = r
			M.running[id] = nil
		end
		if not partial and next(M.running) == nil then
			M.finished = os.time()
		end
		vim.schedule(bump)
	end
	client.listeners.discover_positions = function()
		vim.schedule(bump)
	end
	return M
end

return M
