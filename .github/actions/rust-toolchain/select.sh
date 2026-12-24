#!/usr/bin/env bash
# select.sh TOOLCHAIN: print the Rust toolchain that a job should install.
#
# `stable` moves on its own, so a Rust release with new lints turns a default
# branch red without a change. A repository can therefore name the release that
# `stable` means in ci/rust-toolchain.toml, where Dependabot raises it by
# pull request. Cargo does not read the file in that folder, so local builds
# keep their own compiler. Every other request, such as a minimum supported
# version, passes unchanged.
set -euo pipefail

toolchain=$1
file=ci/rust-toolchain.toml
misplaced=.github/rust-toolchain.toml

# GitHub refuses Dependabot's pull requests for a version file below .github,
# so a pin there would grow old without a word.
if [[ "$toolchain" == stable && -e "$GITHUB_WORKSPACE/$misplaced" ]]; then
  printf '::error file=%s::move this file to %s, where Dependabot can raise it\n' \
    "$misplaced" "$file" >&2
  exit 1
fi

# `-L` finds a link without a target, which `-e` reports as missing.
if [[ "$toolchain" != stable ]] ||
  [[ ! -e "$GITHUB_WORKSPACE/$file" && ! -L "$GITHUB_WORKSPACE/$file" ]]; then
  printf '%s\n' "$toolchain"
  exit 0
fi

# A file that cannot be used must fail: falling back to the newest release
# would silently undo the pin. Accept one exact release and nothing else,
# because other settings of the file would have no effect here.
content=$(grep -vE '^[[:space:]]*(#|$)' "$GITHUB_WORKSPACE/$file") || content=''
pattern='^\[toolchain\]'$'\n''channel = "([0-9]+\.[0-9]+\.[0-9]+)"$'
if [[ ! "$content" =~ $pattern ]]; then
  printf '::error file=%s::expected only [toolchain] with channel = "X.Y.Z"\n' "$file" >&2
  exit 1
fi
printf 'Rust %s from %s\n' "${BASH_REMATCH[1]}" "$file" >&2
printf '%s\n' "${BASH_REMATCH[1]}"
