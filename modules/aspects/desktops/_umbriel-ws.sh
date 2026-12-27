cmd=$1
n=${2:-}

workspaces=$(umbriel workspaces --json)

next=$(jq '[.[] | select(.named and (.name | test("^[0-9]+$"))) | .name | tonumber] | (max // 0) + 1' <<<"$workspaces")

to_workspace() {
  local args
  local -a target
  args=$(jq -r --argjson n "$n" --arg next "$next" '
    map(select(.window_count > 0 or .active or .persistent))
    | [.[] | select(.named | not)] as $unnamed
    | [.[] | select(.named and (.name | test("^[0-9]+$")))]
    | sort_by((.name | tonumber), .output, .index) + ($unnamed | sort_by(.output, .index))
    | .[$n - 1]
    | if . == null then [$next, "--create"]
      elif .named then [.name, "--create"]
      else ["--index", .index, "--output", .output]
      end | .[]' <<<"$workspaces")
  mapfile -t target <<<"$args"
  umbriel msg "$1" "${target[@]}"
}

state() {
  umbriel workspaces --json | jq -r '.[] | select(.focused) | "\(.id) \(.focused_window) \(.window_count)"'
}

case $cmd in
goto) to_workspace workspace-switch ;;
move) to_workspace window-move-to-workspace-silent ;;
column) to_workspace column-move-to-workspace ;;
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
