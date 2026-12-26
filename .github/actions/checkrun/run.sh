#!/usr/bin/env bash
# Format-check and lint the files that a pull request or push changed.
#
# usage: run.sh files | sources | tools | check
#
# Each part is one step of action.yml, and tells the next one by the output
# `ready` whether to go on. The rules and the locked tool versions are those of
# `dotfiles-dev`, which every machine of the owner installs, so there is no
# second copy here.
#
# A download that fails says nothing about the change. It is retried, and then
# the check is skipped with a warning on the run.

set -euo pipefail

state=${RUNNER_TEMP:?}/checkrun
sources=$state/sources
rules=$sources/dotfiles-dev/home/.config
export MISE_DATA_DIR=$state/mise

# What `checkrun format` and `checkrun lint` never start: language servers, and
# tools that need a whole project.
unused_tools='lua-language-server|marksman|rust-analyzer|golangci-lint|rustsec'
# Programs of the runner that may judge a file: they only check syntax. Others,
# such as rustfmt and clang-format, give other results in another version, and
# systemd-analyze looks for the programs that a unit starts.
system_tools='["git","zsh","fish","fish_indent","groff","tmux","yamllint"]'

# For questions to the plan: the tools of a phase, and which of their programs may
# not judge. A program without a path is missing, which Checkrun says itself.
# shellcheck disable=SC2016 # The variables are those of jq.
plan_tools='
  def tools($phase): if $phase == "format" then .format.tools
    else .lint.tools + .lint.crossCuttingTools end;
  def unlocked: [.availability.executables[]
    | select(.path != null and (.path | startswith($locked) | not)) | .name] - $system;
'

skip() {
  printf '::warning title=Checkrun was skipped::%s The changed files were not checked.\n' "$1"
  printf '**Checkrun was skipped.** %s The changed files were not checked.\n' "$1" \
    >>"${GITHUB_STEP_SUMMARY:-/dev/null}"
  exit 0
}

output() { printf '%s=%s\n' "$1" "$2" >>"${GITHUB_OUTPUT:?}"; }

# Run a download at most three times, each no longer than $1 seconds.
download() {
  local limit=$1 attempt
  shift
  for attempt in 1 2 3; do
    timeout "$limit" "$@" && return
    [ "$attempt" -eq 3 ] || sleep "$((attempt * ${CHECKRUN_RETRY_DELAY:-10}))"
  done
  return 1
}

list_files() {
  local base count=0 file
  mkdir -p "$state"
  # The first parent is the target branch in the merge commit of a pull request,
  # and the commit before a squash merge.
  if ! base=$(git rev-parse --verify --quiet 'HEAD^1'); then
    base=$(git hash-object -t tree /dev/null)
  fi
  # A push can have several commits. They are not in a shallow checkout, but both
  # ends are enough. A new branch has no commit before, and a private repository
  # gives none to this step, which has no credentials.
  if [[ -n "${BEFORE:-}" && "$BEFORE" != "$base" ]]; then
    if git cat-file -e "$BEFORE^{commit}" 2>/dev/null ||
      { [[ "$BEFORE" =~ [1-9a-f] ]] &&
        timeout 60 git fetch --quiet --depth=1 origin "$BEFORE" 2>/dev/null; }; then
      base=$BEFORE
    else
      printf '::notice title=Checkrun::Only the last commit of this push is checked.\n'
    fi
  fi
  git diff --name-only --diff-filter=d -z "$base" HEAD >"$state/names"
  # A link is not a change of the file that it leads to, which can be anywhere.
  # Full paths, because a name can look like an option.
  while IFS= read -r -d '' file; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    printf '%s/%s\0' "$PWD" "$file"
    count=$((count + 1))
  done <"$state/names" >"$state/changed"
  printf 'Changed files: %s\n' "$count"
  [ "$count" -eq 0 ] || output ready true
}

fetch_sources() {
  local repo
  rm -rf "$sources"
  mkdir -p "$sources"
  for repo in checkrun dotfiles-dev; do
    download 40 git clone --quiet --depth=1 "https://github.com/cgraf78/$repo" "$sources/$repo" ||
      skip "The rules could not be downloaded."
  done
  printf 'Checkrun %s, rules %s\n' \
    "$(git -C "$sources/checkrun" rev-parse --short HEAD)" \
    "$(git -C "$sources/dotfiles-dev" rev-parse --short HEAD)"
  output tools-path "$MISE_DATA_DIR"
  output tools-key "checkrun-tools-$RUNNER_OS-$RUNNER_ARCH-$(cat "$rules/mise/config.toml" \
    "$rules/mise/mise.lock" "$0" | sha256sum | cut -c1-32)"
  output ready true
}

