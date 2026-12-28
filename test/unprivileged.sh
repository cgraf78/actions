# shellcheck shell=sh
# First command of every suite, after its `set`: start it once more without a way to become root.
#
#   . "$(dirname -- "$0")/unprivileged.sh" || exit 1
#
# These suites run setup code that installs packages and links into system
# folders. A command that a suite forgot to replace, or that the code calls by
# its path, would do that for real wherever `sudo` asks for no password. With
# `setpriv --no-new-privs`, `sudo` and other setuid programs cannot gain rights.
#
# Linux only. Where setpriv is missing or refused, a suite starts without this,
# and unprivileged-test says so. For someone who is root already, as in a
# container, nothing changes: there, only the stand-ins of a suite protect the
# system.

# In zsh, $0 is this file, which would start and pass instead of the suite.
case $0 in
  */unprivileged.sh)
    printf 'unprivileged.sh: start this suite by its path, or with sh or bash\n' >&2
    exit 2
    ;;
esac

# The process ID stays the same through `exec`, so a mark that is inherited from
# another process never counts.
if [ "${ACTIONS_TEST_UNPRIVILEGED:-}" != "$$" ] && [ "$(id -u)" != 0 ] &&
  setpriv --no-new-privs env >/dev/null 2>&1; then
  ACTIONS_TEST_UNPRIVILEGED=$$
  export ACTIONS_TEST_UNPRIVILEGED
  case $- in
    *x*) set -- -x "$0" "$@" ;;
    *) set -- "$0" "$@" ;;
  esac
  # shellcheck disable=SC3028 # unset outside Bash, which then means /bin/sh
  exec setpriv --no-new-privs "${BASH:-/bin/sh}" "$@"
fi
unset ACTIONS_TEST_UNPRIVILEGED
