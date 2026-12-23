#!/usr/bin/env bash
# Name and look up the record that a pull request run passed on macOS.
#
#   proof.sh name     print the record's artifact name for this run's files
#   proof.sh filter   print PROOF_MATRIX, without its macOS rows if a pull
#                     request run passed on macOS with the same files
#
# A squash merge usually puts on the default branch exactly the files that the
# pull request run tested. macOS runners are few, so such a push need not test
# them there again. The name is a hash over everything that decided the tested
# result: the files (as a Git tree, because the commits differ), the caller's
# workflow, the called workflow, and its inputs.
#
# `filter` must never cost coverage or fail a job. Whatever it cannot
# establish, it prints the matrix unchanged and says why.
set -euo pipefail

max_age=86400

note() { printf '::notice title=macOS on the default branch::%s\n' "$1" >&2; }

# GET one GitHub API path. A public repository can be read without the token's
# permission, but a refused token fails the request, so try both.
api() {
  local url=$GITHUB_API_URL/$1
  local -a request=(
    curl --fail --silent --show-error --location --max-time 10
    --header 'Accept: application/vnd.github+json'
  )
  if [[ -n ${GH_TOKEN:-} ]] &&
    "${request[@]}" --header "Authorization: Bearer $GH_TOKEN" "$url" 2>/dev/null; then
    return
  fi
  "${request[@]}" "$url"
}

# The tree of commit $1: equal for two commits exactly when their files are.
tree_of() {
  local tree
  tree=$(api "repos/$GITHUB_REPOSITORY/git/commits/$1" | jq -er .tree.sha)
  [[ $tree =~ ^[0-9a-f]{40,64}$ ]] || return 1
  printf '%s\n' "$tree"
}

# Callers test this function's status, which turns errexit off inside it.
name() {
  local tree inputs head_tree digest
  tree=$(tree_of "$GITHUB_SHA") || return 1
  inputs=$(jq -ceS 'objects' <<<"$PROOF_INPUTS") || return 1
  # A caller may pass the commit under test to its command. Name its files
  # instead, or no push could ever match the pull request.
  inputs=${inputs//"$GITHUB_SHA"/tree:$tree}
  if [[ -n ${PROOF_HEAD_SHA:-} && $inputs == *"$PROOF_HEAD_SHA"* ]]; then
    head_tree=$(tree_of "$PROOF_HEAD_SHA") || return 1
    inputs=${inputs//"$PROOF_HEAD_SHA"/tree:$head_tree}
  fi
  digest=$(printf '%s\0' "$PROOF_KIND" "${GITHUB_WORKFLOW_REF%@*}" "$tree" "$inputs" |
    sha256sum) || return 1
  printf 'macos-passed-v1-%s\n' "${digest%% *}"
}

# Print the URL of the run that proves artifact $1, or fail.
find_proof() {
  local artifacts runs run_id run workflow=${GITHUB_WORKFLOW_REF%@*}
  workflow=${workflow#"$GITHUB_REPOSITORY"/}
  artifacts=$(api "repos/$GITHUB_REPOSITORY/actions/artifacts?per_page=10&name=$1") || {
    note 'macOS runs: cannot read the records of pull request runs'
    return 1
  }
  # A fork can upload an artifact here too, so the record's branch must be in
  # this repository. The repository IDs come from GitHub, not the record.
  runs=$(jq -er --arg name "$1" --argjson max_age "$max_age" '
    [.artifacts[] | select(
      .name == $name and .expired == false and
      (now - (.created_at | fromdateiso8601) | . < $max_age and . > -600) and
      (.workflow_run.repository_id | type == "number") and
      .workflow_run.repository_id == .workflow_run.head_repository_id
    ) | .workflow_run.id | numbers] | unique | .[:3][]' <<<"$artifacts") || {
    note 'macOS runs: no pull request run of the last 24 hours passed with exactly these files'
    return 1
  }
  while read -r run_id; do
    run=$(api "repos/$GITHUB_REPOSITORY/actions/runs/$run_id") || continue
    # A rerun of only the failed jobs records an older macOS pass anew, but
    # the run keeps the time of its first attempt.
    if jq -e --arg repository "$GITHUB_REPOSITORY" --arg workflow "$workflow" \
      --argjson max_age "$max_age" '
      .event == "pull_request" and
      now - (.created_at | fromdateiso8601) < $max_age and
      .head_repository.full_name == $repository and
      (.path | split("@")[0]) == $workflow' <<<"$run" >/dev/null; then
      printf '%s/%s/actions/runs/%s\n' "$GITHUB_SERVER_URL" "$GITHUB_REPOSITORY" "$run_id"
      return
    fi
  done <<<"$runs"
  note 'macOS runs: the record of these files is not from a pull request run of this workflow in the last 24 hours'
  return 1
}

filter() {
  local rest artifact url
  # A matrix of nothing but macOS stays: an empty one fails the workflow.
  rest=$(jq -ce '
    def macos: .runner | type == "string" and startswith("macos");
    if any(.include[]; macos) and any(.include[]; macos | not)
    then .include |= map(select(macos | not)) else error("nothing to skip") end
  ' <<<"$PROOF_MATRIX" 2>/dev/null) || return 1
  artifact=$(name) || {
    note 'macOS runs: cannot identify the files under test'
    return 1
  }
  url=$(find_proof "$artifact") || return 1
  note "macOS skipped: the same files passed there in $url"
  printf '%s\n' "$rest"
}

case ${1:-} in
  name) name ;;
  filter) filter || printf '%s\n' "$PROOF_MATRIX" ;;
  *)
    echo 'usage: proof.sh name|filter' >&2
    exit 2
    ;;
esac
