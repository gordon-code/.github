#!/usr/bin/env bash
# Every protection is applied first and then checked. Any miss fails the job.
set -euo pipefail
PATH=/usr/sbin:/usr/bin:/sbin:/bin

fail() {
  echo "::error title=Runner lockdown failed::$1"
  exit 1
}

[[ "$(uname -s)" == Linux ]] || fail "only Linux runners are supported"
sudo -n true || fail "passwordless sudo is needed to apply the lockdown"

# 3 blocks attaching to any process, even for root, and stays until reboot.
sudo sysctl -qw kernel.yama.ptrace_scope=3 || fail "could not set ptrace_scope"

# Ubuntu saves crash dumps where the crashed process's user can read them.
sudo sysctl -qw 'kernel.core_pattern=|/bin/false' || fail "could not turn off core dumps"

# The runner is a .NET program. Its diagnostics socket and debugger pipes let
# any process of the same user read its memory, whatever ptrace_scope says.
sudo rm -f /tmp/dotnet-diagnostic-* /tmp/clr-debug-pipe-* || fail "could not remove the .NET diagnostics files"

container_sockets=(/var/run/docker.sock /run/containerd/containerd.sock)
for socket in "${container_sockets[@]}"; do
  if sudo test -e "$socket"; then
    sudo chmod 0000 "$socket" || fail "could not close $socket"
  fi
done

[[ "$(</proc/sys/kernel/yama/ptrace_scope)" == 3 ]] || fail "ptrace_scope is not 3"
[[ "$(</proc/sys/kernel/core_pattern)" == '|/bin/false' ]] || fail "core dumps are still on"
# Root opening this shell's memory needs the same permission as reading the runner's.
if sudo bash -c ": < /proc/$$/mem" 2>/dev/null; then
  fail "process memory is still readable"
fi

# Removing sudo comes after everything that needs it.
sudo truncate -s 0 /etc/sudoers.d/runner || fail "could not remove sudo"

if sudo -n true 2>/dev/null; then
  fail "sudo still works"
fi

for socket in "${container_sockets[@]}"; do
  [[ ! -w "$socket" ]] || fail "$socket is still open"
done
if docker version &>/dev/null; then
  fail "Docker is still reachable"
fi

if compgen -G '/tmp/dotnet-diagnostic-*' || compgen -G '/tmp/clr-debug-pipe-*'; then
  fail ".NET diagnostics files are still in /tmp"
fi
# The kernel lists sockets by path, so this also finds ones outside /tmp.
diagnostic_sockets="$(awk '/dotnet-diagnostic-/ {print $NF}' /proc/net/unix)"
while read -r socket; do
  [[ ! -e "$socket" ]] || fail "a .NET diagnostics socket is still open at $socket"
done <<<"$diagnostic_sockets"

echo "Runner locked down: process memory, core dumps, .NET diagnostics, container sockets and sudo are closed."
