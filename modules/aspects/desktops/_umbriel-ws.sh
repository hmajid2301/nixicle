cmd=$1
n=${2:-}
out=

workspaces=$(umbriel workspaces --json)

next=$(jq '[.[] | select(.named and (.name | test("^[0-9]+$"))) | .name | tonumber] | (max // 0) + 1' <<<"$workspaces")

# shellcheck disable=SC2016
ranked='
  map(select(.output != null and ($out == "" or .output == $out) and (.window_count > 0 or .active or .persistent)))
  | [.[] | select(.named | not)] as $unnamed
  | [.[] | select(.named and (.name | test("^[0-9]+$")))]
  | sort_by((.name | tonumber), .output, .index) + ($unnamed | sort_by(.output, .index))'

to_workspace() {
  local args
  local -a target
  args=$(jq -r --argjson n "$n" --arg next "$next" --arg out "$out" "$ranked"'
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
up | down)
  before=$(state)
  umbriel msg "window-focus-$cmd" 2>/dev/null || true
  [[ $before == "$(state)" ]] || exit 0
  out=$(jq -r '.[] | select(.focused) | .output // ""' <<<"$workspaces")
  rank=$(jq --arg out "$out" "$ranked"' | map(.focused) | index(true) // empty' <<<"$workspaces")
  if [[ -z $rank ]]; then
    if [[ $cmd == up ]]; then
      umbriel msg workspace-previous
    else
      umbriel msg workspace-next
    fi
    exit 0
  fi
  if [[ $cmd == up ]]; then
    n=$rank
  else
    n=$((rank + 2))
  fi
  if ((n >= 1)) && { [[ $(jq --argjson n "$n" --arg out "$out" "$ranked"' | .[$n - 1] != null' <<<"$workspaces") == true ]] || ((${before##* } > 0)); }; then
    to_workspace workspace-switch
  fi
  ;;
*) exit 2 ;;
esac
