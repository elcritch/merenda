#!/usr/bin/env bash
# Rerun the jobs GitHub dropped because no runner picked them up. Leave the run
# alone when anything else in it failed or was cancelled.
set -euo pipefail

run_id=${1:?expected a workflow run ID}
repo=${GH_REPO:?}
dropped='not acquired by Runner'

IFS=$'\t' read -r event attempt head_sha head_repo head_branch < <(
  gh api "repos/$repo/actions/runs/$run_id" --jq \
    '[.event, .run_attempt, .head_sha, .head_repository.full_name, .head_branch] | @tsv'
)
jobs=$(gh api --paginate "repos/$repo/actions/runs/$run_id/jobs?per_page=100" --jq \
  '.jobs[] | select(.conclusion != "success" and .conclusion != "skipped") | [.id, .name] | @tsv')
if [[ -z "$jobs" ]]; then
  echo "Every job passed or was skipped"
  exit 0
fi

while IFS=$'\t' read -r job name; do
  messages=$(gh api "repos/$repo/check-runs/$job/annotations" --jq '.[].message')
  if [[ "$messages" != *"$dropped"* ]]; then
    echo "Not rerunning: \"$name\" did not end for lack of a runner"
    exit 0
  fi
  echo "No runner picked up \"$name\""
done <<< "$jobs"

if [[ "$event" == pull_request ]]; then
  latest=$(gh api "repos/$head_repo/git/ref/heads/$head_branch" --jq .object.sha || true)
  if [[ "$latest" != "$head_sha" ]]; then
    echo "Not rerunning: the pull request has newer commits or its branch is gone"
    exit 0
  fi
fi

echo "Rerunning after attempt $attempt"
gh run rerun "$run_id" --failed --repo "$repo"
