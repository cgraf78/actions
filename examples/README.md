# Consumer examples

These are drafting templates for the public `cgraf78/actions` interfaces. They
use only synthetic names and least-privilege permissions. `FULL_COMMIT_SHA` is
intentional: do not choose several refs by hand.

## Mise lock refresh

Copy `examples/mise-lock-refresh.yml` to
`.github/workflows/update-mise-lock.yml`, then set the project name and the
repository-relative config and lock paths. The example expects a
`MISE_REFRESH_DEPLOY_KEY` Actions secret containing a write deploy key scoped
only to the consumer repository. The caller owns the weekly schedule; the
shared workflow owns lock resolution, the update PR, and protected auto-merge.

## Dependabot auto-merge

Copy `examples/dependabot-automerge.yml` to
`.github/workflows/dependabot-automerge.yml`. Allow squash merges and require
the ordinary test checks on the default branch. The caller listens for
`Tests` completion, and the shared workflow requests a protected squash merge
of the exact Dependabot head that passed. It checks GitHub metadata without
checking out or running the proposed dependency code. A refused merge is a
warning or notice, not a failure. With strict branch protection, comment
`@dependabot rebase` on an update left behind by another merge. See
[`docs/workflow-api.md`](../docs/workflow-api.md#dependabot-automergeyml).

## Shell repository

Copy the following files into a shell-tool repository and adapt the test path
and prerequisite profiles:

```text
examples/shell-ci.yml             -> .github/workflows/test.yml
examples/retry-infrastructure.yml -> .github/workflows/retry-infrastructure.yml
examples/dependabot.yml            -> .github/dependabot.yml
examples/shellcheck-files.txt      -> .github/shellcheck-files.txt
```

The inventory format requires a literal tab, as shown in the template. Add
every discovered shell program or explicit fixture before enabling the shared
ShellCheck gate.

## Rust binary repository

Copy and adapt:

```text
examples/rust-ci.yml               -> .github/workflows/test.yml
examples/rust-release.yml          -> .github/workflows/release.yml
examples/dependabot-automerge.yml  -> .github/workflows/dependabot-automerge.yml
examples/retry-infrastructure.yml  -> .github/workflows/retry-infrastructure.yml
examples/dependabot-rust.yml        -> .github/dependabot.yml
examples/rust-toolchain.toml        -> .github/rust-toolchain.toml
examples/release.conf               -> scripts/release.conf
```

Replace `example-tool` with the Cargo binary name. The example opts into the
standard generated top-level installer; remove
`RELEASE_STANDALONE_INSTALLER=true` if the product already owns a specialized
installer. The CI example explicitly
shows both mandatory Android contracts: an aarch64 package smoke and an x86_64
host cross-build executed under Termux. The release config contains only
consumer-specific payload policy; the synchronization command vendors the
shared implementations.

## Pin and verify

After adapting either template, check out `cgraf78/actions` at a reviewed green
commit and run:

```sh
consumer-ci/sync.sh /path/to/consumer
```

That command writes `.github/cgraf78-actions.lock`, replaces every
`FULL_COMMIT_SHA`, vendors release scripts when `scripts/release.conf` exists,
and generates the opted-in top-level installer. Commit all generated changes
together. The dedicated
`cgraf78/actions sync` job then verifies the inverse contract in CI.

The infrastructure retry controller is optional. Keep its `workflows: [Tests]`
entry aligned with the primary workflow's displayed name, and do not make the
controller a required check. It retries only the provider's narrow allowlist of
pre-application infrastructure failures once.

The local `test/examples-test` suite (not run in CI) runs `actionlint` over
every example workflow, asserts the security-sensitive permissions and required
inputs, stages both templates as real Git consumers, and runs the production
synchronizer and verifier. This keeps the examples coupled to the actual
adoption path rather than to a parallel documentation-only parser.
