cmd=$1
n=${2:-}

workspaces=$(umbriel workspaces --json)

# shellcheck disable=SC2016
selectors='
  def numbered: .named and (.name | test("^[0-9]+$"));
  def next_number: ([.[] | select(numbered) | .name | tonumber] | max // 0) + 1;
  def ranked($out):
    map(select(.output != null and ($out == "" or .output == $out) and (.window_count > 0 or .active or .persistent)))
    | [.[] | select(.named | not)] as $unnamed
    | [.[] | select(numbered)]
    | sort_by((.name | tonumber), .output, .index) + ($unnamed | sort_by(.output, .index));
  def target($ws):
    if $ws == null then [next_number, "--create"]
    elif $ws.named then [$ws.name, "--create"]
    else ["--index", $ws.index, "--output", $ws.output]
    end;'

to_workspace() {
  local args
  local -a target
  args=$(jq -r --argjson n "$n" "$selectors"' target(ranked("")[$n - 1])[]' <<<"$workspaces")
  mapfile -t target <<<"$args"
  umbriel msg "$1" "${target[@]}"
}

case $cmd in
goto) to_workspace workspace-switch ;;
move) to_workspace window-move-to-workspace-silent ;;
column) to_workspace column-move-to-workspace ;;
up | down)
  umbriel msg "window-focus-$cmd" 2>/dev/null || true
  after=$(umbriel workspaces --json)
  args=$(printf '%s\n%s\n' "$workspaces" "$after" | jq -rs --arg direction "$cmd" "$selectors"'
    def focus_state: [.[] | select(.focused) | [.id, .focused_window, .window_count]];
    if (.[0] | focus_state) != (.[1] | focus_state) then empty else
      .[0] | (first(.[] | select(.focused)) // {}) as $focused
      | ranked($focused.output // "") as $ordered
      | ($ordered | map(.focused) | index(true)) as $rank
      | if $rank == null then
          if $direction == "up" then "workspace-previous" else "workspace-next" end
        else
          ($rank + (if $direction == "up" then -1 else 1 end)) as $index
          | if $index >= 0 and ($ordered[$index] != null or ($focused.window_count // 0) > 0) then
              (["workspace-switch"] + target($ordered[$index]))[]
            else empty end
        end
    end')
  if [[ -n $args ]]; then
    mapfile -t target <<<"$args"
    umbriel msg "${target[@]}"
  fi
  ;;
*) exit 2 ;;
esac
