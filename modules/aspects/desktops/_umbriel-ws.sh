cmd=$1
n=${2:-}

workspaces=$(umbriel workspaces --json)

next=$(jq '[.[] | select(.named and (.name | test("^[0-9]+$"))) | .name | tonumber] | (max // 0) + 1' <<<"$workspaces")

target() {
  local name
  name=$(jq -r --argjson n "$1" '
    [.[] | select(.named and (.name | test("^[0-9]+$")) and (.window_count > 0 or .active)) | .name | tonumber]
    | sort | .[$n - 1] // empty' <<<"$workspaces")
  echo "${name:-$next}"
}

state() {
  umbriel workspaces --json | jq -r '.[] | select(.focused) | "\(.id) \(.focused_window) \(.window_count)"'
}

case $cmd in
goto) umbriel msg workspace-switch "$(target "$n")" --create ;;
move) umbriel msg window-move-to-workspace-silent "$(target "$n")" --create ;;
column) umbriel msg column-move-to-workspace "$(target "$n")" --create ;;
down)
  before=$(state)
  umbriel msg window-focus-or-workspace-down
  after=$(state)
  if [[ $before == "$after" && ${after##* } -gt 0 ]]; then
    umbriel msg workspace-switch "$next" --create
  fi
  ;;
*) exit 2 ;;
esac
