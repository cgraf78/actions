# Consumer CI synchronization

GitHub Actions requires `uses:` references to contain literal refs. It does not
allow a repository variable, environment variable, or expression to supply the
commit after `@`, and YAML anchors cannot be shared between workflow files.
Without an additional contract, a repository that calls several workflows and
actions therefore accumulates several independently editable SHA literals.

Each `cgraf78` consumer keeps one authoritative value in:

```text
.github/cgraf78-actions.lock
```

The literal refs in workflow YAML are generated copies of that value. They are
committed because GitHub must resolve reusable workflows before any job can run;
they are not separate version choices.

## Updating a consumer

Check out `cgraf78/actions` at the reviewed commit the consumer should use. The
checkout must be clean so its commit describes the exact scripts being copied.
Then run:

```bash
consumer-ci/sync.sh ~/git/hive-memory
```

The command writes the lock, rewrites every tracked `cgraf78/actions` use in a
GitHub workflow or composite action (including actions outside `.github/`), and
refreshes vendored release scripts when the consumer has
`scripts/release.conf`. When that policy sets
`RELEASE_STANDALONE_INSTALLER=true`, it also regenerates the self-contained
top-level `install.sh`. A tracked `capability-harness.conf` in `test/lib` or
`.local/lib/dotfiles/tests/capability-harness` refreshes the shared test helpers
in that directory. See
[`../capability-harness/README.md`](../capability-harness/README.md). Every
vendored family goes through `consumer-ci/vendor-scripts.sh`, which owns the
copy, mode, and managed-manifest contract. Independently, a tracked
`scripts/checkout-installer.conf` regenerates the checkout bootstrap described
in [`../checkout-installer/README.md`](../checkout-installer/README.md). Both
installer types use the same Actions lock; source-only repositories do not need
a release or release asset. Because both generated installer policies own
top-level `install.sh`, `RELEASE_STANDALONE_INSTALLER=true` and
`CHECKOUT_INSTALLER_ENABLED=true` are mutually exclusive. The synchronizer
rejects that conflict before changing consumer files. Commit all derived
changes together.

A worktree-local lock serializes sync invocations. The command prepares
workflows, installers, scripts, and manifests before replacing live files.
It publishes the new pin last and reverses earlier replacements if publication
fails. If a restore fails, its diagnostic names the saved original files.

A tracked Shdeps tmux or WezTerm hook receives the build lock used by its
shared CI profile. The verifier compares that generated copy byte for byte
against the pinned Actions checkout. In the same way, a tracked
`clean-env.conf` in `test/lib` or `tests/lib` receives the start file of the
tests, see [`../test-start/README.md`](../test-start/README.md).

The `verify-consumer-sync` action checks the inverse contract in CI: its own ref
and every other `cgraf78/actions` ref must agree with the lock. A tracked
`scripts/release.conf` automatically includes the vendored scripts in that same
contract; the sync command creates the paired managed manifest, and CI rejects
deletion of only one marker. A tracked `capability-harness.conf` gets the same
paired-marker and byte-for-byte treatment in both supported harness directories.
An opted-in generated installer is rendered again
from the locked provider and compared byte-for-byte, including its regular-file,
executable, and tracked-file contract. A tracked checkout-installer config gets
the same render-and-compare treatment, including its repository-owned delegate.
Repositories with no vendored family or installer policy get only the universal
version-lock check.
Run the verifier in a dedicated job named `cgraf78/actions sync`, and require
that check on the consumer's protected default branch. Keeping one stable name
across repositories makes the protection rule recognizable, while keeping the
job separate from product CI makes its narrow ownership clear: it checks only
that generated references still match the reviewed lock. The job must check out
the consumer before invoking the action:

```yaml
jobs:
  actions-sync:
    name: cgraf78/actions sync
    runs-on: ubuntu-24.04
    permissions:
      contents: read
    steps:
      # GitHub cannot read the lock before resolving `uses:`, so this action
      # proves every cgraf78/actions literal still matches the reviewed lock.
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

Dependabot cannot update the custom lock or vendored files, so the consumer
Dependabot examples ignore `cgraf78/actions`. If a consumer does not, an
ordinary Dependabot SHA bump fails with the synchronization command until a
maintainer regenerates the consumer. This is deliberate fail-closed behavior.

The actions repository also uses this command on itself. A commit cannot
contain its own hash, so use this copy-paste sequence:

```bash
# Commit the reviewed implementation first.
consumer-ci/sync.sh --self
git add .github/cgraf78-actions.lock .github/workflows
git commit  # Use the repository Summary/Testing commit template.

# After pushing the PR branch, retain the implementation before squash.
consumer-ci/retain-self-pin.sh
consumer-ci/verify-self-pin.sh
```

The retention command creates the lightweight tag
`self-pin/<implementation-sha>` without force. It is
idempotent when the exact tag exists, refuses to move a conflicting tag, and
reconciles an ambiguous push before reporting failure. The repository tag
ruleset for `self-pin/**` must allow creation while blocking
updates and deletion; local tooling cannot make an administrator-owned remote
ref immutable by itself.

Provider CI fetches that exact tag and requires it to resolve to the lock. Raw
SHA fetchability is deliberately insufficient because pull-request refs and
orphaned objects can disappear after a squash. If verification reports a
missing retention tag, restore network access if necessary and run:

```bash
consumer-ci/retain-self-pin.sh
consumer-ci/verify-self-pin.sh
```

Consumer repositories do not have this cycle and pin the final reviewed
commit directly.

Provider CI compares `.github/actions/` and the shared transport in
`capability-harness/github-release.sh` at HEAD with the locked commit and
requires the immutable retention tag. If either changes without
the pin follow-up, the quality job prints the `consumer-ci/sync.sh --self`
remediation. If the implementation is correct but not retained, it prints the
`consumer-ci/retain-self-pin.sh` remediation. The existing consumer verifier
independently rejects a lock or literal reference that drifts from the
generated set.
