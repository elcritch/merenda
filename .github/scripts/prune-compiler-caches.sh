#!/usr/bin/env bash
# Keep the cache just saved and any newer cache from an overlapping main run.
set -euo pipefail

prefix=${1:?expected compiler cache prefix}
key=${2:?expected saved cache key}
: "${GH_REPO:?}" "${GH_TOKEN:?}"

caches=$(gh api --paginate --slurp "repos/$GH_REPO/actions/caches?per_page=100")
current=$(jq -r --arg key "$key" '
  [.[].actions_caches[] | select(.ref == "refs/heads/main" and .key == $key)]
  | max_by(.created_at) | .created_at // empty
' <<< "$caches")
if [[ -z "$current" ]]; then
  echo "Saved cache $key is unavailable; retaining existing caches."
  exit 0
fi

while IFS= read -r id; do
  [[ -n "$id" ]] || continue
  gh cache delete "$id" --repo "$GH_REPO"
done < <(jq -r --arg prefix "$prefix" --arg current "$current" --arg key "$key" '
  .[].actions_caches[] | select(.ref == "refs/heads/main" and
    (.key | startswith($prefix)) and .key != $key and .created_at < $current) | .id
' <<< "$caches")
