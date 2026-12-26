# Composite Actions

This directory contains reusable composite actions consumed by the workflows in
this repo and by other `cgraf78` repositories.

## Actions

- `platform-matrix` emits the shared OS/container matrix.
- `test-shards` validates a caller's test shards and expands the platform rows
  that they split.
- `macos-proof` drops the macOS rows of a default-branch push whose files a pull
  request run already proved, and `record-macos-proof` records such a run.
- `android-rust-toolchain` configures the runner-provided Android NDK for Rust
  aarch64 and x86_64 cross-builds.
- `shell-ci-prereqs` installs shell test dependencies by profile and setup mode.
- `shellcheck-inventory` validates a repository-owned typed inventory and runs
  ShellCheck over every reviewed program while excluding declared fixtures.
- `checkrun` fails when a changed file is unformatted or has a lint finding, by
  the rules and locked tool versions of `dotfiles-dev`.
- `rust-toolchain` installs Rust. For `stable` it uses the exact release in the
  caller's `ci/rust-toolchain.toml`, if there is one.
- `rust-ci-prereqs` installs Rust CI prerequisites that are not handled by
  `dtolnay/rust-toolchain`.
- `musl-build-prereqs` installs the musl linker toolchain, and optionally adds
  the Rust musl target, for repos whose crates link C code.
- `upload-release-assets` uploads the asset paths that `rust-release.yml`
  selected and attested, reconciles them against remote SHA-256 digests, and
  retries bounded uploads without preserving different remote bytes.
- `infra-retry` reruns a completed workflow's failed jobs once when every
  failed leaf job matches an allowlisted infrastructure failure signature.
- `termux-adb` stages the bounded `adb` wrapper and helper used by the Termux
  emulator worker.
- `android-sdk-packages` pre-installs, with bounded retries, the SDK packages
  the pinned `reactivecircus/android-emulator-runner` would otherwise download
  in one unretried attempt.
- `dotfiles-bootstrap` installs Dot and locked Mise tools, runs doctor when the
  full dependency provider converges, or stages and installs one exact
  standalone Dot payload for sandbox CI.
- `verify-release-scripts` is the narrow byte, mode, and managed-file-set check
  for vendored release scripts.
- `verify-consumer-sync` is the consumer-facing gate: it requires every
  `cgraf78/actions` ref and the verifier's own ref to match the repository lock,
  then runs `verify-release-scripts` for the same checked-out actions commit
  when the consumer tracks `scripts/release.conf`, compares vendored
  capability-harness scripts when it tracks `test/lib/capability-harness.conf`,
  and rerenders any generated release or checkout installer selected by
  consumer policy.

Keep composite actions narrow and reusable. If behavior is only needed by a
single reusable workflow, prefer keeping it in that workflow until a second
consumer appears.

`package-manager/lib.sh` is an internal source library shared by the Rust,
musl, and shell prerequisite actions. Their step shell runs the shared
`package-manager/run.sh` launcher so runner cancellation reaches the
watchdog even from nested installer functions. The watchdog owns package
cleanup, mirror timeouts, and retry classification.

`shared/infra-stall-markers.sh` is likewise a sourced library, not an action.
It owns the stable infrastructure-stall markers that `termux-adb`,
`android-sdk-packages`, and the Termux worker emit and `infra-retry`
classifies, so producer and classifier cannot drift apart. Producers print
them only at runtime: the runner echoes YAML into the job log, so a marker
written there would match every failure in that job.

`shared/verify-vendored-scripts.sh` is an internal command, not an action. It
owns the byte, mode, and managed-file-set comparison for every vendored script
family, so `verify-release-scripts` and the capability-harness check in
`verify-consumer-sync` enforce one contract.

`dotfiles-bootstrap` defaults to `mode: full`. `mode: stage` publishes a
private, self-contained payload at `stage-directory`; `mode: install-staged`
validates and installs that payload. Staging resolves current Dot `main` once;
installation consumes the exact self-contained origin without making a second
network or revision decision. The staged modes do not run the full host Mise or
doctor steps. Before `full` or `install-staged` invokes Dot, the action clears
inherited XDG path-root overrides so the client checkout under `HOME` remains
the authoritative configuration; other client environment variables are
preserved. When shared CI explicitly suppresses the client dependency provider,
`full` mode also suppresses its workstation-wide doctor smoke check; the
caller's repository tests remain the verifier for that deliberately smaller
dependency surface.

`shellcheck-inventory` expects a tracked, nonsymlink inventory whose records
are `program<TAB>path` or `fixture<TAB>path`. It discovers shell programs from
Git rather than trusting the inventory alone, so new ShellCheck-supported
scripts fail the gate until reviewed. Fixture rows remain visible, discoverable
coverage decisions but are not linted as standalone programs. The caller must
check out one repository at the `GITHUB_WORKSPACE` root and pass a normalized,
repository-relative inventory path. Newline-containing paths cannot be encoded
in the line-oriented inventory and therefore fail closed.

A tracked shell-program symlink is accepted only as an alias to an inventoried,
tracked, regular shell program inside the same repository. The alias itself is
not an inventory row and is not linted twice. Absolute, broken, external,
chained, or untracked targets remain errors.
