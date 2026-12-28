--!nonstrict

local GLYPH_FONT = "Symbols Nerd Font"
local FALLBACK = "\u{f05af}"
local MAX_GLYPHS = 2

local glyphs = {
  { "ghostty", "\u{f02a0}" },
  { "kitty", "\u{f489}" },
  { "firefox", "\u{f0239}" },
  { "chrom", "\u{f268}" },
  { "nautilus", "\u{f024b}" },
  { "luciole", "\u{f024b}" },
  { "slack", "\u{f04b1}" },
  { "discord", "\u{f066f}" },
  { "vesktop", "\u{f066f}" },
  { "spotify", "\u{f04c7}" },
  { "code", "\u{f0a1e}" },
  { "bitwarden", "\u{f033e}" },
  { "thunderbird", "\u{f01ee}" },
}

local function glyphFor(appId)
  local id = string.lower(appId or "")
  for _, entry in ipairs(glyphs) do
    if string.find(id, entry[1], 1, true) then
      return entry[2]
    end
  end
  return FALLBACK
end

local compositor = noctalia.compositor.name()
local output = nil
local workspaces = {}
local windows = {}

local function str(value)
  return type(value) == "string" and value ~= "" and value or nil
end

local function switchTo(ws)
  if compositor == "umbriel" then
    noctalia.umbriel.action({
      action = "workspace-switch",
      workspace = ws.named and ws.name or ws.idx,
      output = not ws.named and ws.output or nil,
    })
  else
    local function focusWorkspace()
      noctalia.runAsync({ "niri", "msg", "action", "focus-workspace", tostring(ws.idx) })
    end
    noctalia.runAsync({ "niri", "msg", "-j", "focused-output" }, function(result)
      local focused = result and result.exitCode == 0 and noctalia.json.decode(result.stdout)
      if type(focused) == "table" and focused.name == ws.output then
        focusWorkspace()
      else
        noctalia.runAsync({ "niri", "msg", "action", "focus-monitor", ws.output }, focusWorkspace)
      end
    end)
  end
end

