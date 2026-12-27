#!/bin/sh

# Validate names before putting them into either GitHub URL. Dots and pluses
# occur in release tags and filenames (notably Termux APKs).
_github_release_component() {
  case "$1" in
    '' | . | .. | *[!a-zA-Z0-9_.+-]*) return 1 ;;
  esac
}

_github_release_encode() {
  printf '%s' "$1" | sed 's/+/%2B/g'
}

# One curl attempt, never retried by curl itself: its own retries follow a
# server's Retry-After without a limit in some versions (7.76 slept 900 seconds
# past --retry-max-time), and they also repeat a 404. _github_download owns the
# waiting. Callers' --max-time still applies, cut to the time that is left.
# Prints the HTTP status, then the server's address.
_github_release_curl() {
  _github_release_curl_status=0
  _github_release_curl_time=$((_github_release_ends - $(date +%s)))
  [ "$_github_release_curl_time" -gt 0 ] || _github_release_curl_time=1
  _github_release_curl_option=
  for _github_release_curl_arg; do
    if [ "$_github_release_curl_option" = --max-time ] &&
      [ "$_github_release_curl_arg" -lt "$_github_release_curl_time" ]; then
      _github_release_curl_time=$_github_release_curl_arg
    fi
    _github_release_curl_option=$_github_release_curl_arg
  done
  : >"$_github_release_stage/headers"
  _github_release_curl_http=$(curl -q --fail --silent --show-error --location \
    --proto '=https' --proto-redir '=https' --write-out '%{http_code} %{remote_ip}' "$@" \
    --retry 0 --max-time "$_github_release_curl_time" \
    --dump-header "$_github_release_stage/headers") ||
    _github_release_curl_status=$?
  printf '%s' "$_github_release_curl_http"
  # Do not trust exit zero over an HTTP error response.
  if [ "$_github_release_curl_status" -eq 0 ]; then
    case "$_github_release_curl_http" in [45][0-9][0-9]*) return 22 ;; esac
  fi
  return "$_github_release_curl_status"
}

_github_release_api() {
  _github_release_mime=$1
  shift
  # Authorization goes to curl through stdin, never argv or a file. Curl's
  # normal redirect policy drops the header when GitHub redirects to the
  # asset host. Do not load a curlrc that could enable trusted redirects.
  printf 'header = "Authorization: Bearer %s"\n' "$_github_release_token" |
    _github_release_curl --config - --header "Accept: $_github_release_mime" "$@"
}

# Print one header of the final response. A redirect starts a new block.
_github_release_header() {
  awk -v name="$1" '
    { sub(/\r$/, "") }
    /^HTTP\// { value = "" }
    tolower(substr($0, 1, length(name) + 1)) == name ":" {
      value = substr($0, length(name) + 2)
      gsub(/^[ \t]+|[ \t]+$/, "", value)
    }
    END { print value }
  ' "$_github_release_stage/headers"
}

# Another round can use ROUTE from the clock time READY on.
_github_release_wait_for() {
  _github_release_again=true
  case "$1" in
    public) _github_release_public_ready=$2 ;;
    api) _github_release_api_ready=$2 ;;
  esac
  if [ -z "$_github_release_earliest" ] || [ "$2" -lt "$_github_release_earliest" ]; then
    _github_release_earliest=$2
  fi
}

# Whether ROUTE may be tried now. A server that asked for a long wait on one
# route does not hold up the other one.
_github_release_ready() {
  case "$1" in
    public) _github_release_at=$_github_release_public_ready ;;
    api) _github_release_at=$_github_release_api_ready ;;
  esac
  [ "$_github_release_at" -gt "$(date +%s)" ] || return 0
  _github_release_wait_for "$1" "$_github_release_at"
  return 1
}

# Record a failed attempt: ROUTE (public or api), curl's exit status, and the
# output of _github_release_curl. Decides whether another round can help:
# outages, limits, and lost connections pass; a 404, a certificate error, or a
# full disk does not. A public 403 is GitHub refusing a busy runner address,
# because a missing or private file answers 404. An API 403 means a limit only
# when the response says so; otherwise the token has no access.
_github_release_failed() {
  _github_release_status=$2
  _github_release_http=${3%% *}
  _github_release_wait=$(_github_release_header retry-after)
  case "$_github_release_wait" in
    *[!0-9]* | 0?*) _github_release_wait= ;;
    ??????*) _github_release_wait=99999 ;;
  esac
  _github_release_passes=false
  case "$2:$_github_release_http" in
    22:408 | 22:425 | 22:429 | 22:5[0-9][0-9]) _github_release_passes=true ;;
    22:403)
      if [ "$1" = public ] || [ -n "$_github_release_wait" ] ||
        [ "$(_github_release_header x-ratelimit-remaining)" = 0 ]; then
        _github_release_passes=true
      fi
      ;;
    6:* | 7:* | 16:* | 18:* | 28:* | 35:* | 52:* | 55:* | 56:* | 92:*) _github_release_passes=true ;;
  esac
  [ "$_github_release_passes" = false ] ||
    _github_release_wait_for "$1" "$(($(date +%s) + ${_github_release_wait:-0}))"
  # Name the server, so that a refusal can be traced to one cache or address.
  _github_release_server=
  case "$3" in *' '*) _github_release_server=${3#* } ;; esac
  for _github_release_name in x-served-by x-cache x-github-request-id retry-after; do
    _github_release_value=$(_github_release_header "$_github_release_name")
    [ -z "$_github_release_value" ] ||
      _github_release_server="$_github_release_server $_github_release_name=$_github_release_value"
  done
}

