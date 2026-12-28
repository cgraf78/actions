# Start file of tests

A test that inherits the environment of whoever runs it can print that person's
credentials, write into their home, close their tmux sessions and, where `sudo`
asks for no password, change their machine. `clean-env.sh` starts a test without
all of this. It is the single source; repositories vendor it, so that their
tests also run without this repository.

## What a test gets

- Only the variables that the file lists, and those in the repository's
  `clean-env.conf`.
- `HOME=/dev/null/home`, below which nothing can exist. A test that needs a home
  creates an empty one and sets `HOME`. The home of the caller is in
  `TEST_HOST_HOME`, only to look for an installed tool.
- No default tmux or Herdr server, browser or session bus.
- On Linux, `setpriv --no-new-privs`: `sudo` and other setuid programs gain no
  rights. Where setpriv is missing or refused, the test starts without this.
  Nothing changes for a test that root starts, as in a container.

A test that starts another one can give it a home below `TMPDIR` and servers of
its own.

It cannot help where a program does not ask the environment. OpenSSH takes the
home from the account, so a test that starts it passes `-F` and files of its own.
A test that builds an environment for a child has to keep these values in it.
Git also reads `safe.directory` from the home. In a container job a test that
reads the checkout with Git trusts it by itself, for example with
`GIT_CONFIG_COUNT`.

## Use

```bash
# First command of a Bash suite in test/
. "$(dirname "$0")/lib/clean-env.sh" || exit 1
```

Start any other test, such as a Python one, by
`test/lib/clean-env.sh --run PROGRAM [ARG...]`. For cargo tests, make the file
the runner in `.cargo/config.toml`. It cleans test binaries and leaves
`cargo run` alone:

```toml
[target.'cfg(unix)']
runner = "test/lib/clean-env.sh"
```

## Adopting

Track `clean-env.conf` in `test/lib/` or `tests/lib/`, then run
`consumer-ci/sync.sh <checkout>` from the reviewed actions checkout. It copies
`clean-env.sh` beside it, and `verify-consumer-sync` refuses a changed copy. The
file has one entry in a line, and `#` starts a comment:

```text
EXAMPLE_TEST_FAST     # a switch that the tests get
EXAMPLE_TEST_*        # any other variable of this kind stops the test
```

The second form makes a switch loud that someone sets and nobody listed. What one
test exports with this prefix, another one that it starts gets. Choose a prefix
that only the tests use, not one of the program itself. Names that look like a
credential are refused.

`verify-consumer-sync` also demands the line above as the first command of every
`*-test` file below the folder. It does not look at tests that start in another
way, such as Python ones or those of cargo. A test that copies suites elsewhere has to copy
`lib/` with them.

Before and after adopting it, compare how many checks each suite passes. A tool
that was found through the caller's home can be missing now, and a test that
skips without it stays green.
