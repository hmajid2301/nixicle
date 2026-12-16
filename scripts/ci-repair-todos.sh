#!/usr/bin/env bash
set -euo pipefail

github_json() {
  local headers=(-H 'Accept: application/vnd.github+json' -H 'User-Agent: nixicle-ci-repair')
  local token="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
  if [ -n "$token" ]; then headers+=(-H "Authorization: Bearer $token"); fi
  curl -fsS --max-time 30 "${headers[@]}" "https://api.github.com/repos/$1"
}

locked_node() {
  jq -ce --arg input "$1" '
    .nodes[.root].inputs[$input] as $node
    | select($node | type == "string")
    | .nodes[$node].locked
    | select(.type == "github" and (.rev | type == "string"))
  ' flake.lock
}

same_repo() {
  jq -e --arg repo "$2" '(.owner + "/" + .repo | ascii_downcase) == ($repo | ascii_downcase)' <<< "$1" >/dev/null
}

contains_merge() {
  local status
  status="$(github_json "$1/compare/$2...$3" | jq -er '.status')" || return 1
  case "$status" in ahead|identical) ;; *) return 1 ;; esac
}

resolve_github_url() {
  local repo ref
  [[ "$1" =~ ^github:([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)(/([A-Za-z0-9_.-]+))?$ ]] || return 1
  repo="${BASH_REMATCH[1]}"
  ref="${BASH_REMATCH[3]}"
  [ "${repo,,}" = "${2,,}" ] || return 1
  if [[ "$ref" =~ ^[0-9a-f]{40}$ ]]; then
    printf '%s\n' "$ref"
    return
  fi
  if [ -z "$ref" ]; then
    ref="$(github_json "$repo" | jq -er '.default_branch')" || return 1
  fi
  github_json "$repo/commits/$ref" | jq -er '.sha'
}

markers() {
  jq -nc --arg file "$1" --rawfile source "$1" '
    def found(kind; re; defaults):
      $source | match(re; "gm") | . as $match
      | (.captures | map({key: .name, value: .string}) | from_entries) as $c
      | defaults + $c + {kind: kind, file: $file,
          line: ($source[:$match.offset] | split("\n") | length),
          marker: $match.string, source: $source};
    def name: "[A-Za-z0-9_-]+";
    def repo: "[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+";
    def head: "(?:^|(?<=\\n))(?<indent>[ \\t]*)";
    (
      found("package";
        head + "# TODO\\(nixpkgs\\): pr=(?<pr>[1-9][0-9]*) input=(?<input>" + name + ") package=(?<package>[A-Za-z0-9_.-]+) target=(?<target>[^\\s]+)\\n\\k<indent># \\k<package>\\n";
        {repo: "NixOS/nixpkgs"}),
      found("package";
        head + "# TODO\\(upstream\\): pr=(?<repo>" + repo + ")#(?<pr>[1-9][0-9]*) input=(?<input>" + name + ") package=(?<package>[A-Za-z0-9_.-]+) target=(?<target>[^\\s]+)\\n\\k<indent># \\k<package>\\n";
        {}),
      found("input";
        head + "# TODO\\(upstream\\): pr=(?<repo>" + repo + ")#(?<pr>[1-9][0-9]*) input=(?<input>" + name + ") url=(?<url>github:[^\\s\"]+) target=(?<target>[^\\s]+)\\n\\k<indent>url = \"(?<old_url>[^\"\\n]+)\";\\n";
        {})
    )
    | .replacement = (if .kind == "package" then .indent + .package + "\n"
        else .indent + "url = " + (.url | tojson) + ";\n" end)
    | select(.kind == "package" or .url != .old_url)
  '
}

collect_candidates() {
  local file candidate kind repo input pr locked merge rev expression
  while IFS= read -r -d '' file; do
    [ ! -L "$file" ] || continue
    [ "$file" != flake.nix ] || continue
    while IFS= read -r candidate; do
      kind="$(jq -r '.kind' <<< "$candidate")"
      repo="$(jq -r '.repo' <<< "$candidate")"
      input="$(jq -r '.input' <<< "$candidate")"
      pr="$(jq -r '.pr' <<< "$candidate")"
      locked="$(locked_node "$input")" || continue
      merge="$(github_json "$repo/pulls/$pr" | jq -er 'select(.merged == true) | .merge_commit_sha | select(type == "string" and length > 0)')" || continue
      if [ "$kind" = package ]; then
        same_repo "$locked" "$repo" || continue
        rev="$(jq -r '.rev' <<< "$locked")"
      else
        rev="$(resolve_github_url "$(jq -r '.url' <<< "$candidate")" "$repo")" || continue
      fi
      contains_merge "$repo" "$merge" "$rev" || continue
      if [ "$kind" = package ]; then
        expression="$(jq -r --arg root "$PWD" '
          "let i = (builtins.getFlake " + ($root | tojson) + ").inputs." + (.input | tojson)
          + "; s = builtins.currentSystem; in i.legacyPackages.${s}." + .package
          + " or i.packages.${s}." + .package
        ' <<< "$candidate")"
        nix build --no-link --impure --expr "$expression" >&2 || continue
      fi
      jq -c --arg merge "$merge" --arg rev "$rev" '
        . + {merge_commit: $merge, locked_revision: $rev}
      ' <<< "$candidate"
      break
    done < <(markers "$file")
  done < <(git ls-files -z '*.nix')
}

check_patch() {
  local stats file count=0
  stats="$(mktemp)"
  if ! git apply --numstat -z < "$2" > "$stats"; then
    rm -f -- "$stats"
    return 1
  fi
  while IFS= read -r -d '' file; do
    file="${file#*$'\t'}"
    file="${file#*$'\t'}"
    if ! jq -e --arg file "$file" 'any(.[]; .file == $file)' "$1" >/dev/null; then
      rm -f -- "$stats"
      return 1
    fi
    count=$((count + 1))
  done < "$stats"
  rm -f -- "$stats"
  [ "$count" -gt 0 ]
}

relock() {
  local candidate input repo locked
  nix run .#write-flake >&2 || return 1
  while IFS= read -r candidate; do
    input="$(jq -r '.input' <<< "$candidate")"
    repo="$(jq -r '.repo' <<< "$candidate")"
    nix flake update "$input" >&2 || return 1
    locked="$(locked_node "$input")" || return 1
    same_repo "$locked" "$repo" || return 1
    contains_merge "$repo" "$(jq -r '.merge_commit' <<< "$candidate")" "$(jq -r '.rev' <<< "$locked")" || return 1
  done
}

validate() {
  local file candidate target count=0 inputs allowed
  [ -z "$(git diff HEAD --summary)" ] || return 1
  allowed="$(mktemp)"
  trap 'rm -f -- "$allowed"' RETURN
  while IFS= read -r -d '' file; do
    candidate="$(jq -ce --arg file "$file" '.[] | select(.file == $file)' "$1")" || return 1
    [ -f "$file" ] && [ ! -L "$file" ] || return 1
    jq -e --rawfile actual "$file" '
      .marker as $marker | (.source | index($marker)) as $offset
      | (.source[:$offset] + .replacement + .source[$offset + (.marker | length):]) == $actual
    ' <<< "$candidate" >/dev/null || return 1
    printf '%s\n' "$candidate" >> "$allowed"
    count=$((count + 1))
  done < <(git diff HEAD --name-only -z)
  [ "$count" -gt 0 ] || return 1
  inputs="$(jq -c 'select(.kind == "input")' "$allowed")"
  if [ -n "$inputs" ]; then
    relock <<< "$inputs" || return 1
    [ -z "$(git diff HEAD --summary)" ] || return 1
    git add -- flake.nix flake.lock || return 1
  fi
  while IFS= read -r -d '' file; do
    if [ -n "$inputs" ] && { [ "$file" = flake.nix ] || [ "$file" = flake.lock ]; }; then continue; fi
    jq -se --arg file "$file" 'any(.[]; .file == $file)' "$allowed" >/dev/null || return 1
  done < <(git diff HEAD --name-only -z)
  while IFS= read -r target; do
    nix build --no-link ".#$target" >&2 || return 1
  done < <(jq -r '.target' "$allowed")
}

case "${1:-}" in
  collect) collect_candidates | jq -s . ;;
  check-patch) check_patch "$2" "$3" ;;
  validate) validate "$2" ;;
  *) printf 'Expected collect, validate <candidates.json>, or check-patch <candidates.json> <patch>\n' >&2; exit 1 ;;
esac
