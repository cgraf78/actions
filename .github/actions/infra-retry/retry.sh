#!/usr/bin/env bash

set -euo pipefail

# shellcheck source=.github/actions/shared/infra-stall-markers.sh
source "${BASH_SOURCE[0]%/*}/../shared/infra-stall-markers.sh"

notice() {
  printf 'infra-retry: %s\n' "$*"
}

cleanup() {
  if [[ -n "${retry_tmp:-}" ]]; then
    rm -rf "$retry_tmp"
  fi
}

read_job_log() {
  local endpoint=$1 log=$2 error="${2}.error"

  if gh api "$endpoint" >"$log" 2>"$error"; then
    return 0
  fi

  # Newer gh releases protect terminals by refusing responses with control
  # bytes, even when stdout is a private file. Retry only that exact refusal:
  # older gh versions never see their unsupported flag, and every other API
  # error remains unclassified. The raw log is parsed in place and never
  # rendered, so escape bytes stay inert and can only make matching fail closed.
  grep -Fqx \
    'the response contains terminal escape sequences; pass --allow-escape-sequences to output it anyway' \
    "$error" || return 1
  gh api --allow-escape-sequences "$endpoint" >"$log" 2>"$error"
}

is_derived_aggregate() {
  local name=$1

  # Derived aggregates fail exactly when a job they depend on fails, and
  # carry no failure evidence of their own: `Required` gates on the leaf
  # jobs, and `dotfiles`' `installed-profiles.yml` `Result` job
  # (`if: always()` over the composition legs, also reached by
  # `dotfiles-dev` and `dotfiles-nvim` through that workflow) reports a
  # failed leg. Counting either as a leaf leaves every run with an
  # aggregate red, because the aggregate can never be classified from its
  # own log. A real leaf job that merely ends in one of these words is
  # still ignored here: if it fails alongside a leaf, that leaf is
  # classified on its own; if it fails alone, the run stays red for a
  # human to inspect rather than gaining a retry on no evidence.
  [[ "$name" == Required || "$name" == *' / Required' ||
    "$name" == Result || "$name" == *' / Result' ]]
}

is_retryable_docker_pull() {
  local log=$1

  # The runner logs retryable pull attempts as warnings even when setup recovers.
  # The images are public, so Docker Hub refusing the anonymous login is an
  # outage or a limit on its side.
  grep -Eq '##\[error\]Docker pull failed with exit code [0-9]+\.?$' "$log" &&
    grep -Eiq \
      'context deadline exceeded|TLS handshake timeout|i/o timeout|connection reset by peer|unexpected EOF|toomanyrequests|429 Too Many Requests|502 Bad Gateway|503 Service Unavailable|request canceled while waiting for connection|failed to fetch oauth token: unexpected status from POST request to https://auth\.docker\.io/token: 403 Forbidden' \
      "$log"
}

is_retryable_shellcheck_download() {
  local log=$1 final_curl final_exit

  # Curl prints every failed retry, including attempts that later recover.
  # Require its final diagnostic and the action's final exit to agree on the
  # same transient failure. This leaves recovered downloads, permanent HTTP
  # errors, checksum failures, and real lint findings red.
  grep -Fq '/.github/actions/shell-ci-prereqs@' "$log" || return 1
  grep -Fq 'profiles: base,shellcheck' "$log" || return 1
  grep -Fq 'setup: none' "$log" || return 1
  ! grep -Fq '=== repository ShellCheck inventory ===' "$log" || return 1

  final_curl=$(grep -E 'curl: \((22|28|56)\)' "$log" | tail -n 1) || return 1
  final_exit=$(grep -E 'Process completed with exit code (22|28|56)\.' "$log" |
    tail -n 1) || return 1

  case "$final_exit" in
    *'exit code 22.'*)
      case "$final_curl" in
        *'curl: (22) The requested URL returned error: 429' | \
          *'curl: (22) The requested URL returned error: 5'??) return 0 ;;
      esac
      ;;
    *'exit code 56.'*)
      case "$final_curl" in
        *'curl: (56) Connection died, tried '*' times before giving up')
          return 0
          ;;
      esac
      ;;
    *'exit code 28.'*)
      # Curl uses 28 for both connect and low-speed timeouts. The surrounding
      # action/profile signature above proves this was the pinned ShellCheck
      # transport, so retrying cannot mask a caller's arbitrary curl failure.
      [[ "$final_curl" == *'curl: (28) '* ]] && return 0
      ;;
  esac
  return 1
}