local function appsOn(ws)
  local apps, seen = {}, {}
  local function add(window)
    local glyph = glyphFor(window.app)
    if not seen[glyph] and #apps < MAX_GLYPHS then
      seen[glyph] = true
      apps[#apps + 1] = glyph
    end
  end
  for _, window in pairs(windows) do
    if window.workspace == ws.id and window.focused then
      add(window)
    end
  end
  for _, window in pairs(windows) do
    if window.workspace == ws.id then
      add(window)
    end
  end
  return apps
end

local function rankLabels(shown)
  local numbered = {}
  for _, ws in ipairs(shown) do
    if ws.num or not ws.named then
      numbered[#numbered + 1] = ws
    end
  end
  table.sort(numbered, function(a, b)
    local aNum, bNum = a.num or math.huge, b.num or math.huge
    if aNum ~= bNum then
      return aNum < bNum
    end
    if a.output ~= b.output then
      return a.output < b.output
    end
    return a.idx < b.idx
  end)
  for rank, ws in ipairs(numbered) do
    ws.rank = rank
    ws.label = tostring(rank)
  end
end

local function render()
  local shown = {}
  for _, ws in pairs(workspaces) do
    ws.apps = appsOn(ws)
    if ws.active or ws.persistent or ws.occupied or (ws.occupied == nil and #ws.apps > 0) then
      shown[#shown + 1] = ws
    end
  end
  if compositor == "umbriel" then
    rankLabels(shown)
  end
  local list = {}
  for _, ws in ipairs(shown) do
    if output == nil or ws.output == output then
      list[#list + 1] = ws
    end
  end
  table.sort(list, function(a, b)
    if a.rank or b.rank then
      return (a.rank or math.huge) < (b.rank or math.huge)
    end
    if a.output ~= b.output then
      return a.output < b.output
    end
    return a.idx < b.idx
  end)

  local pills = {}
  for _, ws in ipairs(list) do
    local urgent = ws.urgent and not ws.active
    local fill = urgent and "error" or ws.active and "primary" or "surface_variant"
    local accent = urgent and "error" or ws.active and "primary" or "primary/0.4"
    local onAccent = (urgent and "on_error") or (ws.active and "on_primary") or "on_surface"
    local glyphText = #ws.apps > 0 and table.concat(ws.apps, " ") or FALLBACK
    pills[#pills + 1] = ui.row({
      key = tostring(ws.id),
      align = "center",
      radius = 6,
      fill = fill,
      onClick = function() switchTo(ws) end,
      tooltip = "Workspace " .. ws.label,
    }, {
      ui.row({ align = "center", paddingH = 6, paddingV = 1, radius = 6, fill = accent }, {
        ui.label({ text = glyphText, fontFamily = GLYPH_FONT, color = onAccent }),
      }),
      ui.row({ align = "center", paddingH = 6 }, {
        ui.label({
          text = ws.label,
          fontWeight = "bold",
          color = onAccent,
        }),
      }),
    })
  end
  barWidget.render(ui.row({ gap = 4, align = "center" }, pills))
end

local function setUmbrielWorkspaces(data)
  workspaces = {}
  for _, ws in ipairs(data) do
    if type(ws.output) == "string" then
      local idx = tonumber(ws.index) or 0
      local name = str(ws.name)
      local named = ws.named == true and name ~= nil
      workspaces[ws.id] = {
        id = ws.id,
        idx = idx,
        name = name,
        named = named,
        num = named and string.match(name, "^[0-9]+$") and tonumber(name) or nil,
        label = named and name or tostring(idx),
        output = ws.output,
        active = ws.active == true,
        persistent = ws.persistent == true,
        occupied = (tonumber(ws.window_count) or 0) > 0,
      }
    end
  end
end

local function setUmbrielWindows(data)
  windows = {}
  for _, window in ipairs(data) do
    windows[window.id] = { workspace = window.workspace, app = window.app_id, focused = window.focused == true }
  end
end

local function niriWorkspace(ws)
  local name = str(ws.name)
  return {
    id = ws.id,
    idx = tonumber(ws.idx) or 0,
    label = name or tostring(ws.idx),
    output = ws.output or "",
    active = ws.is_active == true,
    urgent = ws.is_urgent == true,
    activeWindow = ws.active_window_id,
  }
end

local function niriWindow(window)
  return { workspace = window.workspace_id, app = window.app_id }
end

local function markNiriFocus()
  for id, window in pairs(windows) do
    local ws = workspaces[window.workspace]
    window.focused = ws ~= nil and ws.activeWindow == id
  end
end

local function onNiri(event, data)
  if event == "WorkspacesChanged" then
    workspaces = {}
    for _, ws in ipairs(data.workspaces) do
      workspaces[ws.id] = niriWorkspace(ws)
    end
  elseif event == "WindowsChanged" then
    windows = {}
    for _, window in ipairs(data.windows) do
      windows[window.id] = niriWindow(window)
    end
  elseif event == "WindowOpenedOrChanged" then
    windows[data.window.id] = niriWindow(data.window)
  elseif event == "WindowClosed" then
    windows[data.id] = nil
  elseif event == "WorkspaceActivated" then
    local target = workspaces[data.id]
    if target then
      for _, ws in pairs(workspaces) do
        if ws.output == target.output then
          ws.active = ws == target
        end
      end
    end
  elseif event == "WorkspaceUrgencyChanged" then
    local ws = workspaces[data.id]
    if ws then
      ws.urgent = data.urgent == true
    end
  elseif event == "WorkspaceActiveWindowChanged" then
    local ws = workspaces[data.workspace_id]
    if ws then
      ws.activeWindow = data.active_window_id
    end
  else
    return false
  end
  markNiriFocus()
  return true
end

noctalia.compositor.subscribe({ events = { "workspaces", "windows" } }, function(event, data)
  if event == "reset" then
    workspaces, windows = {}, {}
  elseif compositor == "umbriel" and event == "workspaces" and type(data) == "table" then
    setUmbrielWorkspaces(data)
  elseif compositor == "umbriel" and event == "windows" and type(data) == "table" then
    setUmbrielWindows(data)
  elseif compositor ~= "niri" or type(data) ~= "table" or not onNiri(event, data) then
    return
  end
  render()
end)

noctalia.setUpdateInterval(2000)

function update()
  local current = barWidget.outputName()
  if current ~= output then
    output = current
    render()
  end
end
