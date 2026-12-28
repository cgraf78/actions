# Reusable Workflow API

This document is the caller contract for the public reusable workflows in this
repository. The workflows intentionally own CI/release orchestration only:
checkout policy, platform selection, Rust/tool setup, secret handoff, release
drafting, asset upload, and publishing. Caller repositories own product
contracts such as package layout, whether to opt into the standard generated
installer, generated metadata, signing, and smoke-test assertions.

Callers must reference workflows by full 40-character commit SHA. Enable weekly
GitHub Actions Dependabot updates for third-party actions, let each update run
the caller's normal CI, and optionally enroll bot-authored updates in protected
auto-merge through `dependabot-automerge.yml`. Configure Dependabot to ignore
`cgraf78/actions` itself, as the examples do: those refs advance only with the
consumer lock, when a maintainer runs `consumer-ci/sync.sh` against the consumer
after a reviewed `actions` change lands.

Examples use `FULL_COMMIT_SHA` only as a drafting placeholder. For initial
adoption, add the example and then run `consumer-ci/sync.sh` from a reviewed
`actions` commit whose CI passed. The command writes the lock and substitutes
all runtime refs together; maintainers should not hand-edit several independent
SHA literals.

## Consumer version lock

GitHub requires a literal ref after `uses:` and resolves reusable workflows
before any job can read repository files. A caller therefore cannot interpolate
a lock value directly into workflow YAML. Each `cgraf78` consumer instead keeps
one authoritative commit in `.github/cgraf78-actions.lock` and treats all YAML
refs, vendored release scripts, and any opted-in release or checkout installer
as generated views of that value.

From a clean `actions` checkout at the reviewed commit, run:

```bash
consumer-ci/sync.sh <consumer-repository>
```

The maintainer command uses Mike Farah's `yq` v4 to read actual workflow and
composite-action mappings. The CI action uses the runner's compatible `yq` or
installs a checksum-pinned copy in its own temporary directory.

Consumers run the zero-input `verify-consumer-sync` action after checking out
their repository in normal CI. It verifies its own ref and every tracked
`cgraf78/actions` use in a workflow or composite action. When the repository
tracks `scripts/release.conf` and its generated managed manifest, it
automatically verifies the release-script set too; CI requires those two markers
together so deleting only the config cannot orphan formerly managed bytes. This
same policy may set `RELEASE_STANDALONE_INSTALLER=true`; the verifier then
rerenders the top-level `install.sh` and checks its bytes, type, mode, and Git
tracking state. This mirrors the sync command without a separate path knob that
could accidentally bypass the check. A tracked
`scripts/checkout-installer.conf` applies the same render-and-compare contract
to a source-distributed checkout bootstrap without requiring release assets. A
Dependabot update to only a literal SHA therefore fails closed until a
maintainer synchronizes the lock and derived bytes.

## `dependabot-automerge.yml`

`dependabot-automerge.yml` gives callers one narrowly scoped path for landing
Dependabot version and security updates after their normal protected CI passes.
The caller on the default branch listens for `workflow_run` completion of
`Tests`. The reusable workflow accepts successful Dependabot-initiated
`pull_request` runs from the same repository's `.github/workflows/test.yml`.
It uses GitHub's API to find the unique open, nondraft Dependabot pull request
from that same branch and repository to the default branch at the tested SHA.
It never checks out, downloads, or runs anything from the triggering run.

The job requests a protected squash merge with the tested SHA as a server-side
precondition. GitHub still enforces required checks, approvals, and branch
freshness. If those requirements prevent a direct merge, the pull request stays
open, and the workflow does not queue a merge for later. A new successful
`Tests` run can try again.

The job reads the merge API's HTTP status, not its message text. A refusal
does not fail the run. GitHub uses 405 when the branch is behind, a
requirement is unmet, or the base moved. The job records that as a warning
with GitHub's message, because a 405 can also be permanent, for example when
squash merges are disabled. GitHub uses 409 when the head moved after the
tested SHA. The job records that as a notice, because the newer push gets its
own `Tests` run. Any other status, or no response, fails the run. That covers
authentication or permission errors, validation errors, rate limits, and
server errors.

With "Require branches to be up to date before merging", merging one
Dependabot update leaves the others behind. They stay open until their branch
moves. Dependabot rebases on its own only when a pull request conflicts with
its target. It refuses `@dependabot rebase` from `GITHUB_TOKEN` and from GitHub
Apps, so this workflow cannot ask for one. A maintainer with push access can
comment `@dependabot rebase` on a behind pull request. Dependabot's rebased
head then runs `Tests`, and the workflow merges it if it passes.

Require the ordinary test checks on the default branch and allow squash
merges. Grant the reusable job `contents: write` and `pull-requests: read`.
Repository auto-merge does not need to be enabled. GitHub suppresses a separate
`push` workflow after a merge using `GITHUB_TOKEN`.

The optional `linux-runner` input accepts a JSON runner label string or label
array, for example `'["self-hosted","Linux","X64","shell-ci"]'`. Empty retains
`ubuntu-24.04`. A custom runner must provide Bash, `gh` with API pagination,
`jq`, and `mktemp`.

An example caller is available at `examples/dependabot-automerge.yml`. When
upgrading from the old `pull_request_target` caller, update the caller and
advance the shared revision in the same change. The new trigger takes effect
once the caller is on the default branch. If the old workflow was disabled
to land the migration, re-enable it only after verifying the new caller on the
default branch. Keep the ordinary required checks enabled throughout. Use
`examples/dependabot.yml` for GitHub Actions updates, or
`examples/dependabot-rust.yml` for a Rust repository that should also receive
Cargo updates. Both examples exclude `cgraf78/actions` because its lock,
workflow refs, and optional vendored scripts must advance as one reviewed unit
through `consumer-ci/sync.sh`; every Dependabot PR the configuration does create
can then satisfy the consumer consistency gate.

## `mise-lock-refresh.yml`

`mise-lock-refresh.yml` gives repositories with a committed Mise lock one
reviewable weekly update path. The caller owns its `schedule` and optional
`workflow_dispatch` trigger; reusable workflows cannot define those triggers
for their consumers. The caller job grants `contents: write` and
`pull-requests: write`, then passes a repository-scoped write deploy key.

The workflow resolves from an exact snapshot of the default branch in a
read-only job. It requires the config and lock to be tracked, regular,
nonsymlink repository-relative files, truncates the lock before `mise lock
--global` so removed tools cannot survive, runs the optional caller verifier,
and rejects every changed or untracked path except the declared lock. A binary
full-index patch is the only payload crossing into the write-scoped job.

The publishing job refuses to proceed if the default branch moved during
resolution. It applies and revalidates the patch, force-updates only
`automation/mise-lock-refresh` with a lease, and creates or updates exactly one
pull request. After the PR exists, it amends the commit and pushes through the
deploy key. That real `synchronize` event attaches ordinary protected
`pull_request` checks to the final commit; `gh pr merge --auto --squash` then
waits for those protections. The workflow never pushes the default branch and
does not bypass protection with an administrative merge.

Callers must enable repository auto-merge and require their normal CI contexts.
Use a deploy key that can write only the caller repository; do not reuse a
cross-repository machine credential. A caller may reuse an existing
repository-only automation deploy key when its scope and rotation policy are
appropriate.

### Inputs

| Input | Default | Contract |
| ----- | ------- | -------- |
| `project_name` | required | Nonempty single-line display name used in the generated commit and PR. |
| `mise_config_file` | required | Tracked repository-relative Mise config used as the global config. |
| `mise_lock_file` | required | Tracked repository-relative lockfile; it must be the only path changed by resolution and verification. |
| `verify_command` | `""` | Optional caller-owned Bash snippet run after resolution and before patch creation. |
| `mise_version` | `2026.7.11` | Exact Mise release used for regeneration. |
| `take_now` | `""` | Tools, by their config names and separated by commas, whose newest release is taken without the waiting period. |

### Waiting period