is_retryable_apt_mirror_failure() {
  local log=$1 final_apt final_fetch final_exit

  # A mirror answering an `apt-get` index or package fetch with a 5xx
  # error page makes `retry_pkg` exit 100 instead of stalling to the 124
  # deadline. On pins predating the library's update-100 stall token,
  # and for installs (whose exit 100 is semantically ambiguous, so the
  # library prints no token for them), this classifier recovers the
  # same outage from the log. Like the ShellCheck classifier, require
  # the prereq action boundary, the shared library's own
  # exhausted-retries diagnostic for an apt command, and a final exit
  # of 100 that agrees with it. The 5xx status must sit on the last
  # `Failed to fetch` line: attempts log in order, so an early transient
  # 525 superseded by a permanent 404 on a later attempt, or a stray 5xx
  # token from another step, must not retry. A permanent fetch failure
  # (404), a held-broken-package install (no fetch failure), and any
  # other exit keep the job red.
  grep -Eq \
    '/\.github/actions/(shell-ci-prereqs|rust-ci-prereqs|musl-build-prereqs)(@|$)' \
    "$log" || return 1
  final_apt=$(grep -E \
    'package command failed after [0-9]+ attempts \(exit 100\): .*apt-get.*( update$| install )' \
    "$log" | tail -n 1) || return 1
  [[ -n "$final_apt" ]] || return 1
  final_fetch=$(grep -F 'Failed to fetch' "$log" | tail -n 1) || return 1
  if ! grep -Eq ' 5[0-9][0-9]( |$)' <<<"$final_fetch"; then
    return 1
  fi
  final_exit=$(grep -E 'Process completed with exit code 100\.' "$log" |
    tail -n 1) || return 1
  [[ -n "$final_exit" ]]
}

is_retryable_termux_apt_network_failure() {
  local log=$1 final_fetch final_exit

  # The Termux worker gives apt two transport retries per supervised
  # attempt and prints a stall marker only on the supervisor's 124
  # deadline. When the emulator loses its network outright, apt fails
  # fast instead: a package fetch exhausts its retries and the install
  # exits 100, or `apt-get update` only warns and the install then
  # cannot locate any package. Exit 100 alone is ambiguous (dependency
  # and conflict errors share it), so mirror the apt mirror classifier:
  # require the runner's `Uses:` line for the Termux reusable workflow
  # (a job-setup line, never echoed step prose), a network-level
  # transport error on the LAST `Failed to fetch` line, apt's own
  # fetch-related error as the LAST `E:` line, and a final step exit of
  # 100. An HTTP status on the last fetch (the mirror answered), a
  # transient `update` error superseded by a later install's 404, and
  # a dependency error with no fetch failure all stay red. The `E:`
  # check ties the exit to apt: the caller command runs in the same
  # step, so a warning-only `update` failure followed by a caller's own
  # exit 100 must not retry. Within one install apt lists its final
  # fetch errors in package order, not failure order, so a mid-transfer
  # read error counts as transport too. The emulator action reports
  # the step's exit as `The process '...' failed`, a plain step as
  # `Process completed`; accept either, last one wins.
  grep -Eq 'Uses: [^ ]+/\.github/workflows/_termux-ci\.yml@' "$log" ||
    return 1
  final_fetch=$(grep -F 'Failed to fetch' "$log" | tail -n 1) || return 1
  grep -Eiq \
    'cannot initiate the connection|network is unreachable|something wicked happened resolving|temporary failure resolving|could not resolve|connection timed out|error reading from server' <<<"$final_fetch" ||
    return 1
  grep -E '(^| )E: ' "$log" | tail -n 1 | grep -E \
    'E: (Failed to fetch|Unable to fetch some archives|Unable to locate package)' >/dev/null ||
    return 1
  final_exit=$(grep -E \
    "##\\[error\\](The process '[^']+' failed with exit code|Process completed with exit code) [0-9]+" \
    "$log" | tail -n 1) || return 1
  [[ "$final_exit" =~ exit\ code\ 100\.?$ ]]
}

