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
# Root takes them over instead of deleting them: the runner reopens the pipes by
# name, so a deleted one could be recreated. In /tmp only the owner can delete a file.
[[ -k /tmp && "$(stat -c %u /tmp)" == 0 ]] || fail "/tmp does not protect files from other users"
runner_pids="$(pgrep -x 'Runner\.(Listener|Worker)')" || fail "could not find the runner's processes"
for pid in $runner_pids; do
  for end in in out; do
    compgen -G "/tmp/clr-debug-pipe-$pid-*-$end" >/dev/null || fail "the runner's debugger pipes are not in /tmp"
  done
done
diagnostics=(/tmp/clr-debug-pipe-* /tmp/dotnet-diagnostic-*)
sudo chown root:root "${diagnostics[@]}" || fail "could not take over the .NET diagnostics files"
sudo chmod 0000 "${diagnostics[@]}" || fail "could not close the .NET diagnostics files"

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

# Listing also succeeds when a rule for just one command is left.
if sudo -n -l &>/dev/null; then
  fail "sudo still works"
fi

for socket in "${container_sockets[@]}"; do
  [[ ! -w "$socket" ]] || fail "$socket is still open"
done
if docker version &>/dev/null; then
  fail "Docker is still reachable"
fi

for file in "${diagnostics[@]}"; do
  [[ "$(stat -c '%u %a' "$file")" == "0 0" ]] || fail "$file is still open"
done
# The kernel lists sockets by path, so this also finds ones outside /tmp.
diagnostic_sockets="$(awk '/dotnet-diagnostic-/ {print $NF}' /proc/net/unix)"
while read -r socket; do
  [[ ! -w "$socket" ]] || fail "a .NET diagnostics socket is still open at $socket"
done <<<"$diagnostic_sockets"

echo "Runner locked down: process memory, core dumps, .NET diagnostics, container sockets and sudo are closed."