# Fetch the release asset through the REST API: its ID first, then its bytes.
_github_release_from_api() {
  _github_release_base=https://api.github.com/repos/$_github_release_repo/releases
  if _github_release_response=$(_github_release_api application/vnd.github+json \
    --connect-timeout 10 --max-time 15 \
    --output "$_github_release_stage/release" "$_github_release_base/tags/$_github_release_tag"); then
    _github_release_id=$(jq -er --arg name "$_github_release_asset_name" \
      '[.assets[] | select(.name == $name)] | if length == 1 then .[0].id else empty end' \
      "$_github_release_stage/release") || {
        printf 'GitHub release %s %s has no unique asset named %s\n' \
          "$_github_release_repo" "$_github_release_tag" "$_github_release_asset_name" >&2
        _github_release_again=never
        return 1
      }
    case "$_github_release_id" in
      '' | *[!0-9]*)
        printf 'invalid GitHub release asset ID\n' >&2
        _github_release_again=never
        return 1
        ;;
    esac
    _github_release_response=$(_github_release_api application/octet-stream \
      "$@" --output "$_github_release_temp" "$_github_release_base/assets/$_github_release_id")
  else
    return
  fi
}

# Fetch one file of a repository through the REST API.
_github_raw_from_api() {
  _github_release_response=$(_github_release_api application/vnd.github.raw \
    "$@" --output "$_github_release_temp" "$_github_raw_api_url")
}

# Try every usable route once. The public URL comes first, also with a
# credential: it costs nothing, while the API takes requests of the 1000 an
# hour that all jobs of one repository share.
#
# The messages avoid the word that test runners use to count their failures:
# infra-retry takes `x86_64 failed` or `sha256 failed` for a test summary.
_github_release_round() {
  if _github_release_ready public; then
    if _github_release_response=$(_github_release_curl "$@" \
      --output "$_github_release_temp" "$_github_release_public"); then
      return 0
    else
      _github_release_failed public "$?" "$_github_release_response"
    fi
    printf 'No public download of %s (curl exit %s, HTTP %s) from%s\n' \
      "$_github_release_label" "$_github_release_status" "$_github_release_http" \
      " ${_github_release_server:-an unknown server}" >&2
  fi
  [ -n "$_github_release_api_route" ] && _github_release_ready api ||
    return "$_github_release_status"

  if "$_github_release_api_route" "$@"; then
    printf 'Downloaded %s through the authenticated GitHub API\n' "$_github_release_label" >&2
    return 0
  else
    _github_release_api_status=$?
  fi
  [ "$_github_release_again" != never ] || return "$_github_release_api_status"
  _github_release_failed api "$_github_release_api_status" "$_github_release_response"
  printf 'No GitHub API download of %s (curl exit %s, HTTP %s) from%s\n' \
    "$_github_release_label" "$_github_release_status" "$_github_release_http" \
    " ${_github_release_server:-an unknown server}" >&2
  return "$_github_release_status"
}

# Run FUNCTION [ARG...] in rounds until it succeeds or cannot succeed. One
# deadline covers all rounds with their transfers, so a caller can put this
# inside a step limit of five minutes. A round that sees a passing failure sets
# _github_release_again to true and leaves its curl status in
# _github_release_status. The last line of a download that gave up names the
# exit status it returns: infra-retry reruns the job once for that line.
_github_release_rounds() {
  _github_release_ends=$(($(date +%s) + 240))
  # Tests set this to an empty string or to zeros.
  _github_release_waits=${GITHUB_RELEASE_ROUND_WAITS-2 5 15 45 90}
  _github_release_public_ready=0 _github_release_api_ready=0
  while :; do
    _github_release_again=false _github_release_earliest=
    if "$@"; then
      return 0
    else
      _github_release_round_status=$?
    fi
    [ "$_github_release_again" = true ] || return "$_github_release_round_status"
    [ -n "$_github_release_waits" ] || break
    _github_release_wait=${_github_release_waits%% *}
    case "$_github_release_waits" in
      *' '*) _github_release_waits=${_github_release_waits#* } ;;
      *) _github_release_waits= ;;
    esac
    # Obey the server, but do not sit out a wait that ends past the deadline.
    _github_release_at=$((_github_release_earliest - $(date +%s)))
    [ "$_github_release_at" -le "$_github_release_wait" ] ||
      _github_release_wait=$_github_release_at
    [ $(($(date +%s) + _github_release_wait)) -lt "$_github_release_ends" ] || break
    printf 'GitHub did not deliver %s; next try in %ss\n' \
      "$_github_release_label" "$_github_release_wait" >&2
    sleep "$_github_release_wait" || return
  done
  # A caller whose own contract is another exit status sets it beforehand.
  _github_release_round_status=${_github_release_exit:-$_github_release_round_status}
  printf 'infra-wait: GitHub download of %s used up its waits (exit %s)\n' \
    "$_github_release_label" "$_github_release_round_status" >&2
  return "$_github_release_round_status"
}