install_tools() {
  local tools
  # Checkrun needs yq as well.
  command -v yq >/dev/null || skip "The runner has no yq."
  command -v mise >/dev/null || skip "Mise could not be downloaded."
  # From here, so that the repository's own Mise files stay out of it.
  cd "$sources"
  export MISE_GLOBAL_CONFIG_ROOT=$rules/mise MISE_GLOBAL_CONFIG_FILE=$rules/mise/config.toml
  export MISE_LOCKED=1 MISE_YES=1
  mapfile -t tools < <(yq -p toml -o tsv '.tools | keys' "$MISE_GLOBAL_CONFIG_FILE" |
    tr '\t' '\n' | grep -Ev "/($unused_tools)$")
  [ "${#tools[@]}" -gt 0 ]
  download 150 mise install --locked "${tools[@]}" || {
    # A skipped check leaves the job green, and then this folder would go into the
    # cache as it is.
    rm -rf "$MISE_DATA_DIR"
    skip "The tools could not be installed."
  }
  mise bin-paths "${tools[@]}" >"$state/paths"
  output ready true
}

ask_plan() {
  local program=${*: -1}
  jq -j --arg locked "$MISE_DATA_DIR/" --argjson system "$system_tools" \
    "${@:1:$#-1}" "$plan_tools $program" "$state/plan.json"
}

# Turn NUL-separated full paths into words for a command line in the root.
name_files() {
  local file
  while IFS= read -r -d '' file; do printf ' %q' "${file#"$PWD/"}"; done
}

error() { printf '::error title=Checkrun::%s\n' "$1"; }

check_files() {
  local checkrun=$sources/checkrun/bin/checkrun failed=0 name files
  export CHECKRUN_CONFIG_DIR=$rules/checkrun
  # It needs schema files that only an installed machine has.
  export CHECKRUN_SCHEMA_LINT=/bin/true
  PATH=$(paste -sd: "$state/paths"):$PATH
  if ! xargs -0 "$checkrun" explain --json --availability <"$state/changed" |
    jq --slurp 'flatten' >"$state/plan.json"; then
    error "Checkrun could not plan the check, see the log. The changed files were not checked."
    return 1
  fi
  # shellcheck disable=SC2016 # The variables are those of jq.
  ask_plan '.[] | .path as $path | [tools("format", "lint")[] | unlocked[]] | unique[]
    | "Not checked by \(.), whose version is not locked: \($path)\n"'

  # An unlocked linter becomes one that finds nothing, so that the locked ones
  # still see the file.
  rm -rf "$state/unlocked"
  mkdir "$state/unlocked"
  ask_plan '[.[] | tools("lint")[] | unlocked[]] | unique[] | . + "\u0000"' >"$state/names"
  while IFS= read -r -d '' name; do
    printf '#!/bin/sh\nexit 0\n' >"$state/unlocked/$name"
    chmod +x "$state/unlocked/$name"
  done <"$state/names"
  : >"$state/log"
  if ! PATH=$state/unlocked:$PATH "$checkrun" lint --files0-from "$state/changed" 2>&1 |
    tee -a "$state/log"; then
    failed=1
    # Once more, only to name the files.
    PATH=$state/unlocked:$PATH "$checkrun" lint --json --files0-from "$state/changed" \
      2>/dev/null >"$state/findings" || true
    files=$(jq -js '[.[].path] | unique[] | . + "\u0000"' "$state/findings" | name_files) || files=
    error "Lint findings, see the log. To see them: checkrun lint${files:- FILE}"
  fi

  # A formatter changes the file, so there is no such stand-in: a file goes there
  # only if all of its formatters are locked ones.
  # shellcheck disable=SC2016 # The variables are those of jq.
  ask_plan '.[] | select([tools("format")[] | unlocked[]] == []) | .path + "\u0000"' >"$state/format"
  if [ -s "$state/format" ]; then
    # Formatting shows whether a file was formatted; the checkout gets its own
    # text back.
    if ! xargs -0 "$checkrun" format -- <"$state/format" 2>"$state/errors"; then
      failed=1
      error "Checkrun could not format, see the log."
    fi
    tee -a "$state/log" <"$state/errors"
    # `format` succeeds when a formatter fails, and only then shows what that
    # wrote to stderr. It is no proof of a bad file: some formatters cannot read
    # all valid ones, and what is really broken is a lint finding.
    if grep -qv '^checkrun: not found' "$state/errors"; then
      printf '::warning title=Checkrun::A formatter failed, so a file can be unformatted. See the log.\n'
    fi
    git diff --name-only -z >"$state/unformatted"
    if [ -s "$state/unformatted" ]; then
      failed=1
      git --no-pager diff
      files=$(name_files <"$state/unformatted")
      git checkout --quiet -- .
      error "Not formatted. To fix it: checkrun format$files"
    fi
  fi

  # A tool that is missing must not look like a pass.
  sed -n 's/^checkrun: not found/::warning title=Checkrun::Not found/p' "$state/log" | sort -u
  return "$failed"
}

case "${1:-}" in
  files) list_files ;;
  sources) fetch_sources ;;
  tools) install_tools ;;
  check) check_files ;;
  *)
    printf 'usage: run.sh files | sources | tools | check\n' >&2
    exit 2
    ;;
esac