is_retryable_release_metadata_failure() {
  local log=$1

  # `dot update` fails when Shdeps cannot read a dependency's releases from
  # GitHub. Shdeps ends that row with `(curl exit N)` when no HTTP reply
  # arrived and with `HTTP N` when GitHub answered, so only the first kind can
  # be a lost connection. The exits accepted here are: host not resolved, no
  # connection, timeout, failed TLS handshake, and connection lost. A proxy
  # setting (5) or an untrusted certificate (60) stays red, and so does a row
  # without a cause, which older Shdeps versions print.
  #
  # The update goes on after a failed row, so the row alone does not say why
  # the job failed. Require all of the following:
  # - every failed row and every failed stage of every update in the log is
  #   this failure, so that a real failure beside it keeps the job red;
  # - the job's only error is exit 1 and directly follows an update that ended
  #   with errors. Output of a caller that went on after the update, such as
  #   its own failing tests, breaks that link. The messages of a resumed
  #   `dot init` and the Termux worker's crash-log dump do not.
  awk '
    { sub(/^[0-9T:.-]+Z /, "") }

    /^##\[error\]/ {
      if (!after_update) other = 1
      update_failed_job = after_update &&
        /(failed|completed) with exit code 1\.?$/
      next
    }
    /^Done with errors in / { after_update = 1; next }
    after_update && /^##\[group\]Android crash log / { in_crash_log = 1 }
    in_crash_log { if (/^##\[endgroup\]/) in_crash_log = 0; next }
    /^dot init: / || /^$/ { next }
    { after_update = 0 }

    /^\[[0-9]+\/[0-9]+\] [^ ]+ +failed / && ($2 != "Tools" || $4 !~ /^[0-9]+$/) { other = 1 }
    /^  failed   GitHub: [0-9]+ failed/ { next }
    /^  failed   [^ ]+ +release metadata fetch failed: [A-Za-z ]+ \(curl exit (6|7|28|35|52|56)\)$/ {
      lost_connection = 1
      next
    }
    /^  failed   / { other = 1 }

    END { exit !(lost_connection && update_failed_job && !other) }
  ' "$log"
}

is_retryable_github_connection_failure() {
  local log=$1

  # A step can also die directly on a lost connection to GitHub: a download, a
  # clone, or the lookup of the newest Dot release. The message names the host
  # and says that no HTTP reply arrived, so GitHub did not refuse anything.
  #
  # Callers test such failures too, and a message alone does not say why the
  # job failed. Require that it is the last output before the job's final
  # error, and that the error carries the exit code this failure leads to: a
  # test that prints the message and then fails for its own reason exits with
  # another code. Only lines that report the same failure once more may stand
  # between them: the downloader's own, the shell trace of a test runner with
  # the same code, and the Termux worker's crash-log dump. A test summary with
  # failures keeps the job red wherever it stands, because clean-up code may
  # lose its connection after it. An HTTP status stays red, and so does a
  # certificate error.
  #
  # The one exception is github-release.sh: it waits for minutes while GitHub
  # refuses or fails a download, and names its exit status when that was not
  # enough. The same position and exit code rules hold for that line, and a
  # caller may add which download it was before it exits 1.
  awk '
    # The exit code in the last pair of parentheses or at the end of the line.
    function exit_code(line) {
      sub(/^.*exit (code )?/, "", line)
      return line + 0
    }
    BEGIN {
      host = "([a-z0-9-]+[.])*github(usercontent)?[.]com"
      lost = "(Could not resolve host: " host "([^a-z0-9.-]|$)|Failed to connect to " host "(:| port )[0-9]+[: ])"
      git = "fatal: unable to access .https://" host "/[^ ]*: " lost
    }
    { sub(/^[0-9T:.-]+Z /, "") }

    # Test runners count their failures in many layouts, often in color.
    / failed|FAILED|Failed: / {
      plain = $0
      gsub(/\033\[[0-9;]*m/, "", plain)
      if (plain ~ /(^|[^0-9])[1-9][0-9]* failed/ || plain ~ /^Failed: / || plain ~ /^(test result: )?FAILED/)
        other = 1
    }
    # `want` is the exit code of the failure just reported, or 0 for none.
    # The checkout action marks each failed attempt of Git as an error.
    $0 ~ "^(##\\[error\\])?" git { want = 128; next }
    /^##\[error\]/ {
      if (want && /(failed|completed) with exit code [0-9]+\.?$/ && exit_code($0) == want) {
        lost_connection = 1
        want = 0
      } else other = 1
      next
    }
    $0 ~ "^curl: \\((6|7|28)\\) " lost {
      want = substr($0, 8) + 0
      next
    }
    /^could not resolve the latest Dot release (for|at) [^ ]+ \(curl exit (6|7|28|35|52|56), HTTP 000\)$/ {
      want = 1
      next
    }
    /^infra-wait: GitHub download of .+ used up its waits \(exit [0-9]+\)$/ {
      want = exit_code($0)
      waited = NR
      next
    }
    want && /^error: failed to download [^ ]+$/ { want = 1; next }
    waited && waited == NR - 1 && /^([^ ]+: )?could not (download|fetch) / { want = 1; next }
    want && /^[^ ]+: command failed \(exit [0-9]+\)$/ && exit_code($0) == want { next }
    /^##\[group\]Android crash log / { in_crash_log = 1 }
    in_crash_log { if (/^##\[endgroup\]/) in_crash_log = 0; next }
    /^$/ { next }
    { want = 0 }

    END { exit !(lost_connection && !other) }
  ' "$log"
}

is_retryable_runner_shutdown() {
  local log=$1

  # GitHub stops a hosted runner mid-job (host maintenance or preemption)
  # and the runner itself reports it as an error annotation, then cancels the
  # step. Nothing the repository did caused it. Match only the runner's
  # `##[error]` annotation: step scripts echoed into the log appear as plain
  # lines, so prose quoting this message cannot match.
  grep -Eq '##\[error\]The runner has received a shutdown signal\.' "$log"
}

# Whether GitHub knows neither the result nor the log of a failed job's last
# step. `log_error` holds the error of the request for the log.
lacks_job_result() {
  local jobs=$1 job_id=$2 log_error=$3

  # The log must not exist, as opposed to a request that failed.
  grep -Fq 'HTTP 404' "$log_error" || return 1
  jq -e --argjson job_id "$job_id" '
    .jobs[] | select(.id == $job_id) | (.steps // [])
    | ([.[] | select(.status == "in_progress" and .conclusion == null)] | length) == 1
      and all(.[]; .conclusion == null or .conclusion == "success" or .conclusion == "skipped")
  ' "$jobs" >/dev/null
}

# Call this only for a failed job whose log could not be read.
is_retryable_lost_runner() {
  local jobs=$1 job_id=$2 log=$3 later_jobs="${3}.jobs"

  # A runner that stops answering in the middle of a job reports no result and
  # uploads no log. GitHub ends the job as failed minutes later and leaves its
  # current step "in_progress" for good.
  lacks_job_result "$jobs" "$job_id" "$log.error" || return 1

  # The step list and the log of an ordinary failure can also arrive late, and
  # this controller starts as soon as the run ends. Ask again after a while.
  sleep 60
  if gh api "$jobs_endpoint" >"$later_jobs" &&
    ! read_job_log "repos/$TARGET_REPOSITORY/actions/jobs/$job_id/logs" "$log"; then
    lacks_job_result "$later_jobs" "$job_id" "$log.error"
  else
    return 1
  fi
}

# Sets `stall_marker` to the matched token so the caller can report it.
is_retryable_bounded_stall() {
  local log=$1 marker

  # Provider-owned wrappers print these tokens only when their supervisor
  # deadline or bounded retries expire. Classification therefore does not
  # depend on third-party package-manager or Android-emulator wording. Match
  # only the tokens, never step prose: the runner echoes each step's script
  # into the log, so any phrase written in a `run:` block appears in every
  # job that reached that step, whether or not the branch executed.
  for marker in "${INFRA_STALL_MARKERS[@]}"; do
    if grep -Fq -- "$marker" "$log"; then
      stall_marker=$marker
      return 0
    fi
  done
  return 1
}

is_retryable_step_timeout() {
  local log=$1 jobs=$2 job_id=$3 failed_step

  # Only the runner can report a step deadline. Use the job's structured
  # step results to establish which step failed: setup may succeed before a
  # test later times out, and composite logs may omit the setup display name.
  failed_step=$(jq -er --argjson job_id "$job_id" '
    .jobs[] | select(.id == $job_id)
    | [(.steps // [])[] | select(.conclusion != "success" and .conclusion != "skipped")]
    | select(length == 1 and .[0].conclusion == "failure")
    | .[0].name
    | select(. == "Install OS prerequisites" or . == "Install ShellCheck prerequisites" or
             . == "Bootstrap dotfiles dependencies")
  ' "$jobs") || return 1

  # Current runners name the timed-out step in the error. Match that name
  # to avoid picking up a reported timeout from a continue-on-error step.
  # Older runner messages without a name rely on the sole failed step above.
  grep -Eq \
    "##\[error\](The action has timed out\.|The action '$failed_step' has timed out after [0-9]+ minutes\.|.*exceeded the maximum execution time of [0-9]+ minutes\.?)$" \
    "$log"
}

# Succeeds unless the failed run is known to be the newest of its kind.
#
# The CI workflows cancel an older run when a newer one starts for the same
# pull request, or for the same event on the same branch, and a rerun counts as
# starting. Retrying a run whose branch has since moved on would therefore
# cancel the CI of the newest commit and spend runners on one nobody is waiting
# for. Read the workflow's run list, not the pull request: it needs no
# permission beyond the actions access that the rerun itself uses, and it
# covers pull requests from forks.
is_superseded() {
  local run newest event number branch workflow head_repository

  run=$(gh api "repos/$TARGET_REPOSITORY/actions/runs/$TARGET_RUN_ID" --jq \
    '[.event, .run_number, .workflow_id, .head_repository.id, .head_branch] | @tsv') ||
    return 0
  IFS=$'\t' read -r event number workflow head_repository branch <<<"$run"
  [[ "$event" =~ ^[a-z_]+$ && "$number" =~ ^[0-9]+$ && "$workflow" =~ ^[0-9]+$ &&
    "$head_repository" =~ ^[0-9]+$ && -n "$branch" ]] || return 0
  # Two forks can use the same branch name, so compare the head repository too.
  newest=$(gh api --method GET \
    "repos/$TARGET_REPOSITORY/actions/workflows/$workflow/runs" \
    -f "event=$event" -f "branch=$branch" -F per_page=100 --jq \
    "[.workflow_runs[] | select(.head_repository.id == $head_repository) | .run_number] | max") ||
    return 0
  [[ "$newest" =~ ^[0-9]+$ ]] || return 0
  ((newest > number))
}

validate_inputs() {
  [[ "$TARGET_REPOSITORY" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || {
    notice "invalid repository: $TARGET_REPOSITORY"
    return 2
  }
  [[ "$TARGET_RUN_ID" =~ ^[0-9]+$ ]] || {
    notice "invalid run ID: $TARGET_RUN_ID"
    return 2
  }
  [[ "$TARGET_RUN_ATTEMPT" =~ ^[0-9]+$ ]] || {
    notice "invalid run attempt: $TARGET_RUN_ATTEMPT"
    return 2
  }
}

main() {
  : "${GH_TOKEN:?GH_TOKEN is required}"
  : "${TARGET_CONCLUSION:?TARGET_CONCLUSION is required}"
  : "${TARGET_REPOSITORY:?TARGET_REPOSITORY is required}"
  : "${TARGET_RUN_ATTEMPT:?TARGET_RUN_ATTEMPT is required}"
  : "${TARGET_RUN_ID:?TARGET_RUN_ID is required}"

  validate_inputs

  if [[ "$TARGET_CONCLUSION" != failure ]]; then
    notice "conclusion $TARGET_CONCLUSION is not eligible"
    return 0
  fi
  if [[ "$TARGET_RUN_ATTEMPT" != 1 ]]; then
    notice "attempt $TARGET_RUN_ATTEMPT is not eligible; automatic retry is capped at one"
    return 0
  fi

  local jobs
  retry_tmp=$(mktemp -d)
  trap cleanup EXIT
  jobs="$retry_tmp/jobs.json"
  local jobs_endpoint="repos/$TARGET_REPOSITORY/actions/runs/$TARGET_RUN_ID/jobs?filter=latest&per_page=100"
  gh api "$jobs_endpoint" >"$jobs"

  local listed_jobs total_jobs
  listed_jobs=$(jq '.jobs | length' "$jobs")
  total_jobs=$(jq '.total_count // (.jobs | length)' "$jobs")
  if ((listed_jobs != total_jobs)); then
    notice "job list is incomplete ($listed_jobs of $total_jobs); leaving run failed"
    return 0
  fi

  local check_jobs
  if ! check_jobs=$(jq -r '
    .jobs[]
    | select(.conclusion != "success" and .conclusion != "skipped")
    | [.id, .name, (.conclusion // "unknown")]
    | @tsv
  ' "$jobs"); then
    notice "could not read job conclusions; leaving run failed"
    return 0
  fi

  local failed_leaf=0
  local retryable_leaf=0
  local unclassified_leaf=0
  local job_id name conclusion log stall_marker
  while IFS=$'\t' read -r job_id name conclusion; do
    [[ -n "$job_id" ]] || continue
    if [[ "$conclusion" == failure ]] && is_derived_aggregate "$name"; then
      notice "ignoring derived aggregate failure: $name"
      continue
    fi

    failed_leaf=$((failed_leaf + 1))
    if [[ "$conclusion" != failure ]]; then
      notice "unclassified job conclusion ($conclusion): $name"
      unclassified_leaf=$((unclassified_leaf + 1))
      continue
    fi
    log="$retry_tmp/$job_id.log"
    if ! read_job_log \
      "repos/$TARGET_REPOSITORY/actions/jobs/$job_id/logs" "$log"; then
      if is_retryable_lost_runner "$jobs" "$job_id" "$log"; then
        notice "allowlisted lost runner: $name"
        retryable_leaf=$((retryable_leaf + 1))
      else
        notice "could not read failed job log: $name"
        unclassified_leaf=$((unclassified_leaf + 1))
      fi
      continue
    fi

    if is_retryable_docker_pull "$log"; then
      notice "allowlisted Docker pull failure: $name"
      retryable_leaf=$((retryable_leaf + 1))
    elif is_retryable_shellcheck_download "$log"; then
      notice "allowlisted ShellCheck prerequisite download failure: $name"
      retryable_leaf=$((retryable_leaf + 1))
    elif is_retryable_apt_mirror_failure "$log"; then
      notice "allowlisted apt mirror failure: $name"
      retryable_leaf=$((retryable_leaf + 1))
    elif is_retryable_termux_apt_network_failure "$log"; then
      notice "allowlisted Termux apt network failure: $name"
      retryable_leaf=$((retryable_leaf + 1))
    elif is_retryable_release_metadata_failure "$log"; then
      notice "allowlisted release metadata network failure: $name"
      retryable_leaf=$((retryable_leaf + 1))
    elif is_retryable_github_connection_failure "$log"; then
      notice "allowlisted lost connection to GitHub or used-up download waits: $name"
      retryable_leaf=$((retryable_leaf + 1))
    elif is_retryable_runner_shutdown "$log"; then
      notice "allowlisted runner shutdown: $name"
      retryable_leaf=$((retryable_leaf + 1))
    elif is_retryable_bounded_stall "$log"; then
      notice "allowlisted bounded infrastructure stall ($stall_marker): $name"
      retryable_leaf=$((retryable_leaf + 1))
    elif is_retryable_step_timeout "$log" "$jobs" "$job_id"; then
      notice "allowlisted network step timeout: $name"
      retryable_leaf=$((retryable_leaf + 1))
    else
      notice "not an allowlisted infrastructure failure: $name"
      unclassified_leaf=$((unclassified_leaf + 1))
    fi
  done <<<"$check_jobs"

  if ((failed_leaf == 0)); then
    notice "no failed leaf jobs were available to classify"
    return 0
  fi
  if ((retryable_leaf == 0 || unclassified_leaf > 0)); then
    notice "leaving run failed without automatic retry"
    return 0
  fi

  if is_superseded; then
    notice "not the newest run of its pull request or branch, or that is unknown; leaving run failed"
    return 0
  fi

  notice "rerunning failed jobs once after $retryable_leaf allowlisted infrastructure failure(s)"
  gh api --method POST \
    "repos/$TARGET_REPOSITORY/actions/runs/$TARGET_RUN_ID/rerun-failed-jobs" \
    >/dev/null
}

main "$@"
