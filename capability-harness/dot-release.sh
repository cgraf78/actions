# shellcheck shell=bash
# Install one checksum-verified Dot release for an overlay's capability tests.
#
# Shared by cgraf78/actions capability-harness. Consumers vendor this file
# through consumer-ci/sync.sh; edit the provider copy, never a vendored one.
#
# Post-cutover the engine ships only as a native binary, and the CI matrix
# images carry no Rust toolchain: capability CI consumes the latest Dot
# release (checksum-verified, resolved once and frozen per run) instead of
# a source checkout it cannot build, matching what the fleet installs. An
# explicit DOT_TEST_DOT_RELEASE_TAG still selects that exact release.
#
# This file is a sourced library: it defines functions only and leaves the
# caller's shell options alone.

# Reject repository spellings that could escape the github.com/OWNER/NAME
# URL shape the download paths below are built from.
_capability_dot_release_valid_repo() {
  case ${1:-} in
    '' | *[!A-Za-z0-9._/-]* | */*/* | /* | */ | *..*)
      ;;
    */*) return 0 ;;
  esac
  echo "invalid Dot test release repository: ${1:-}" >&2
  return 1
}

# Map this machine to the Dot release platform suffix. Mirrors the base
# resolver: Termux reports Android through uname -o with the PREFIX
# spelling as the established fallback for minimal uname builds.
_capability_dot_release_platform() {
  local kernel machine system arch
  kernel=$(uname -s)
  machine=$(uname -m)
  system=$(uname -o 2>/dev/null || true)
  if [[ $system == Android || ${PREFIX:-} == *com.termux*/usr ]]; then
    case $machine in
      x86_64) arch=x86_64 ;;
      aarch64 | arm64) arch=aarch64 ;;
      *)
        echo "unsupported Android architecture: $machine" >&2
        return 1
        ;;
    esac
    printf 'android-%s\n' "$arch"
    return 0
  fi
  case $kernel in
    Linux | Darwin) ;;
    *)
      echo "unsupported kernel: $kernel" >&2
      return 1
      ;;
  esac
  case $machine in
    x86_64) arch=x86_64 ;;
    aarch64 | arm64) arch=aarch64 ;;
    *)
      echo "unsupported $kernel architecture: $machine" >&2
      return 1
      ;;
  esac
  if [[ $kernel == Linux ]]; then
    printf 'linux-%s-musl\n' "$arch"
  elif [[ $arch == x86_64 ]]; then
    printf 'macos-x86_64\n'
  else
    printf 'macos-aarch64\n'
  fi
}

_capability_dot_release_destination() {
  local dest=$1 operation=$2 entries
  [[ -n $dest ]] || {
    echo "Dot release $operation is missing the destination" >&2
    return 1
  }
  mkdir -p -- "$dest" || return
  entries=$(ls -A -- "$dest") || return
  [[ -z $entries ]] || {
    echo "refusing to $operation into a nonempty directory: $dest" >&2
    return 1
  }
}

# Bind the digest to the archive selected by the caller. A sidecar cannot
# make us hash any other file, even when that file's own digest is valid.
capability_dot_release_verify_checksum() {
  local archive=$1 sidecar=$2 name expected actual
  name=${archive##*/}
  expected=$(awk -v name="$name" '
    substr($0, 65, 2) ~ /^ [ *]$/ && substr($0, 67) == name {
      matches++
      digest = substr($0, 1, 64)
    }
    END {
      if (matches != 1 || digest !~ /^[[:xdigit:]]+$/) exit 1
      print tolower(digest)
    }
  ' "$sidecar") || {
    echo "checksum mismatch for $name (expected one record for this archive)" >&2
    return 1
  }
  if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum <"$archive") || return
  elif command -v shasum >/dev/null 2>&1; then
    actual=$(shasum -a 256 <"$archive") || return
  else
    echo 'sha256sum or shasum is required' >&2
    return 1
  fi
  [[ ${actual%% *} == "$expected" ]] || {
    echo "checksum mismatch for $name" >&2
    return 1
  }
}

# Extract an already verified archive into an empty destination. A caller
# crossing a privilege boundary must keep the staged archive read-only.
capability_dot_release_extract() {
  local archive=${1:-} dest=${2:-}
  [[ -f $archive && ! -L $archive ]] || {
    echo "invalid staged Dot release archive: $archive" >&2
    return 1
  }
  _capability_dot_release_destination "$dest" extract || return
  tar -xzf "$archive" -C "$dest" || {
    echo "could not extract ${archive##*/}" >&2
    return 1
  }
  if [[ -e $dest/.shdeps-release-layout || -L $dest/.shdeps-release-layout ]]; then
    echo 'archive ships reserved shdeps marker' >&2
    return 1
  fi
}

