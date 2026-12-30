#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

export WORKSPACES='[
  {"id":"local","name":"5","named":false,"output":"DP-3","index":3,"window_count":1},
  {"id":"third","name":"5","named":true,"output":"DP-3","index":1,"window_count":1},
  {"id":"first","name":"1","named":true,"output":"DP-2","index":1,"active":false,"persistent":true,"window_count":0},
  {"id":"empty","name":"8","named":true,"output":"DP-2","index":2,"window_count":0},
  {"id":"other","name":"6","named":false,"output":"DP-4","index":1,"active":true,"window_count":0},
  {"id":"second","name":"3","named":true,"output":"DP-2","index":3,"window_count":1},
  {"id":"spare","name":"7","named":false,"output":"DP-3","index":4,"window_count":0},
  {"id":"chat","name":"chat","named":true,"output":"DP-2","index":4,"window_count":1},
  {"id":"away","name":"0","named":true,"output":null,"index":null,"persistent":true,"window_count":0}
]'

umbriel() {
  case $1 in
    workspaces)
      if [[ ${TRACE_QUERIES:-} ]]; then printf 'workspaces\n' >&2; fi
      printf '%s\n' "$WORKSPACES"
      ;;
    msg)
      printf '%s\n' "${*:2}"
      [[ $2 != window-focus-* ]]
      ;;
    *) return 2 ;;
  esac
}
export -f umbriel

check_action() {
  local actual
  actual=$(bash -euo pipefail modules/aspects/desktops/_umbriel-ws.sh "$1" "$2" 2>&1)
  if [[ $actual != "$3" ]]; then
    printf '%s %s: expected %s, got %s\n' "$1" "$2" "$3" "$actual" >&2
    return 1
  fi
}

status=0
check_action goto 1 'workspace-switch 1 --create' || status=1
check_action goto 4 'workspace-switch --index 3 --output DP-3' || status=1
check_action move 5 'window-move-to-workspace-silent --index 1 --output DP-4' || status=1
check_action column 4 'column-move-to-workspace --index 3 --output DP-3' || status=1
check_action goto 2 'workspace-switch 3 --create' || status=1
check_action goto 6 'workspace-switch 9 --create' || status=1

focus() {
  WORKSPACES=$(jq -c --arg id "$1" --argjson count "${2:-1}" 'map(.focused = (.id == $id) | if .id == $id then .window_count = $count else . end)' <<<"$WORKSPACES")
}
(
  focus third
  check_action up '' 'window-focus-up' || exit 1
  check_action down '' $'window-focus-down\nworkspace-switch --index 3 --output DP-3' || exit 1
  focus local
  check_action up '' $'window-focus-up\nworkspace-switch 5 --create' || exit 1
  focus second
  TRACE_QUERIES=1 check_action up '' $'workspaces\nwindow-focus-up\nworkspaces\nworkspace-switch 1 --create' || exit 1
  check_action down '' $'window-focus-down\nworkspace-switch 9 --create' || exit 1
  focus first 0
  check_action up '' 'window-focus-up' || exit 1
  focus other 0
  check_action down '' 'window-focus-down' || exit 1
  focus other 1
  check_action down '' $'window-focus-down\nworkspace-switch 9 --create' || exit 1
  focus chat
  check_action up '' $'window-focus-up\nworkspace-previous' || exit 1
  check_action down '' $'window-focus-down\nworkspace-next' || exit 1
) || status=1

nvim --headless -u NONE -l /dev/stdin <<'LUA' || status=1
local emit, rendered
local output = 'DP-3'
noctalia = {
  compositor = {
    name = function() return 'umbriel' end,
    subscribe = function(_, callback) emit = callback end,
  },
  setUpdateInterval = function() end,
}
ui = {
  row = function(props, children) return { props = props, children = children } end,
  label = function() end,
}
barWidget = {
  outputName = function() return output end,
  render = function(row) rendered = row end,
}
dofile('modules/aspects/desktops/noctalia/_plugins/glyph-workspaces/widget.luau')
emit('workspaces', vim.json.decode(vim.env.WORKSPACES))
emit('windows', {
  { id = 'a', workspace = 'local', app_id = 'ghostty' },
  { id = 'b', workspace = 'third', app_id = 'ghostty' },
  { id = 'c', workspace = 'second', app_id = 'ghostty' },
})
local function check_labels(monitor, expected)
  output = monitor
  update()
  local pills = {}
  for _, pill in ipairs(rendered.children) do
    pills[#pills + 1] = pill.props.key .. ':' .. pill.props.tooltip
  end
  local actual = table.concat(pills, ', ')
  assert(actual == expected, monitor .. ': expected ' .. expected .. ', got ' .. actual)
end
check_labels('DP-3', 'third:Workspace 3, local:Workspace 4')
check_labels('DP-2', 'first:Workspace 1, second:Workspace 2, chat:Workspace chat')
check_labels('DP-4', 'other:Workspace 5')
LUA
exit "$status"