# Take a usable credential from the environment into _github_release_token.
_github_release_read_token() {
  _github_release_token=${GH_TOKEN:-${GITHUB_TOKEN:-}}
  # Reject config syntax and control bytes without imposing one token prefix.
  case "$_github_release_token" in
    *[!a-zA-Z0-9_.-]*) _github_release_token='' ;;
  esac
}

# Run the rounds for one file and publish it at DEST only when it is complete.
_github_release_transfer() {
  _github_release_dest=$1
  shift
  [ ! -d "$_github_release_dest" ] || return 2
  # Stage beside the destination so a failed or interrupted transfer never
  # replaces a previously downloaded archive with an incomplete one.
  _github_release_stage=$(mktemp -d "$(dirname -- "$_github_release_dest")/.github-release.XXXXXX") || return
  trap 'rm -rf -- "$_github_release_stage"' 0
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  _github_release_exit=
  _github_release_temp=$_github_release_stage/asset
  _github_release_rounds _github_release_round "$@" || return
  mv -f -- "$_github_release_temp" "$_github_release_dest"
}

_github_release_valid_repo() {
  case "$1" in
    */*) ;;
    *) return 1 ;;
  esac
  _github_release_component "${1%%/*}" && _github_release_component "${1#*/}"
}

# Download an asset to the selected pathname:
#   github_release_download OWNER/REPO TAG ASSET OUTPUT [curl options...]
# Callers supply their own curl time limits per transfer and validate the
# resulting checksum before use. Without a credential or a JSON parser the
# public URL is the only route.
github_release_download() (
  set +x
  [ "$#" -ge 4 ] || return 2
  _github_release_repo=$1 _github_release_tag=$2 _github_release_asset_name=$3
  _github_release_output=$4
  shift 4
  if ! _github_release_valid_repo "$_github_release_repo" ||
    ! _github_release_component "$_github_release_tag" ||
    ! _github_release_component "$_github_release_asset_name"; then
    printf 'invalid GitHub release asset coordinates\n' >&2
    return 2
  fi
  _github_release_label=$_github_release_asset_name
  _github_release_tag=$(_github_release_encode "$_github_release_tag") || return
  _github_release_asset=$(_github_release_encode "$_github_release_asset_name") || return
  _github_release_public=https://github.com/$_github_release_repo/releases/download/$_github_release_tag/$_github_release_asset
  _github_release_read_token
  _github_release_api_route=
  if [ -n "$_github_release_token" ] && command -v jq >/dev/null 2>&1; then
    _github_release_api_route=_github_release_from_api
  fi
  _github_release_transfer "$_github_release_output" "$@"
)

# Download one file of a repository at a commit, tag, or branch:
#   github_raw_download OWNER/REPO REF PATH OUTPUT [curl options...]
# The same rounds as for a release asset, with raw.githubusercontent.com as the
# public route. Validate the bytes before use.
github_raw_download() (
  set +x
  [ "$#" -ge 4 ] || return 2
  _github_raw_repo=$1 _github_raw_ref=$2 _github_raw_path=$3 _github_release_output=$4
  shift 4
  case "/$_github_raw_path/" in
    *//* | */./* | */../* | *[!a-zA-Z0-9_.+/-]*) _github_raw_path= ;;
  esac
  if ! _github_release_valid_repo "$_github_raw_repo" ||
    ! _github_release_component "$_github_raw_ref" || [ -z "$_github_raw_path" ]; then
    printf 'invalid GitHub file coordinates\n' >&2
    return 2
  fi
  _github_release_label=$_github_raw_repo/$_github_raw_path
  _github_raw_ref=$(_github_release_encode "$_github_raw_ref") || return
  _github_raw_path=$(_github_release_encode "$_github_raw_path") || return
  _github_release_public=https://raw.githubusercontent.com/$_github_raw_repo/$_github_raw_ref/$_github_raw_path
  _github_raw_api_url="https://api.github.com/repos/$_github_raw_repo/contents/$_github_raw_path?ref=$_github_raw_ref"
  _github_release_read_token
  _github_release_api_route=
  [ -z "$_github_release_token" ] || _github_release_api_route=_github_raw_from_api
  _github_release_transfer "$_github_release_output" "$@"
)