An update merges by itself, so a refresh takes only releases that are at least
seven days old. That gives others time to notice a hijacked release.

- Only the refresh waits. `mise install` takes the locked version at any age, in
  CI and on every machine.
- A locked version that is younger stays. Mise alone would take it back, so the
  workflow keeps its entry, unless the manifest asks for a lower version or the
  project has withdrawn the release.
- For an urgent security fix, start the calling workflow by hand and name the
  tool: `gh workflow run update-mise-lock.yml -f take_now=aqua:astral-sh/ruff`.
  The caller must declare and pass on that input, as the example does. All other
  tools still wait. A name that the config does not have is an error. A tool that
  the config pins to one version needs a change there instead.
- When all releases of a tool are too young, the refresh fails. Name the tool in
  `take_now`, or wait.
- Mise cannot hold back a release whose date it does not know, and takes it at
  once. Tools from `aqua:` and `github:` have dates.
- The wait is about new versions. Files that a project replaces in an old release
  show as a new checksum in the pull request.

### Secrets

| Secret | Required | Contract |
| ------ | -------- | -------- |
| `deploy_key` | yes | Private write deploy key scoped only to the caller repository. Its post-PR push triggers protected CI on the final commit. |

An example caller is available at `examples/mise-lock-refresh.yml`. As with the
other public workflows, replace its drafting placeholder by running
`consumer-ci/sync.sh` from the reviewed provider commit.

## Required Check Contract

The public `shell-ci.yml`, `rust-ci.yml`, and `termux-ci.yml` workflows each
expose a job named `Required`. GitHub combines that name with the caller's job
key, producing a stable context such as `shell / Required`.

Branch protection should require this aggregate context instead of selector,
platform, quality, or runtime implementation contexts. The aggregate fails
closed when a mandatory child job fails, is cancelled, or is unexpectedly
skipped.

The Shell aggregate always requires its conventional Platforms and real Termux
runtime. When `shellcheck-inventory-path` is configured, it also requires the
single Ubuntu ShellCheck job; that leaf may be skipped only when the input is
empty. The Rust aggregate always requires Platforms, Quality, Android package,
and real Termux runtime. With a nonempty `audit-command`, it also requires the
RustSec advisory audit on every event; only an explicitly disabled audit may be
skipped. This rule keeps one stable required context while preventing a known
vulnerable dependency graph from passing pull-request checks.
Neither family accepts a skipped Android/Termux result.

