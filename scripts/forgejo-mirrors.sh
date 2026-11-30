#!/usr/bin/env bash
# Ensure every converted Forgejo repo push-mirrors to GitLab (and GitHub where
# it has a repo there) and has renovate-bot as a collaborator (tickets 09, 12).
# REPO=x limits to one repo. ROTATE=1 recreates mirrors with the current
# tokens (the API has no update). DRY_RUN=1 prints the changes. Kept after the
# migration for token rotation.
set -euo pipefail

: "${FORGEJO_TOKEN:?need FORGEJO_TOKEN}"
forgejo="${FORGEJO_URL:-https://forgejo.haseebmajid.dev}/api/v1"
owner=hmajid2301
dir=$(dirname -- "${BASH_SOURCE[0]}")
secrets="$dir/../modules/secrets.yaml"

token() {
  local var=$1 key=$2
  if [ -n "${!var:-}" ]; then printf %s "${!var}"; else sops -d --extract "[\"$key\"]" "$secrets"; fi
}
gitlab_token=""
github_token=""

fj() { curl -sSf -H "Authorization: token $FORGEJO_TOKEN" -H 'Content-Type: application/json' "$@"; }
# Dry runs print the method and URL only: request bodies carry tokens.
run() {
  if [ -n "${DRY_RUN:-}" ]; then echo "would: $3 ${*: -1}"; else "$@" >/dev/null; fi
}

ensure_mirror() {
  local repo=$1 url=$2 user=$3 pass=$4 existing
  existing=$(jq -r --arg u "$url" '.[] | select(.remote_address == $u) | .remote_name' <<<"$mirrors")
  if [ -n "$existing" ] && [ -z "${ROTATE:-}" ]; then
    echo "$repo: mirror to $url exists"
    return
  fi
  [ -n "$existing" ] && run fj -X DELETE "$forgejo/repos/$owner/$repo/push_mirrors/$existing"
  run fj -X POST -d "$(jq -n \
    --arg url "$url" --arg user "$user" --arg pass "$pass" \
    '{remote_address: $url, remote_username: $user, remote_password: $pass,
      sync_on_commit: true, interval: "8h0m0s"}')" "$forgejo/repos/$owner/$repo/push_mirrors"
  echo "$repo: mirror to $url ${existing:+re}created"
}

has_renovate_config() {
  local f
  for f in renovate.json renovate.json5 .renovaterc .renovaterc.json .renovaterc.json5 \
    .github/renovate.json .github/renovate.json5 .gitlab/renovate.json .gitlab/renovate.json5 \
    .forgejo/renovate.json .forgejo/renovate.json5; do
    fj -o /dev/null "$forgejo/repos/$owner/$1/contents/$f" 2>/dev/null && return 0
  done
  return 1
}

grep -v '^#' "$dir/forgejo-repos.tsv" | while IFS=$'\t' read -r path name github _; do
  [ -z "${REPO:-}" ] || [ "$REPO" = "$name" ] || continue
  if [ "$(fj "$forgejo/repos/$owner/$name" | jq .mirror)" = true ]; then
    echo "$name: still a pull mirror, skipped"
    continue
  fi
  mirrors=$(fj "$forgejo/repos/$owner/$name/push_mirrors")

  [ -n "$gitlab_token" ] || gitlab_token=$(token FORGEJO_MIRROR_GITLAB_TOKEN forgejo_mirror_gitlab_token)
  ensure_mirror "$name" "https://gitlab.com/$path.git" oauth2 "$gitlab_token"
  if [ "$github" != - ]; then
    [ -n "$github_token" ] || github_token=$(token FORGEJO_MIRROR_GITHUB_TOKEN forgejo_mirror_github_token)
    ensure_mirror "$name" "https://github.com/$github.git" x-access-token "$github_token"
  fi

  perm=""
  if [ "$name" = nixicle-assets ]; then perm="read"; elif has_renovate_config "$name"; then perm="write"; fi
  if [ -n "$perm" ]; then
    run fj -X PUT -d "{\"permission\":\"$perm\"}" "$forgejo/repos/$owner/$name/collaborators/renovate-bot"
    echo "$name: renovate-bot $perm"
  fi
done
