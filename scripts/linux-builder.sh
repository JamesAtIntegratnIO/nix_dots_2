#!/usr/bin/env bash
# Start and stop the Mac's aarch64-linux build VM around the work that needs it.
#
# The VM (modules/darwin/linux-builder.nix) no longer starts at boot: it holds
# up to 12 GB while it runs, and only the Raspberry Pi hosts (datapad,
# probedroid) build on it. /etc/nix/machines still names it, so a build started
# while it is up is sent there as before.
#
#   scripts/linux-builder.sh up              start it and wait until Nix can reach it
#   scripts/linux-builder.sh down            stop it
#   scripts/linux-builder.sh status          say whether it is running
#   scripts/linux-builder.sh run CMD [ARG..] start it, run CMD, stop it again
#                                            (also when CMD fails or is interrupted)
#
#   e.g. scripts/linux-builder.sh run nix build .#packages.aarch64-linux.probedroid-image
#
# The deploy scripts source this file and call builder_up / builder_down_on_exit.
# Starting and stopping a system launchd daemon needs sudo, so expect one prompt.
# If the VM was already running before `up`, it is left running afterwards.

set -euo pipefail

builder_label="org.nixos.linux-builder"
# The qemu process's disk argument, unique to this VM.
builder_disk="/var/lib/linux-builder/nixos.qcow2"
builder_started_here=false

builder_running() {
  pgrep -qf "qemu-system-aarch64.*${builder_disk}"
}

# Asks the builder's Nix store through the same entry the daemon uses: the
# key and host key come from /etc/nix/machines.
builder_reachable() {
  local key hostkey uri
  read -r _ _ key _ _ _ _ hostkey < <(grep -m1 'linux-builder' /etc/nix/machines)
  uri="ssh-ng://builder@linux-builder?ssh-key=${key}&base64-ssh-public-host-key=${hostkey}"
  sudo nix store info --store "$uri" >/dev/null 2>&1 ||
    sudo nix store ping --store "$uri" >/dev/null 2>&1
}

builder_up() {
  if builder_running; then
    echo "linux-builder: already running"
  else
    echo "linux-builder: starting"
    sudo launchctl kickstart "system/${builder_label}"
    builder_started_here=true
  fi
  local deadline=$((SECONDS + 180))
  until builder_reachable; do
    if ((SECONDS >= deadline)); then
      echo "error: linux-builder did not answer within 3 minutes (see: sudo launchctl print system/${builder_label})" >&2
      return 1
    fi
    sleep 3
  done
  echo "linux-builder: ready"
}

builder_down() {
  if ! builder_running; then
    echo "linux-builder: not running"
    return 0
  fi
  echo "linux-builder: stopping"
  # SIGTERM to qemu shuts the VM down; the daemon's script then exits and
  # launchd leaves it stopped (no KeepAlive).
  sudo pkill -TERM -f "qemu-system-aarch64.*${builder_disk}" || true
  local deadline=$((SECONDS + 30))
  while builder_running && ((SECONDS < deadline)); do sleep 1; done
  if builder_running; then
    echo "warning: linux-builder still running after 30s; sending SIGKILL" >&2
    sudo pkill -KILL -f "qemu-system-aarch64.*${builder_disk}" || true
  fi
}

# Stop the VM when the calling script exits, but only if this script started it.
builder_down_on_exit() {
  trap 'if $builder_started_here; then builder_down; fi' EXIT
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  case "${1:-}" in
    up) builder_up ;;
    down) builder_down ;;
    status) if builder_running; then echo "running"; else echo "stopped"; fi ;;
    run)
      shift
      [[ $# -gt 0 ]] || { sed -n '2,19p' "$0" >&2; exit 2; }
      builder_down_on_exit
      builder_up
      "$@"
      ;;
    *)
      sed -n '2,19p' "$0" >&2
      exit 2
      ;;
  esac
fi