Dependabot-triggered workflows receive a read-only token and only secrets stored
for Dependabot. After reviewing the proposed workflow commit, callers that
require sensitive repository Actions secrets should recreate the bump on a
trusted branch before treating its CI result as authoritative. An equivalent
Dependabot secret is appropriate only when it is intentionally least-privileged
and safe to expose to the proposed dependency code before review. In particular,
do not expose a private-repository deploy key to an unreviewed reusable-workflow
update. Re-running the bot-authored workflow as another actor does not restore
repository Actions secrets. See GitHub's
[Dependabot workflow restrictions](https://docs.github.com/en/code-security/reference/supply-chain-security/dependabot-on-actions#restrictions-when-dependabot-triggers-events).

## Infrastructure Retry Action

The `infra-retry` composite action lets a caller smooth over a small allowlist
of failures caused before repository code runs. It recognizes GitHub runner
job-container pulls that exhausted the runner's own retries due to transient
registry transport failures or because Docker Hub refused the anonymous login, pinned ShellCheck archive downloads that
exhausted curl's retries before repository inventory began, and the
`infra-stall:` markers this repository's own supervisors print when a bounded
step gives up: package commands that hit their deadline, Android SDK package
installs that exhausted their attempts, and Termux emulator setup (package
service, APK install, bootstrap) that never became ready. It also retries a
job whose hosted runner GitHub shut down mid-job, recognized only by the
runner's own `##[error]The runner has received a shutdown signal.`
annotation, so it can apply after repository code started. The same holds for a
runner that stopped answering: GitHub ended the job while one of its steps was
still in progress, no earlier step failed, and the job has no log, all of this
unchanged a minute later. Repository code that brings down its own runner looks
the same and also gets one rerun.

It accepts three failures from a caller's own command. In the first, the command
lost its connection to GitHub: curl, Git, or the lookup of the newest Dot
release says that a GitHub host was not resolved or not reached. This must be
the last output before the job's final error, and that error must carry the exit
code the failure leads to. Between them only a report of the same failure may
stand: a failed download's own line, a shell trace with the same exit code, or
the Termux worker's crash log. Any other output, a test summary with failures, an
HTTP status, a certificate error, or another host keeps the job red. One case
cannot be told apart from the log: a check that prints such a message on purpose
and then fails without a word and with the same exit code. It costs one rerun.

The second is a download that waited for GitHub until its deadline and then
printed `infra-wait: GitHub download of NAME used up its waits (exit N)`; see
[Pinned release downloads](#pinned-release-downloads). The line stands for any
passing cause, an HTTP status included, because the downloader has already told
a passing one from a lasting one. The rules on position and exit code above
apply to it. A caller may still name the download (`could not download NAME`)
and exit 1.

The third is a `dot update` that failed only because Shdeps lost its connection
while it read a dependency's releases: every failed row must read `release
metadata fetch failed` with a connection-level curl exit, and nothing but that
update may have failed the job. A row that names an HTTP status, or no cause,
stays red.

The action does not retry
ShellCheck findings, tests, builds, package-manager dependency or conflict
errors, authentication failures, or mixed infrastructure/application
failures.

The runner echoes every step's script, inputs, and environment into the job
log before the step runs, so a phrase written in a `run:` block appears in
every log that reached that step, even when its branch never executed. The
`infra-stall:` markers are therefore printed only at runtime, from variables
in `.github/actions/shared/infra-stall-markers.sh` (the POSIX package-manager
library keeps one literal copy in its sourced script), and the workflow
contract test rejects any workflow, action, or example YAML that spells one
out.

The classifier runs from the default branch, so it can be newer or older than
the failed run's workflow pin. Both mismatches fail closed: a run pinned
before the Termux bootstrap and in-sandbox package markers existed, such as a
pull request opened before its repository's lock bump, gets no automatic
retry for those two stalls, and while a lock-bump pull request is open the
older default-branch controller does not retry the new bootstrap, package, or
Android SDK markers. The package-service and ADB setup markers are unchanged
and keep retrying across both.

The action inspects failed leaf-job logs and ignores failed derived
`Required` and installed-profile `Result` aggregates. It reruns failed jobs
through GitHub's API when every failed leaf is allowlisted and `run_attempt`
is exactly `1`. A cancelled, timed-out, or indeterminate sibling blocks the
rerun. So does a newer run for the same pull request, or for the same event on
the same branch, which the rerun would cancel. For a network-step deadline, the runner's timeout notice must accompany
a failed prerequisite step in the job's structured step results. A failed
second attempt remains a hard failure.

Callers opt in with a controller on their default branch. Pin the action to a
reviewed 40-character commit, substitute the caller's workflow name, and do not
make the controller itself a required check:

```yaml
name: Retry CI infrastructure failures

on:
  workflow_run:
    workflows: [Tests]
    types: [completed]

permissions: {}

jobs:
  retry:
    if: >-
      github.event.workflow_run.conclusion == 'failure' &&
      github.event.workflow_run.run_attempt == 1
    runs-on: ubuntu-24.04
    permissions:
      actions: write
      contents: read
    steps:
      - uses: cgraf78/actions/.github/actions/infra-retry@FULL_COMMIT_SHA
        with:
          github-token: ${{ github.token }}
          repository: ${{ github.repository }}
          run-id: ${{ github.event.workflow_run.id }}
          run-attempt: ${{ github.event.workflow_run.run_attempt }}
          conclusion: ${{ github.event.workflow_run.conclusion }}
```

`workflow_run` uses the controller from the default branch. It does not execute
or check out code from the failed branch, and its token is scoped to Actions
reruns plus read-only repository contents.

The Actions repository keeps a default-branch-only live canary for this
boundary because pull-request CI cannot make GitHub load a changed
`workflow_run` controller. After changing the controller or its classifier,
dispatch `.github/workflows/test.yml` on `main` first with `retry_canary=infra`
and then with `retry_canary=application`. Both source runs deliberately fail.
The infra run must gain exactly one failed-job rerun and stop at attempt 2.
The application run must remain at attempt 1. The canary has read-only
contents permission and cannot dispatch or rerun anything itself. Ordinary push, pull-request,
schedule, and `workflow_dispatch` runs default to `retry_canary=none` and skip
the canary job.

## ShellCheck Inventory Action

The `shellcheck-inventory` composite action validates a repository-owned list of
shell programs and fixtures, then lints every program. The caller must check out
one repository at the `GITHUB_WORKSPACE` root and install `bash`, `git`, and
`shellcheck` before invoking the action. The shared Shell CI workflow owns those
prerequisites for its callers; the narrow composite action intentionally uses
the caller-provided ShellCheck version.

Pin the action to a reviewed 40-character commit and pass a tracked, nonsymlink
inventory:

```yaml
- uses: cgraf78/actions/.github/actions/shellcheck-inventory@FULL_COMMIT_SHA
  with:
    inventory-path: .github/shellcheck-files.txt
    exclude-codes: SC1091
```

The inventory is line-oriented. Blank lines and comments beginning in column
one are ignored; records use a literal tab:

```text
# type<TAB>repository-relative path
program<TAB>bin/tool
fixture<TAB>test/fixtures/intentionally-invalid.sh
```

Replace each `<TAB>` marker with one literal tab. `program` rows are linted.
`fixture` rows are explicit, visible exclusions for shell-shaped test data that
should not pass as standalone programs.

Discovery recognizes common shell extensions, supported shebangs, and leading
`# shellcheck shell=...` directives, including BusyBox. An extensionless sourced
library without a shebang needs a supported directive to opt into coverage.
Direct action users need ShellCheck 0.11 or newer for the BusyBox dialect; the
shared Shell CI workflow provides the reviewed version for its callers.
`exclude-codes` applies a validated, repository-wide exception list for this
action invocation without changing direct ShellCheck behavior elsewhere.
Discovery also examines nonignored, untracked files; run the action before
generating scripts or add intentional build output to `.gitignore`.

## Checkrun Action

The `checkrun` composite action checks the files that a pull request or a push
changed, as the commit hook does on an installed machine. It is for commits that
were made elsewhere. A file that is unformatted or has a finding fails the job.
The error names the files and the command: `checkrun format FILE` formats them,
`checkrun lint FILE` shows the findings again.

- The rules, the ignore lists and the locked tool versions come from the newest
  `cgraf78/dotfiles-dev`, and Checkrun from its own `main`, as on every installed
  machine. Generated and vendored files stay out by the same ignore lists.
- Only changed files count, so a new tool version cannot fail a change that did
  not touch the file. The checkout needs `fetch-depth: 2`. Of a push with several
  commits, only the last one is checked when the branch is new or the repository
  is private, because the step has no credentials to fetch the older one. A
  notice says so. Links are skipped.
- It checks the commit: tracked files that an earlier step changed are put back
  first. So let it be the last step of its job.
- A download is tried three times. If it still fails, the run gets a warning that
  the check was skipped, and stays green. A lock file that cannot be installed
  gives the same warning.
- Only locked tools judge a file, besides plain syntax checks such as `zsh -n`.
  Rust and C formatting and systemd units are not checked, and the log says so. A
  tool that is missing or a formatter that fails gives a warning. Schemas are not
  checked.

Shell CI runs it in the ShellCheck job when the caller sets `checkrun: true`, and
Rust CI as the last step of the Ubuntu quality job. A repository that calls both
sets it for Shell CI only.

## Common Contracts

### Command Inputs

Inputs ending in `-command` are shell snippets evaluated with Bash after checkout
and after the workflow has changed into `working-directory` when that input is
available.

Command snippets are caller-owned. Keep them small and prefer invoking scripts
checked into the caller repository:

```yaml
with:
  package-smoke-command: |
    scripts/package-release.sh "$RUST_TARGET" "$ASSET_PLATFORM"
    scripts/smoke-release.sh "$ASSET_PLATFORM"
```

The shared workflows pass commands through environment variables before
`eval`-ing them. That keeps GitHub expression interpolation out of the script
body and gives the caller one explicit boundary for custom behavior.

### Matrix Sets

`shell-ci.yml` and `rust-ci.yml` accept `matrix-set`:

| Value  | Behavior                                                                                            |
| ------ | --------------------------------------------------------------------------------------------------- |
| `auto` | Push and pull request runs use the high-signal `core` matrix; scheduled and manual runs use `full`. |
| `core` | Force the high-signal matrix.                                                                       |
| `full` | Force the full platform matrix.                                                                     |

Internal worker workflows accept only concrete `core` or `full` because the
public workflow owns event-policy decisions.

### macOS on the Default Branch

GitHub runs few macOS jobs at once for an account, and a squash merge usually
puts on the default branch exactly the files that the pull request run tested
there. `shell-ci.yml` and `rust-ci.yml` accept `macos-on-main`:

| Value          | Behavior                                                                                       |
| -------------- | ---------------------------------------------------------------------------------------------- |
| `always`       | Every push runs macOS.                                                                         |
| `when-changed` | A push to the default branch skips macOS if a pull request run passed there with the same files. |

With `when-changed`, a pull request run whose platform jobs all passed uploads a
small artifact in its own job, `Record macOS proof`. The artifact's name is a hash
of the tested files (their Git tree, not the commit), the caller's workflow, the
called workflow, and its inputs. A later push skips its macOS rows only if it
finds that name on an artifact of a pull request run of the same workflow, from a
branch of the same repository, and both the run and the artifact are less than 24
hours old. A notice in the push's run links to that proof. A problem with the
record never fails a pull request; the push then just runs macOS.

In every other case the push runs macOS as before: a changed file, workflow, or
input, no record, an old one, one from a fork, or an API that does not answer.
Pull requests, scheduled and manual runs, and all other platforms are unaffected,
and `Required` still reports on every push. Keep a scheduled run that includes
macOS: it finds what changes outside the repository, such as a new runner image.

The hash cannot see what a test reads beyond the files and inputs. Keep `always`
if the macOS tests depend on the event, the branch name, the Git history, or a
secret that pull requests do not get.

If the caller's command names the tested commit, the hash uses that commit's
files instead, so such a caller can skip too.

### Dependency Token

Public CI workflows accept optional secret `DEPENDENCY_GH_TOKEN`. Every
caller-owned command in the CI workflows (`shell-ci`, `rust-ci`, `bash32-ci`,
`termux-ci`), on every platform and inside the Termux app sandbox, receives it
as `GH_TOKEN`, and receives `DEPENDENCY_GH_TOKEN` or else the
caller's read-only workflow token as `GITHUB_TOKEN`. Without that fallback, a
command that installs dependencies or reads release metadata shares GitHub's
60/hour anonymous quota with every job behind the runner's IP and fails
intermittently. Shdeps and `gh` prefer `GH_TOKEN`, so an explicit token still
wins, and private dependencies still require it. The Termux sandbox receives
the tokens as owner-only files copied with the command, never in the runner
script the job log echoes, and the runner deletes them before the command runs.

Use this for private dependency downloads or GitHub API rate-limit avoidance.
Do not use it for release upload permissions; `rust-release.yml` uses
`github.token` only at its write boundaries, and its caller commands, which run
with write and attestation permissions, receive no token at all.

With `setup: dotfiles` and `dotfiles-provider: true`, the dependency bootstrap
step likewise exposes the caller's read-only workflow token as Shdeps'
`GITHUB_TOKEN` fallback; without the provider it installs nothing that needs
it. This keeps parallel public-repository installs out of GitHub's shared
anonymous quota. A supplied `DEPENDENCY_GH_TOKEN` remains `GH_TOKEN` and wins
under Shdeps' documented credential precedence, so private dependencies still
require an explicit cross-repository credential.

### Pinned release downloads

The `download-release-asset` composite accepts `repository`, `tag`, `asset`,
`output`, and `sha256`. Supply the exact release asset name, including literal
plus signs, and a pathname with an existing parent directory. The optional
`max-time` input bounds one transfer, up to 600 seconds. The `retries` input is
still accepted and no longer has an effect. The action publishes the archive only
after the pinned digest matches. It requires curl, standard shell tools and `sha256sum` or `shasum`.

The download and shell prerequisite composites use the public asset URL first,
because all jobs of a repository share 1000 GitHub API requests an hour. When
GitHub refuses the public download, they use the read-only workflow token with
the GitHub release API, which needs jq; the prerequisite composite installs jq in
a job container whenever a profile downloads a release. Both paths retain the
same asset and checksum pin.

A round tries both. When neither delivers and the cause can pass, the download
waits 2, 5, 15, 45, and 90 seconds between rounds, or longer when the server's
`Retry-After` asks for it. Passing causes are HTTP 408, 425, 429, and 5xx, lost
connections, timeouts, a public 403 (GitHub refusing the runner's address), and
an API 403 that names a limit. Everything else fails at once: a missing file, a
token without access, a certificate error, a wrong checksum. One deadline of 240
seconds covers all rounds with their transfers. Each refusal logs the server
that sent it.

### Concurrency Scope

The public shell and Rust workflows cancel an older run only when its
repository, event, pull request or ref, CI family, and `concurrency-scope` all
match a newer run. The optional scope defaults to `default`, which is
appropriate when a caller invokes a CI family once.

Callers that invoke the same family more than once in one workflow must pass a
distinct, stable scope for each call. The scope only needs to be unique within
that caller repository and CI family:

```yaml
jobs:
  shell:
    uses: cgraf78/actions/.github/workflows/shell-ci.yml@FULL_COMMIT_SHA
    with:
      concurrency-scope: shell
      test-command: tests/shell-test

  shellcheck:
    uses: cgraf78/actions/.github/workflows/shell-ci.yml@FULL_COMMIT_SHA
    with:
      concurrency-scope: shellcheck
      test-command: tests/shellcheck-test
```

### Updating the managed tmux build

The [tmux build lock](../.github/actions/shell-ci-prereqs/tmux-build.lock)
owns the managed CI and Shdeps selection. Start the bump after publishing
an explicit stable tag in `cgraf78/tmux-builds`.

1. Read the published checksums with
   `gh release download "$tag" --repo cgraf78/tmux-builds --pattern SHA256SUMS --output -`.
   Verify the four Linux and macOS archives against that manifest. Update
   `TMUX_BUILD_VERSION` for the upstream archive names, `TMUX_BUILD_RELEASE`
   for the downstream tag, and the four checksums in the Actions lock.
   `TMUX_BUILD_REPORTED_VERSION` derives the embedded version from the tag
   and adds `+cgraf78`. A rebuild can advance the downstream revision alone.
2. Commit the provider change and run `consumer-ci/sync.sh --self`. Follow
   the [self-pin cycle](../AGENTS.md#self-pin-cycle) to retain the internal
   action commit. Validate the fresh-server version and sixel support in
   the provider's Shell smoke job before landing.
3. From the landed Actions checkout, run
   `consumer-ci/sync.sh <consumer-checkout>` for each affected repo. Find
   `tmux-pinned` in the consumer workflows. Include base dotfiles for its
   Shdeps install. Sync updates the workflow SHA and the generated Shdeps
   lock together. Commit the generated changes and check each consumer PR.
4. Check the base stack's real Shdeps install and Termnav's WezTerm image
   paste. Base CI compares the downstream release, binary bytes, and
   fresh-server version with the shared installer. Consumer sync verification
   also covers all four platform digests. It checks each repo against its
   committed Actions SHA, so an older coherent pin still needs a sync PR.

The exact compatibility floor is a separate support policy. The focused
Termnav and tmux-tools floor jobs track it. Termux keeps its native package.

### Updating the managed WezTerm build

The [WezTerm build lock](../.github/actions/shell-ci-prereqs/wezterm-build.lock)
owns the managed CI and Shdeps selection. Choose an immutable release from
[cgraf78/wezterm-builds](https://github.com/cgraf78/wezterm-builds/releases).
Use that repository's [lock generator](https://github.com/cgraf78/wezterm-builds#move-or-roll-back-the-dotfiles-pin)
to render `snapshot.lock` from the chosen release into the Actions build lock.
The same recipe selects an earlier snapshot for rollback.

Commit the lock and follow the [self-pin cycle](../AGENTS.md#self-pin-cycle).
After the provider lands, run `consumer-ci/sync.sh <consumer-checkout>` for
base dotfiles and the repos using `wezterm-pinned`. Sync copies the complete
lock next to the tracked Shdeps hook and updates the consumer's pinned action
references. The verifier checks all package rows, including targets that CI
does not run. Check the provider WezTerm smoke, the base Shdeps install, and
Termnav's real image-paste test.

## Test Shards

A platform job takes as long as all its suites together. Where a few platforms
decide the wall time, split only those into parallel jobs:

```yaml
test-command: test/run
test-shards: >-
  [{"name": "part 1", "command": "test/run --part 1/2", "platforms": ["macOS"]},
   {"name": "part 2", "command": "test/run --part 2/2", "platforms": ["macOS"]}]
termux-shards: >-
  [{"name": "part 1", "command": "test/run --part 1/2"},
   {"name": "part 2", "command": "test/run --part 2/2"}]
```

`test-shards` of `shell-ci.yml` and `rust-ci.yml` covers the platforms of the
matrix:

- A shard without `platforms` runs on every platform. A platform that no shard
  applies to keeps `test-command`.
- A platform must be in the matrix of every event: with `matrix-set: auto`,
  pushes and pull requests have no WSL, Fedora, or Alpine, so naming one fails.
- Jobs are named `<platform> / <shard>`. Names are unique on each platform and
  cannot be `Required` or `Result`, which name derived jobs.
- Each shard starts on a fresh runner, with the same setup as an unsplit job,
  and must build what it needs. More shards than needed cost runner time, and
  an account runs only a few macOS jobs at once.
- `Required` fails when any shard fails. The macOS proof for the default branch
  covers all macOS shards of a call together.

Termux is not a platform of the matrix. It has its own list, `termux-shards` in
`shell-ci.yml` and `test-shards` in `termux-ci.yml`, whose shards cannot name
platforms. It replaces the Termux command, and the host command runs in every
shard. The jobs are named `Android / Termux x86_64 / <shard>`. `rust-ci.yml`
cannot split its Termux job.

A malformed list or an unknown platform fails the run. The workflow cannot see
which suites a command runs, so a suite that is in no shard goes unnoticed
here. Let the test runner derive the parts from its one list of suites, and
test that every suite is in exactly one part.

## `shell-ci.yml`

`shell-ci.yml` runs shell-tool tests across the shared platform matrix.

### Inputs

| Input                 | Default  | Contract                                                                           |
| --------------------- | -------- | ---------------------------------------------------------------------------------- |
| `concurrency-scope`   | `default` | Stable identity for this call. Must differ between multiple shell calls.          |
| `force-dotfiles-update` | `false` | With `setup: dotfiles`, refresh shdeps before conventional-platform dependency resolution. |
| `dotfiles-shdeps-update-policy` | `config` | Dot policy override across conventional platforms and Termux. Supported values are `config`, `pinned`, and `latest`. |
| `dotfiles-provider`   | `false`   | With `setup: dotfiles`, run the client's configured Dot dependency provider.      |
| `profiles`            | `""`     | Comma-separated prerequisite profiles used by conventional platforms and Termux.   |
| `shellcheck-inventory-path` | `""` | Repository-relative typed inventory for one Ubuntu ShellCheck gate. Empty disables it. |
| `shellcheck-exclude-codes` | `""` | Validated comma-separated ShellCheck codes excluded from the shared lint invocation. |
| `checkrun` | `false` | Also check the changed files with the [`checkrun`](#checkrun-action) action, in the ShellCheck job. |
| `matrix-set`          | `auto`   | Platform matrix policy. See [Matrix Sets](#matrix-sets).                           |
| `macos-on-main`       | `always` | Whether a push to the default branch repeats macOS. See [macOS on the Default Branch](#macos-on-the-default-branch). |
| `linux-runner`        | `""`     | JSON runner label string or label array for every Linux job; empty retains hosted defaults. |
| `setup`               | `none`   | Named setup mode. Supported values are `none`, `checkrun`, and `dotfiles`.         |
| `test-command`        | required | Caller-owned Bash command run on every conventional platform and, by default, Termux. |
| `test-shards`         | `""`     | Optional JSON list of parallel jobs that replace `test-command` on the platforms they name. See [Test Shards](#test-shards). |
| `termux-command`      | `""`     | Android-specific command override. Empty reuses `test-command`; it never skips CI. |
| `termux-cores`        | `2`      | Positive integer number of virtual CPU cores assigned to the Android emulator. |
| `termux-host-command` | `""`     | Optional Ubuntu-host preparation for artifacts copied into Termux.                 |
| `termux-profiles`     | `""`     | Android override. Empty reuses `profiles`, then falls back to `runtime`.            |
| `termux-shards`       | `""`     | Optional JSON list of parallel emulator jobs that replace the Termux command. See [Test Shards](#test-shards). |

For example, `linux-runner: '["self-hosted","Linux","X64","shell-ci"]'`
routes the selector, conventional Linux platforms, ShellCheck, Termux, and
aggregate jobs to matching runners. The macOS runner, selected matrix entries,
and distribution container images are unchanged. An empty input preserves each
job's original hosted runner label. A nonempty input must contain one JSON
string or a nonempty array of nonblank label strings.

Custom runners must supply an Ubuntu-compatible environment, Bash, Git, jq,
Docker for distribution containers, and the Java/Android SDK tools needed by
the emulator. Termux requires readable and writable `/dev/kvm`; a container
with that access already configured does not need a udev daemon. The WSL
simulation requires permission to bind-mount `/proc/version`. Use clean runner
environments between jobs so that package installs and that simulated kernel
identity cannot leak into subsequent platforms.

`termux-cores` changes only the emulator's CPU allocation. For example,
`termux-cores: 4` allows a runner with enough CPU capacity to keep Termux's
bootstrap within the existing bounded readiness checks. Omitting it retains
two cores; Android API level, platform coverage, and timeout budgets do not
change.

Supported generic profiles are `base`, `jq`, `python`, `zsh`, `lua`, `neovim`,
`tmux`, `tmux-pinned`, `tmux-floor`, `tmux-floor-exact`, `wezterm-pinned`, `openssh-netcat-lsof`,
`procps`, `cron`, `fd`, `ripgrep`, `hostname`, and `shellcheck`.

`tmux-pinned` is the profile for testing the managed build on Linux, macOS, and
WSL. It selects the OS and architecture archive from
[`shell-ci-prereqs/tmux-build.lock`](../.github/actions/shell-ci-prereqs/tmux-build.lock),
verifies its SHA-256, and adds the executable to `PATH`. It exports
`CI_TMUX_PINNED_BIN` (absolute path), `CI_TMUX_PINNED_VERSION` (embedded version),
and `CI_TMUX_PINNED_RELEASE` (downstream tag including the leading `v`).
Standalone jobs can request it directly through the `shell-ci-prereqs`
composite action. Follow the [managed tmux update procedure](#updating-the-managed-tmux-build)
to change the pin.
For consumers with a Shdeps tmux hook, the same sync copies the lock next to
the hook. `verify-consumer-sync` checks the copy against the pinned Actions
commit, including the archive digests for platforms outside the current job.

`wezterm-pinned` verifies the selected package's SHA-256 and embedded CLI
version. Request it through the standalone `shell-ci-prereqs` action with
`matrix-name: Ubuntu` for Ubuntu 24.04 x86_64 or `matrix-name: macOS` for
macOS arm64 or x86_64. On macOS it extracts the universal app into
`RUNNER_TEMP` and adds its executables to `PATH`. It exports
`CI_WEZTERM_PINNED_BIN` and `CI_WEZTERM_PINNED_GUI` (absolute paths),
`CI_WEZTERM_PINNED_VERSION` (embedded version), and `CI_WEZTERM_PINNED_RELEASE`
(snapshot tag). Follow the [managed WezTerm update procedure](#updating-the-managed-wezterm-build)
to change the selection.

`tmux` installs each platform's own tmux.
`tmux-floor` does the same wherever that tmux is at least the supported floor
(`TMUX_FLOOR_VERSION` in `shell-ci-prereqs/lib.sh`); on CentOS Stream, whose
tmux is older, it builds that release from its checksum-pinned source instead.
It also exports `CI_TMUX_FLOOR` to later steps on conventional platforms, so a
caller's suites can check their own declared minimum against it, and, where it
built the floor, `CI_TMUX_FLOOR_EXACT=1`, so they can check they run exactly
that release. `tmux-floor-exact` builds that same floor on Ubuntu and exports
both variables for a focused minimum-version job.

Termux installs its own tmux for `tmux` or the legacy `tmux-floor` profile.
When using `tmux-pinned` or `tmux-floor-exact` on a shared desktop workflow,
set `termux-profiles` explicitly to the native `tmux` profile plus the other
Termux prerequisites. With
`setup: dotfiles`, the named setup installs its own fixed package list and
ignores the caller's `profiles`, these included. Termux additionally supports
`runtime` as a lightweight alternative to `base`: both provide Bash and
`termux-exec`, while `base` also provides Git and curl. The `procps` profile
provides a full procps-compatible `ps` on Linux; macOS uses its system `ps`
without an additional Homebrew package. The command-oriented profiles
intentionally follow platform naming: for example, `fd` installs Debian's
`fdfind`, while platforms that package the command as `fd` keep that name.

Termux installs the Android equivalents of generic profile capabilities from
the same profile list, including when a named setup mode is selected. Its job
always runs. Callers use `termux-command` only for genuinely product-specific
preparation or test selection.

The runner also activates Termux's `termux-exec` compatibility layer before
caller code runs. Repository scripts can therefore keep portable Linux
shebangs such as `#!/usr/bin/env bash` instead of embedding an app data path.
Before installing profile capabilities, the runner fully upgrades the pinned
APK's bootstrap packages against the configured repository. This keeps
executables and their shared libraries on one supported Termux package state.
Packages that Termux recommends come along, except `clang`, which the `python`
profile would otherwise pull in through `pip`. There is no compiler profile; a
caller command that needs one installs it itself.

The emulator gets the DNS servers behind the host's local resolvers, not the
first ones in `/etc/resolv.conf`. Some GitHub-hosted runners put an egress proxy
there that answers a loopback address of the host for `api.github.com`, which
Android cannot reach. If the host names no other IPv4 server, the job warns and
the emulator keeps its own choice.

With `base` or `setup: dotfiles`, the runner then checks that `api.github.com`
answers. If it does not, the runner waits up to about three minutes and prints
where the connection stopped. If the API still does not answer, it prints a
warning and runs the caller's command anyway, which may not need the API.

`force-dotfiles-update` maps to the dotfiles `SHDEPS_FORCE=1` API at the
conventional-platform bootstrap boundary. It defaults off so ordinary callers
keep the cache-first bootstrap. `dotfiles-shdeps-update-policy` defaults to
`config`, preserving the policy committed by the client. Setting it to `pinned`
or `latest` exports the corresponding `DOT_SHDEPS_UPDATE_POLICY` override before
Dot runs on both conventional platforms and Termux. Invalid values fail before
bootstrap. `dotfiles-provider` is an independent opt-in:
the default setup installs only the caller's explicit CI profiles, while the
dotfiles owner can exercise its complete provider policy before end-to-end
tests. Termux starts from a fresh application sandbox and does not restore that
cache. With `setup: dotfiles`, the worker instead uses
the shared bootstrap action to stage the standalone Dot revision named by the
caller's cutover lock, transports the payload into the sandbox, and validates
and installs it before the caller command. No Termux consumer carries a second
Dot revision or lock parser. A later provider run receives the same staged
origin as an exact `file://` URL, preserving Shdeps' origin-identity contract.
The named setup composes the `cron`, `fd`, `ripgrep`, `hostname`, and `python`
profiles on both conventional platforms and Termux. The portable base-dotfiles
suites exercise the system commands directly and use Python for their bounded
timeout supervisor.
The default conventional bootstrap and the initial Termux bootstrap set Dot's
invocation-scoped provider override after those profiles are installed. Dot
still validates the committed config and converges repositories, overlays, and
extensions without installing the client's complete workstation policy. The
override is not persisted, so a later ordinary `dot init` or `dot update`
honors the configured provider normally. Setting `dotfiles-provider: true`
omits that override on conventional platforms, runs the complete configured
provider, and retains the full-provider doctor smoke check. On conventional
platforms other than Alpine, the workflow's existing pinned Mise step supplies
the runtime and the bootstrap action installs the client's committed Mise lock;
this avoids a second Mise pin. In the lightweight default mode, the action also
omits the full-provider doctor smoke step and leaves the caller's normal test
command as the required verification surface.

When `shellcheck-inventory-path` is nonempty, the workflow installs ShellCheck
once on Ubuntu and invokes the pinned
[`shellcheck-inventory`](#shellcheck-inventory-action) action. The lint leaf is
part of the existing `Required` aggregate, so callers keep the same branch
protection context while gaining consistent static coverage. ShellCheck does
not run redundantly in the platform or Termux matrices. The immutable
prerequisite-action revision pins checksum-verified ShellCheck 0.11.0, so all
callers share the same reviewed CI baseline.

The `checkrun` setup mode requires the caller to commit both
`.github/mise/checkrun-ci.toml` and `.github/mise/mise.lock`. The setup uses
Mise's strict locked mode, so a missing lock or unresolved platform asset fails
before the caller's tests run. Checkrun's suite separately rejects structural
manifest/lock drift. The workflow bootstrap checks the pinned native Rustup
executable before installing the minimal toolchain and `rustfmt`.

### Secrets

| Secret                | Contract                                                                    |
| --------------------- | --------------------------------------------------------------------------- |
| `DEPENDENCY_GH_TOKEN` | Optional token exposed to caller commands as `GH_TOKEN`; `GITHUB_TOKEN` is it or else the read-only workflow token. |

## `bash32-ci.yml`

`bash32-ci.yml` runs a single macOS job under Apple's stock `/bin/bash`. Use it
for installer or bootstrap scripts that intentionally support Bash 3.2. Do not
use it for normal shell test suites; those belong in `shell-ci.yml` so they run
across the shared platform matrix.

This workflow is intentionally separate from `shell-ci.yml`. GitHub displays
job-level skips from reusable workflows in every caller, so an optional Bash 3.2
job inside `shell-ci.yml` makes normal repos show irrelevant skipped macOS
checks. Separate opt-in keeps the UI and status surface aligned with what each
repo actually tests.

### Inputs

| Input                       | Default  | Contract                                                                                   |
| --------------------------- | -------- | ------------------------------------------------------------------------------------------ |
| `command`                   | required | Caller-owned command run after checkout with `/bin/bash -eo pipefail`.                     |
| `provision_modern_bash`     | `false`  | Installs Homebrew Bash 4+ after the optional stock-shell preflight and exports its path.    |
| `pre_provision_command`     | empty    | Optional caller command run under stock Bash before modern Bash provisioning.              |

### Secrets

| Secret                | Contract                                                                    |
| --------------------- | --------------------------------------------------------------------------- |
| `DEPENDENCY_GH_TOKEN` | Optional token exposed to caller commands as `GH_TOKEN`; `GITHUB_TOKEN` is it or else the read-only workflow token. |

### Bash 3.2 Contract

The workflow prints `/bin/bash --version` before evaluating `command`. Callers
should invoke their script with `/bin/bash` explicitly when the script is not
directly executable or when the test is meant to verify the script under the
stock shell regardless of its shebang.

Modern Bash provisioning is opt-in so ordinary Bash 3.2 consumers retain the
Intel runner and avoid unrelated Homebrew work. The provisioning lane runs on
Apple Silicon, where Homebrew supplies a prebuilt Bash and macOS still provides
the stock Bash 3.2 interpreter. Callers can use `pre_provision_command` to check
the stock-shell failure path before the modern candidate is installed. The final
`command` receives the validated candidate path in
`CHECKOUT_INSTALLER_TEST_MODERN_BASH`.

## `rust-ci.yml`

`rust-ci.yml` runs Rust tests across the shared platform matrix and a separate
Ubuntu quality gate.

### Inputs

| Input                         | Default                                                             | Contract                                                                                                            |
| ----------------------------- | ------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| `concurrency-scope`           | `default`                                                           | Stable identity for this call. Must differ between multiple Rust calls.                                             |
| `rust-toolchain`              | `stable`                                                            | Toolchain to install; see "Rust version" for `stable`.                                                                       |
| `msrv-toolchain`              | `""`                                                                | Optional minimum supported Rust toolchain. Empty disables the MSRV steps.                                           |
| `msrv-command`                | `cargo check --locked --all-targets --all-features`                 | Command run with the MSRV toolchain after all stable quality steps. Empty disables the check.                       |
| `matrix-set`                  | `auto`                                                              | Platform matrix policy. See [Matrix Sets](#matrix-sets).                                                            |
| `macos-on-main`               | `always`                                                            | Whether a push to the default branch repeats macOS. See [macOS on the Default Branch](#macos-on-the-default-branch). |
| `working-directory`           | `.`                                                                 | Directory where command hooks run.                                                                                  |
| `setup-command`               | `""`                                                                | Optional caller-owned setup command run before tests and quality commands.                                          |
| `profiles`                    | `""`                                                                | Comma-separated `shell-ci-prereqs` profiles installed before tests on conventional platform jobs. Not used by Termux. |
| `termux-profiles`             | `runtime`                                                           | Termux prerequisite profiles. Independent of `profiles`; there is no fallback between them.                          |
| `test-command`                | `cargo test --locked`                                               | Caller-owned test command run on every selected platform.                                                           |
| `test-shards`                 | `""`                                                                | Optional JSON list of parallel jobs that replace `test-command` on the platforms they name, by default all. See [Test Shards](#test-shards). |
| `fmt-command`                 | `cargo fmt --check`                                                 | Ubuntu quality formatting command. Empty disables the step.                                                         |
| `clippy-command`              | `cargo clippy --locked --all-targets --all-features -- -D warnings` | Ubuntu quality lint command. Empty disables the step.                                                               |
| `build-command`               | `cargo build --release --locked`                                    | Ubuntu quality build command. Empty disables the step.                                                              |
| `checkrun` | `false` | Also check the changed files with the [`checkrun`](#checkrun-action) action, in the Ubuntu quality job. |
| `doc-command`                 | `RUSTDOCFLAGS='-D missing-docs' cargo doc --locked --no-deps`       | Ubuntu quality docs command. Empty disables the step.                                                               |
| `audit-command`               | `cargo audit --file Cargo.lock`                                     | RustSec command run on every CI event. Empty disables the advisory job.                                             |
| `package-smoke-musl-target`   | `""`                                                                | Rust musl target to add before package smoke. Empty disables target preparation.                                               |
| `package-smoke-install-musl-tools` | `false`                                                        | Install the host musl linker before package smoke. Needed only for crates that link native code.                               |
| `package-smoke-setup-command` | `""`                                                                | Optional setup command run immediately before package smoke.                                                        |
| `package-smoke-command`       | `""`                                                                | Optional caller-owned command that builds and validates a representative release artifact. Empty disables the step. |
| `android-package-smoke-command` | required                                                          | Caller-owned command that cross-builds and validates the Android aarch64 release artifact.                           |
| `termux-command`              | required                                                            | Command run inside the official Termux app on an Android x86_64 emulator.                                            |
| `termux-host-command`         | `""`                                                                | Optional host command that cross-builds artifacts copied into the Termux sandbox.                                    |

### Locked Defaults

Rust defaults use `--locked` because CI should exercise the checked-in dependency
graph. Library repositories or unusual workspaces that intentionally do not
commit `Cargo.lock` must override the relevant commands.

The default docs command also denies missing public documentation. This policy
used to be repeated by callers, where it could drift independently from the
locked default. Repositories that publish an intentionally undocumented API can
override it explicitly.

The optional MSRV check is part of the existing Ubuntu quality job and runs
last because installing that toolchain changes the default compiler for later
steps. This ordering lets branch protection continue to require only
`rust / Required`; it does not add a separate check name to administer.

### Rust version

`stable` moves with every Rust release, and new lints can then fail the default
branch without a change in the repository. To prevent that, add
`ci/rust-toolchain.toml` with one exact release:

```toml
[toolchain]
channel = "1.101.0"
```

Every shared Rust job that is asked for `stable`, including the platform jobs,
the Termux host build, and `rust-release.yml`, then installs that release. Any
other value of `rust-toolchain` and `msrv-toolchain` is used as given. The file
may contain comments but no other settings; a job fails rather than fall back
to the newest release when it cannot use the file or gets another compiler. An
exact release is installed without Clippy and rustfmt: a job that calls the
`rust-toolchain` action itself and needs them must list them in `components`.
Cargo and Rustup do not look
in `ci`, so local builds are not affected. The file cannot stay in `.github`:
GitHub refuses Dependabot's pull requests for it there, so a job fails when it
finds one.

Let Dependabot raise the release with the `rust-toolchain` entry of
`examples/dependabot-rust.yml`. The pull request runs the ordinary checks with
the new compiler, and `dependabot-automerge.yml` lands it when they pass.

### RustSec advisory audit

Advisory data changes independently of source commits, and that moving security
signal is intentionally enforced on pull requests, pushes, schedules, and manual
runs. This prevents a lockfile with a known advisory from reaching the default
branch and also lets an unrelated pull request expose a newly published advisory
before merge. `cargo-audit` itself is installed at an immutable reviewed version
with `--locked`; only its advisory database refresh is a moving input. The result
is included in the `Required` aggregate whenever the audit is configured.

Pull requests and feature branches may restore the default branch's exact
immutable `cargo-audit` binary cache but never save misses. Only trusted
default-branch pushes, schedules, and manual runs produce the cache, and cache
service failures remain advisory. This avoids accumulating short-lived or
unusable ref-scoped copies; the audit still builds from pinned source when no
trusted cache is available.

### Package Smoke

#### musl prerequisites

Rust ships the musl libc, but a crate with a C dependency still needs a musl
linker. Both workflows expose that install as an opt-in rather than doing it
automatically, because repos whose crates are pure Rust link musl targets
without it and should not pay for an apt round trip.

- `rust-ci.yml`: set `package-smoke-musl-target` to the target the package
  smoke builds. The quality gate installs the host toolchain only, so this adds
  the target with rustup. Set `package-smoke-install-musl-tools: true` only
  when the crate links native code.
- `rust-release.yml`: set `install-musl-tools: true`. The release matrix already
  installs each row's target, so only the linker is missing, and the step is
  skipped on non-musl rows.

`package-smoke-command` is a generic execution point, not a shared packaging
implementation. Release archive names, binary names, metadata, checksums,
signing, install scripts, and smoke assertions belong in the caller repository.
When `package-smoke-musl-target` is set, the workflow exposes that same value
to the command as `RUST_TARGET`; callers should use the environment value
instead of repeating the target literal.

Use `package-smoke-setup-command` only for product-specific prerequisites such
as generated fixture data or signing tools. Rust-target installation and the
optional musl linker belong to the dedicated inputs above; repeating either in
the setup hook would create a second policy copy.

Use `android-package-smoke-command` to continuously validate the Android/Bionic
archive. The shared workflow installs `aarch64-linux-android`, configures the
runner-provided NDK, and exports `RUST_TARGET=aarch64-linux-android` plus
`ASSET_PLATFORM=android-aarch64`:

```yaml
with:
  android-package-smoke-command: |
    scripts/package-release.sh "$RUST_TARGET" "$ASSET_PLATFORM"
    scripts/smoke-release.sh "$ASSET_PLATFORM"
```

Use `termux-command` for an independent runtime proof in a real Android app
sandbox. Pair it with `termux-host-command` to build an x86_64 Android artifact
on the Ubuntu host; the shared workflow exports `RUST_TARGET=x86_64-linux-android`
and `ASSET_PLATFORM=android-x86_64`, then copies the resulting checkout files
into Termux. Keep the AArch64 package smoke enabled to validate the exact release
architecture.

## `termux-ci.yml`

`termux-ci.yml` is the stable public contract for a real Android/Termux runtime
check. It forwards typed inputs to the internal `_termux-ci.yml` worker, which
installs the checksum-pinned official Termux APK, copies the caller checkout to
`$HOME/project`, and runs the caller's command under Termux Bash with `errexit`,
`nounset`, and `pipefail` enabled. Callers do not depend on the emulator,
bootstrap, or sandbox-transport implementation. When the worker's emulator
script fails after boot, including through the caller command, it prints
Android's crash log buffer (`adb logcat -b crash -d`, bounded to about 30
seconds) in a collapsed group before the emulator shuts down, so a native
crash arrives with its signal, abort message, and backtrace. The buffer also
holds any system crashes since boot. The dump never changes the job's result,
and boot, SDK, or AVD failures and cancelled jobs get none.
The host failure trap captures diagnostics before token cleanup so successful
cleanup cannot hide the failed command's status; cleanup still runs when the
diagnostic command fails.

For `setup: dotfiles`, the worker reads the checked-out client's cutover lock on
the Ubuntu host, stages that exact standalone Dot engine, and installs it with
the Termux-provided Bash and Git before running caller code. The copied checkout
is never added to the trusted bootstrap `PATH`; its tracked client adapter is
used only after the standalone runtime has been installed and validated. The
install invocation skips provider convergence because the worker has already
installed the requested prerequisite profiles; it does not change the client's
committed provider configuration.

| Input               | Default  | Contract                                                              |
| ------------------- | -------- | --------------------------------------------------------------------- |
| `command`           | required | Bash command executed inside Termux.                                  |
| `cores`             | `2`      | Positive integer number of virtual CPU cores assigned to the Android emulator. |
| `dotfiles-shdeps-update-policy` | `config` | Dot policy override for `setup: dotfiles`; supports `config`, `pinned`, and `latest`. |
| `host-command`      | `""`     | Optional command that prepares checkout artifacts on the Ubuntu host. |
| `profiles`          | `runtime` | Termux profiles; `runtime` is lightweight, while `base` adds Git/curl. |
| `rust-toolchain`    | `""`     | Optional toolchain enabling the fixed x86_64 Android NDK host build.   |
| `setup`             | `none`   | Shell setup mode composed with the requested prerequisite profiles.   |
| `test-shards`       | `""`     | Optional JSON list of parallel emulator jobs that replace `command`. See [Test Shards](#test-shards). |
| `working-directory` | `.`      | Checkout-relative directory used by the host and Termux commands.     |
| `linux-runner`      | `""`     | JSON runner label string or label array for the runtime and required jobs; empty retains hosted defaults. |

### Secrets

| Secret                | Contract                                                                       |
| --------------------- | ------------------------------------------------------------------------------ |
| `DEPENDENCY_GH_TOKEN` | Optional token exposed to `host-command` and the sandbox `command` as `GH_TOKEN`; `GITHUB_TOKEN` is it or else the read-only workflow token. |

## `rust-release.yml`

`rust-release.yml` builds and publishes Rust binary release archives for the
standard platform set. Android aarch64 and x86_64 are available through the
explicit `android-aarch64` and `android-x86_64` opt-ins so existing callers
retain their current matrix.

### Release Platform Matrix

The workflow exposes both Rust target triples and public asset labels:

| `RUST_TARGET`                | `ASSET_PLATFORM`     |
| ---------------------------- | -------------------- |
| `x86_64-unknown-linux-musl`  | `linux-x86_64-musl`  |
| `aarch64-unknown-linux-musl` | `linux-aarch64-musl` |
| `aarch64-linux-android`      | `android-aarch64`    |
| `x86_64-linux-android`       | `android-x86_64`     |
| `x86_64-apple-darwin`        | `macos-x86_64`       |
| `aarch64-apple-darwin`       | `macos-aarch64`      |

Use `RUST_TARGET` for compiler/toolchain commands. Use `ASSET_PLATFORM` for
archive names and installer-facing metadata. Public asset names should not
inherit Rust target triples unless a caller deliberately chooses that contract.

### Inputs

| Input               | Default                                                       | Contract                                                                                                                           |
| ------------------- | ------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| `rust-toolchain`    | `stable`                                                      | Toolchain to install; see "Rust version" for `stable`.                                                                                      |
| `working-directory` | `.`                                                           | Directory where release commands run.                                                                                              |
| `setup-command`     | `""`                                                          | Optional setup command run before validation/package commands.                                                                     |
| `version-command`   | `cargo pkgid \| sed 's/.*@//'`                                | Prints a bare package version. Used with `tag-prefix` when `tag-command` is empty.                                                 |
| `tag-command`       | `""`                                                          | Optional command that prints the exact expected Git tag. When set, it overrides `version-command` and `tag-prefix` for validation. |
| `tag-prefix`        | `v`                                                           | Prefix prepended to `version-command` output when `tag-command` is empty.                                                          |
| `package-command`   | `scripts/package-release.sh "$RUST_TARGET" "$ASSET_PLATFORM"` | Caller-owned command that builds release assets for the current matrix row.                                                        |
| `smoke-command`     | `""`                                                          | Optional caller-owned command that validates the built archive for the current matrix row.                                         |
| `asset-glob`        | `dist/*.tar.gz dist/*.sha256`                                 | Space-separated shell globs uploaded to the GitHub release.                                                                        |
| `release-title`     | `""`                                                          | Draft release title. Empty uses the Git tag.                                                                                       |
| `generate-notes`    | `true`                                                        | Whether GitHub should generate release notes when creating the draft.                                                              |
| `prerelease`        | `false`                                                       | Whether to mark the release as a prerelease.                                                                                       |
| `publish`           | `true`                                                        | Whether to publish the draft release after all matrix builds upload assets.                                                        |
| `latest`            | `true`                                                        | Whether a published release should be marked latest.                                                                               |
| `install-musl-tools` | `false`                                                      | Install the musl linker toolchain before packaging Linux musl targets. Needed when a crate links C code.                            |
| `android-aarch64`   | `false`                                                       | Whether to build and publish the Android aarch64 artifact.                                                                          |
| `android-x86_64`    | `false`                                                       | Whether to build and publish the Android x86_64 artifact.                                                                           |

### Tag Validation

For normal semver Cargo projects, leave `tag-command` empty and use
`version-command` plus `tag-prefix`.

For projects whose release identity is not a Cargo package version, use
`tag-command`:

```yaml
with:
  tag-command: scripts/release-tag.sh
```

`tag-command` must print exactly one tag string matching `github.ref_name`.

### Caller-Owned Packaging

The release workflow deliberately does not inspect archive contents. It only
passes `RUST_TARGET` and `ASSET_PLATFORM`, runs caller commands, resolves
`asset-glob` once, attests and uploads that exact asset set, and publishes the
release. Release scripts live in the product repository so changes to installer
or archive contracts review with the product code.

Selected asset paths must use slash-separated components containing only
letters, digits, dots, underscores, plus signs, and hyphens. This matches the
shared release naming convention and keeps GitHub's attestation glob/list
parser from reinterpreting a literal upload path.

Attestation is mandatory for every enabled matrix leg and uses GitHub's
short-lived OIDC identity; callers provide no signing secret or manual release
step. Because a reusable workflow cannot elevate caller permissions, its job
must grant the shared release workflow everything it needs:

```yaml
permissions:
  contents: write
  id-token: write
  attestations: write
```

Packaging and smoke validation run before asset selection and attestation, and
upload runs after them. The selector emits absolute paths, so repository-relative
and absolute `working-directory` values resolve consistently. Upload retries
compare GitHub's recorded SHA-256 digest with the selected local file before
preserving an existing remote asset. If any build or attestation fails,
publication does not run and the release remains a draft. With the existing
non-fail-fast matrix, successful legs may already have uploaded their attested
assets; a workflow retry reconciles that partial draft instead of promising
transactional rollback.

Release script logic does not have to be rewritten in every consumer.
`release-scripts/` in this repo holds the shared implementation of release identity, packaging, and
smoke validation; consumers vendor it into `scripts/` and declare only the
per-project payload in `scripts/release.conf`. See
[`release-scripts/README.md`](../release-scripts/README.md).

Consumers without a product-specific installer may opt into the standard
self-contained `install.sh` generated by `release-installer/` from the same
release policy. The generated file downloads and verifies published archives;
it does not fetch provider code at runtime. See
[`release-installer/README.md`](../release-installer/README.md).

Consumers that vendor those scripts should add the drift gate to their normal
CI so a divergent copy fails on pull requests rather than at release time:

```yaml
- uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
  # Name checkout's throwaway initial branch so Git skips its hint.
  env:
    GIT_CONFIG_COUNT: "1"
    GIT_CONFIG_KEY_0: init.defaultBranch
    GIT_CONFIG_VALUE_0: main
  with:
    persist-credentials: false
- uses: cgraf78/actions/.github/actions/verify-consumer-sync@FULL_COMMIT_SHA
```

### Verifying Published Attestations

The artifact's source repository and its signing workflow have separate
identities. For releases built by this reusable workflow, the source is the
consumer repository and the signer is
`cgraf78/actions/.github/workflows/rust-release.yml`.

After downloading an archive, replace the placeholders below with its source
repository and the full commit SHAs reviewed for that release:

```sh
gh attestation verify ./release-archive.tar.gz \
  --repo OWNER/REPO \
  --source-digest SOURCE_COMMIT_SHA \
  --signer-workflow cgraf78/actions/.github/workflows/rust-release.yml \
  --signer-digest ACTIONS_COMMIT_SHA
```

`SOURCE_COMMIT_SHA` is the consumer commit targeted by the release tag.
`ACTIONS_COMMIT_SHA` is the full SHA in the release workflow's
`uses: cgraf78/actions/.github/workflows/rust-release.yml@...` at that consumer
commit; consumers using the sync contract also record it in
`.github/cgraf78-actions.lock`. Use the release's pin, which can differ from
the consumer's current `main`.

`--repo` selects the source repository and attestation lookup. Without an
explicit signer, GitHub CLI also expects the signing workflow to belong to
that repository, so it rejects a certificate issued to this shared workflow.
The two digest flags additionally constrain the source and signer revisions.
Repeat verification for every archive being distributed, alongside its
published SHA-256 checksum.

GitHub CLI 2.102.0 can report this signer mismatch only as
`Error: verifying with issuer "sigstore.dev"`. When that happens, check the
expected signer workflow and its release-time pin first. The issuer message
alone does not identify a corrupt trust cache or an invalid published artifact.
If verification still fails with the expected source and signer, investigate
that failure with the same identity constraints in place.

The [generated release installer](../release-installer/README.md#user-interface)
already supplies `--signer-repo cgraf78/actions` for its online verification.
The command above provides the narrower workflow and commit constraints for
manual release verification.