# Read the tag that the public "latest release" page redirects to into `tag`.
_capability_dot_release_redirect_tag() {
  local response effective
  if response=$(_github_release_curl -fsSIL -o /dev/null \
    -w '%{http_code} %{url_effective}' --connect-timeout 10 --max-time 30 \
    "$releases/latest"); then
    effective=${response#* }
  else
    # The second word here is the page, not the server's address.
    _github_release_failed public "$?" "${response%% *}"
    printf 'could not resolve the latest Dot release at %s (curl exit %s, HTTP %s)%s\n' \
      "$releases" "$_github_release_status" "$_github_release_http" "$_github_release_server" >&2
    return "$_github_release_status"
  fi
  [[ $effective != "$releases" ]] || {
    echo "Dot repository has no releases yet: $releases" >&2
    return 1
  }
  tag=${effective#"$releases/tag/"}
  [[ $effective == "$releases/tag/"* && $tag =~ ^[0-9]{8}-[0-9]{6}-[0-9a-f]{8}$ ]] || {
    echo "unexpected latest-release redirect: $effective" >&2
    return 1
  }
}

# One round of the latest-tag lookup: the public redirect, then the API.
_capability_dot_release_tag_round() {
  local response status=0
  if _github_release_ready public; then
    _github_release_status=0
    _capability_dot_release_redirect_tag && return 0 || status=$?
    # An answer that is no tag is final.
    [[ $_github_release_status != 0 ]] || return "$status"
  fi
  [[ -n $_github_release_api_route ]] && _github_release_ready api ||
    return "$_github_release_status"
  if response=$(_github_release_api application/vnd.github+json \
    --connect-timeout 10 --max-time 30 --output "$_github_release_stage/latest" \
    "https://api.github.com/repos/$repo/releases/latest"); then
    tag=$(jq -er '.tag_name // empty' "$_github_release_stage/latest") || tag=
    [[ $tag =~ ^[0-9]{8}-[0-9]{6}-[0-9a-f]{8}$ ]] || {
      echo "unexpected latest-release tag from the GitHub API" >&2
      _github_release_again=never
      return 1
    }
    return 0
  else
    _github_release_failed api "$?" "$response"
  fi
  printf 'could not resolve the latest Dot release for %s (curl exit %s, HTTP %s) from %s\n' \
    "$repo" "$_github_release_status" "$_github_release_http" "$_github_release_server" >&2
  return "$_github_release_status"
}

# Print the repository's latest published Dot tag. The public redirect comes
# first because it costs no API request. It shares GitHub's unauthenticated
# abuse limits across every parallel matrix job on a runner address and answers
# 403 under load (dotfiles-nvim scheduled run 51021911711, Fedora job), so with
# a GitHub credential and jq the authenticated REST endpoint is tried next.
# github-release.sh owns the waits between such rounds.
capability_dot_release_latest_tag() (
  # A subshell, so set +x cannot leak the credential into an xtrace log or
  # mutate the caller's shell options.
  set +x
  local repo=${1:-} releases tag=
  [[ -n $repo ]] || {
    echo 'Dot latest-tag lookup is missing the repository' >&2
    return 1
  }
  _capability_dot_release_valid_repo "$repo" || return 1
  # shellcheck source=./github-release.sh
  . "$(dirname -- "${BASH_SOURCE[0]}")/github-release.sh" || return
  releases=https://github.com/$repo/releases
  # shellcheck disable=SC2030 # The rounds below run inside this subshell.
  _github_release_label="the latest release tag of $repo"
  _github_release_http='' _github_release_server=''
  _github_release_exit=1
  _github_release_read_token
  # shellcheck disable=SC2030 # As above.
  _github_release_api_route=
  if [[ -n $_github_release_token ]] && command -v jq >/dev/null 2>&1; then
    _github_release_api_route=api
  fi
  _github_release_stage=$(mktemp -d) || return
  trap 'rm -rf -- "$_github_release_stage"' EXIT
  _github_release_rounds _capability_dot_release_tag_round || return 1
  printf '%s\n' "$tag"
)

# Download and verify a requested release into an empty DEST. Print its
# absolute archive path so a separate, credential-free worker can extract it.
capability_dot_release_stage() (
  local dest=${1:-} request repo tag platform scratch tarball sidecar
  request=${DOT_TEST_DOT_RELEASE_TAG:-latest}
  repo=${DOT_TEST_DOT_RELEASE_REPO:-cgraf78/dot}
  _capability_dot_release_valid_repo "$repo" || return 1
  if [[ $request == latest ]]; then
    tag=$(capability_dot_release_latest_tag "$repo") || return 1
  else
    tag=$request
  fi
  [[ $tag =~ ^[0-9]{8}-[0-9]{6}-[0-9a-f]{8}$ ]] || {
    echo "invalid Dot test release tag: $tag" >&2
    return 1
  }
  platform=$(_capability_dot_release_platform) || return 1
  _capability_dot_release_destination "$dest" stage || return
  # Keep relative destinations anchored here, including a literal "-".
  [[ $dest == /* ]] || dest="./$dest"
  dest=$(cd -P -- "$dest" && pwd -P) || return
  scratch=$(mktemp -d "$dest/.dot-release.XXXXXX") || return
  trap 'rm -rf -- "$scratch"' EXIT
  # shellcheck source=./github-release.sh
  . "$(dirname -- "${BASH_SOURCE[0]}")/github-release.sh" || return
  tarball=dot-$tag-$platform.tar.gz
  sidecar=$tarball.sha256
  github_release_download "$repo" "$tag" "$tarball" "$scratch/$tarball" \
    --connect-timeout 10 --max-time 120 --speed-limit 1024 --speed-time 30 || {
      echo "could not download $tarball" >&2
      return 1
    }
  github_release_download "$repo" "$tag" "$sidecar" "$scratch/$sidecar" \
    --connect-timeout 10 --max-time 60 --speed-limit 1024 --speed-time 30 || {
      echo "could not download $sidecar" >&2
      return 1
    }
  capability_dot_release_verify_checksum "$scratch/$tarball" "$scratch/$sidecar" || return
  mv -f -- "$scratch/$tarball" "$dest/$tarball" || return
  printf '%s\n' "$dest/$tarball"
)

# Keep the ordinary install entry point for callers that do not need to
# separate the authenticated download and extraction processes.
capability_dot_release_install() (
  local dest=${1:-} scratch archive
  _capability_dot_release_destination "$dest" extract || return
  scratch=$(mktemp -d) || return
  trap 'rm -rf -- "$scratch"' EXIT
  archive=$(capability_dot_release_stage "$scratch") || return
  capability_dot_release_extract "$archive" "$dest"
)
