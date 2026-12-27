#!/bin/sh

reset_profile_prereqs() {
  # These package-list variables are consumed by install_package_lists in
  # lib.sh. ShellCheck cannot see that cross-file use when this module is
  # checked directly.
  # shellcheck disable=SC2034
  brew_pkgs=
  # shellcheck disable=SC2034
  apt_pkgs=
  # shellcheck disable=SC2034
  arch_pkgs=
  # shellcheck disable=SC2034
  dnf_pkgs=
  # shellcheck disable=SC2034
  apk_pkgs=
}

jq_available() {
  command -v jq >/dev/null 2>&1
}

# Whether a requested profile downloads a GitHub release after the packages.
profile_downloads_release() {
  has_profile tmux-pinned || has_profile tmux-floor-exact || has_profile wezterm-pinned ||
    { has_profile tmux-floor && tmux_floor_builds_here; } ||
    { has_profile shellcheck && [ "$MATRIX_NAME" = Ubuntu ]; }
}

collect_profile_prereqs() {
  # Profiles are capability-oriented. Repo-specific package boundaries belong
  # in named setup modes such as checkrun or dotfiles.
  if has_profile base; then
    add_pkg brew_pkgs "bash"
    add_pkg apt_pkgs "bash git curl ca-certificates"
    add_pkg arch_pkgs "bash git curl ca-certificates"
    add_pkg dnf_pkgs "bash git curl ca-certificates"
    add_pkg apk_pkgs "bash git curl ca-certificates"
  fi
  if has_profile jq; then
    add_pkg brew_pkgs "jq"
    add_pkg apt_pkgs "jq"
    add_pkg arch_pkgs "jq"
    add_pkg dnf_pkgs "jq"
    add_pkg apk_pkgs "jq"
  fi
  if has_profile python; then
    add_pkg brew_pkgs "python"
    add_pkg apt_pkgs "python3"
    add_pkg arch_pkgs "python"
    case "$MATRIX_NAME" in
      CentOS*) add_pkg dnf_pkgs "python3.11" ;;
      *) add_pkg dnf_pkgs "python3" ;;
    esac
    add_pkg apk_pkgs "python3"
  fi
  if has_profile zsh; then
    add_pkg brew_pkgs "zsh"
    add_pkg apt_pkgs "zsh"
    add_pkg arch_pkgs "zsh"
    add_pkg dnf_pkgs "zsh"
    add_pkg apk_pkgs "zsh"
  fi
  if has_profile lua; then
    add_pkg brew_pkgs "lua"
    add_pkg apt_pkgs "lua5.4"
    add_pkg arch_pkgs "lua"
    add_pkg dnf_pkgs "lua"
    add_pkg apk_pkgs "lua5.4"
  fi
  if has_profile neovim; then
    add_pkg brew_pkgs "neovim"
    add_pkg apt_pkgs "neovim"
    add_pkg arch_pkgs "neovim"
    add_pkg dnf_pkgs "neovim"
    add_pkg apk_pkgs "neovim"
  fi
  if has_profile tmux || has_profile tmux-floor; then
    add_pkg brew_pkgs "tmux"
    add_pkg apt_pkgs "tmux"
    add_pkg arch_pkgs "tmux"
    # `tmux-floor` is `tmux` with a supported floor: where the distribution's
    # tmux is older, it installs the floor's build dependencies instead of
    # that package, and install_floor_tmux builds the floor release.
    if has_profile tmux-floor && tmux_floor_builds_here; then
      add_pkg dnf_pkgs "$TMUX_FLOOR_BUILD_PKGS"
    else
      add_pkg dnf_pkgs "tmux"
    fi
    add_pkg apk_pkgs "tmux"
  fi
  if has_profile tmux-pinned; then
    # The static executable still needs the system terminal definitions,
    # which would otherwise have arrived as dependencies of distro tmux.
    add_pkg apt_pkgs "curl ca-certificates tar gzip ncurses-base"
    add_pkg arch_pkgs "curl ca-certificates tar gzip ncurses"
    add_pkg dnf_pkgs "curl ca-certificates tar gzip ncurses-base"
    add_pkg apk_pkgs "curl ca-certificates ncurses-terminfo-base"
  fi
  if has_profile tmux-floor-exact; then
    add_pkg apt_pkgs "curl ca-certificates build-essential bison pkg-config libevent-dev libncurses-dev tar gzip"
  fi
  if has_profile wezterm-pinned; then
    # Reuse the package-manager update and prerequisite phase before installing
    # the locally verified package with its own declared runtime dependencies.
    add_pkg apt_pkgs "curl ca-certificates"
  fi
  if has_profile openssh-netcat-lsof; then
    add_pkg apt_pkgs "lsof openssh-client netcat-openbsd"
    add_pkg arch_pkgs "lsof openssh openbsd-netcat"
    add_pkg dnf_pkgs "lsof openssh-clients nmap-ncat"
    add_pkg apk_pkgs "lsof openssh-client netcat-openbsd"
  fi
  if has_profile procps; then
    # macOS provides a compatible ps command without a Homebrew package.
    add_pkg apt_pkgs "procps"
    add_pkg arch_pkgs "procps-ng"
    add_pkg dnf_pkgs "procps-ng"
    add_pkg apk_pkgs "procps"
  fi
  if has_profile cron; then
    # macOS ships crontab as part of the base system.
    add_pkg apt_pkgs "cron"
    add_pkg arch_pkgs "cronie"
    add_pkg dnf_pkgs "cronie"
    add_pkg apk_pkgs "dcron"
  fi
  if has_profile fd; then
    add_pkg brew_pkgs "fd"
    # Debian-family distributions expose the command as fdfind so it does not
    # collide with the unrelated fd package.
    add_pkg apt_pkgs "fd-find"
    add_pkg arch_pkgs "fd"
    add_pkg dnf_pkgs "fd-find"
    add_pkg apk_pkgs "fd"
  fi
  if has_profile ripgrep; then
    add_pkg brew_pkgs "ripgrep"
    add_pkg apt_pkgs "ripgrep"
    add_pkg arch_pkgs "ripgrep"
    add_pkg dnf_pkgs "ripgrep"
    add_pkg apk_pkgs "ripgrep"
  fi
  if has_profile hostname; then
    # macOS and Alpine's BusyBox base provide hostname without an extra
    # package. Keep the profile about the command rather than package symmetry.
    add_pkg apt_pkgs "hostname"
    add_pkg arch_pkgs "inetutils"
    add_pkg dnf_pkgs "hostname"
  fi
  if has_profile shellcheck; then
    add_pkg brew_pkgs "shellcheck"
    # The shared lint leaf runs on Ubuntu. Pin its analyzer independently of
    # the runner image so coverage cannot silently regress when apt changes.
    [ "$MATRIX_NAME" = Ubuntu ] || add_pkg apt_pkgs "shellcheck"
    add_pkg arch_pkgs "shellcheck"
    add_pkg dnf_pkgs "ShellCheck"
    add_pkg apk_pkgs "shellcheck"
  fi
  # Without jq the release download cannot use its token: when GitHub refuses
  # the runner's address, only waiting is left. The hosted runner images carry
  # jq, the job containers do not.
  if profile_downloads_release && ! has_profile jq && ! jq_available; then
    add_pkg apt_pkgs "jq"
    add_pkg arch_pkgs "jq"
    add_pkg dnf_pkgs "jq"
    add_pkg apk_pkgs "jq"
  fi
}

