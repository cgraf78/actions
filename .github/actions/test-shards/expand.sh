#!/usr/bin/env bash
#
# Expand the rows of a platform matrix that a caller's test shards split.
#
# A platform job runs its suites one after another or on a few cores, so its
# time is their sum. Named shards run them as parallel jobs instead. A shard
# without `platforms` applies to every platform of the matrix; a platform that
# no shard applies to keeps its row, and so the workflow's normal test command.
#
# Input is strict: a malformed list, or a platform the matrix does not have,
# would otherwise drop tests while the run still reports success. This script
# cannot know the caller's suites, so it cannot tell that the shards together
# run all of them. That check belongs to the caller's test runner.
#
# Environment: TEST_SHARDS, and SHARD_MATRIX (empty to validate only).

set -euo pipefail

refuse() {
  printf 'test-shards: %s\n' "$1" >&2
  exit 2
}

# Slurped, so that a second JSON document is refused rather than ignored.
shards=$(jq -ce -s 'if length == 1 then .[0] else error("one document") end' \
  <<<"${TEST_SHARDS:?TEST_SHARDS is required}" 2>/dev/null) ||
  refuse 'the shard list is not one JSON value'

# `Required` and `Result` end the names of derived jobs, whose failures
# infra-retry ignores: a shard with such a name could fail unread.
jq -e '
  type == "array" and length > 0 and all(.[];
    type == "object" and
    (keys - ["platforms"]) == ["command", "name"] and
    (.name | type == "string" and test("^[A-Za-z0-9]([A-Za-z0-9 ._-]*[A-Za-z0-9._-])?\\z") and
      . != "Required" and . != "Result") and
    (.command | type == "string" and test("\\S")) and
    ((has("platforms") | not) or (.platforms |
      type == "array" and length > 0 and all(.[]; type == "string") and
      (unique | length) == length)))
' <<<"$shards" >/dev/null ||
  refuse 'expected a nonempty JSON array of objects with a "name" of letters, digits, inner spaces, or ._- (not Required or Result), a nonblank "command", and optionally a nonempty "platforms" list'

if [[ -z ${SHARD_MATRIX:-} ]]; then
  jq -e 'all(.[]; has("platforms") | not)' <<<"$shards" >/dev/null ||
    refuse '"platforms" has no meaning here: these shards run on one platform'
  # One nameless platform, so that the duplicate check below covers this too.
  SHARD_MATRIX='{"include":[{"name":""}]}'
fi

unknown=$(jq -r --argjson matrix "$SHARD_MATRIX" '
  [.[].platforms // [] | .[]] - [$matrix.include[].name] | unique | join(", ")
' <<<"$shards")
[[ -z $unknown ]] ||
  refuse "no such platform in this matrix: $unknown"

jq -c --argjson shards "$shards" '
  {include: [.include[] as $platform |
    [$shards[] | select((has("platforms") | not) or (.platforms | index($platform.name) != null))] as $own |
    if ($own | length) == 0 then $platform
    elif ($own | map(.name) | unique | length) != ($own | length) then
      error("duplicate shard name on \($platform.name)")
    else $own[] | $platform + {shard: .name, "shard-command": .command} end]}
' <<<"$SHARD_MATRIX" || refuse 'two shards of one platform have the same name'