install_profile_prereqs() {
  if has_profile tmux-floor-exact && [ "$MATRIX_NAME" != Ubuntu ]; then
    printf 'tmux-floor-exact requires an Ubuntu job\n' >&2
    return 2
  fi
  if has_profile tmux-pinned && { has_profile tmux || has_profile tmux-floor || has_profile tmux-floor-exact; }; then
    printf 'tmux-pinned requires a single tmux profile\n' >&2
    return 2
  fi
  if has_profile wezterm-pinned && ! wezterm_target=$(wezterm_runner_target); then
    printf 'wezterm-pinned requires an Ubuntu 24.04 x86_64 or macOS arm64/x86_64 job\n' >&2
    return 2
  fi

  reset_profile_prereqs
  collect_profile_prereqs

  install_package_lists

  if has_profile python; then
    ensure_modern_python
  fi
  if has_profile lua; then
    ensure_lua_command
  fi
  if has_profile tmux-floor || has_profile tmux-floor-exact; then
    if tmux_floor_builds_here; then
      install_floor_tmux
    fi
    export_tmux_floor
  fi
  if has_profile tmux-pinned; then
    install_pinned_tmux || return
  fi
  if has_profile wezterm-pinned; then
    install_pinned_wezterm "$wezterm_target" || return
  fi
  if has_profile shellcheck && [ "$MATRIX_NAME" = Ubuntu ]; then
    install_pinned_shellcheck
  fi
}
