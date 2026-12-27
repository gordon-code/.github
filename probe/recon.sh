#!/usr/bin/env bash
# Reads state only. Changes nothing.
set -uo pipefail
cd "$(dirname "$0")" || exit 1
source ./common.sh
PROBE=recon
facts
section() { echo "::group::$1"; }
endsection() { echo "::endgroup::"; }

for tool in nft iptables resolvectl tracefs-cli trace-cmd bpftrace python3 node cargo rustc nix pnpm uv npm make gcc conntrack systemd-socket-activate at crontab ssh docker containerd podman unshare bwrap dig busctl; do
  r "tool_$tool" "$(command -v "$tool" || echo missing)"
done
r nft_version "$(nft --version 2>&1)"
r python "$(/usr/bin/python3 --version) node $(node --version) systemd $(systemctl --version | head -1)"
r socket_proxyd "$(ls /usr/lib/systemd/systemd-socket-proxyd 2>&1)"
r landlock_abi "$(/usr/bin/python3 -I -c 'import ctypes; print(ctypes.CDLL(None, use_errno=True).syscall(444, None, 0, 1))')"
r lsm "$(cat /sys/kernel/security/lsm 2>&1)"
for p in / /usr /usr/local /usr/local/bin /usr/local/sbin /run /etc/systemd /run/systemd "$HOME" "$RUNNER_TEMP" "$GITHUB_WORKSPACE"; do
  r "perm $p" "$(stat -c '%A %a %U:%G' "$p") mount=$(findmnt -nT "$p" -o TARGET,FSTYPE,OPTIONS)"
done
r sudo_secure_path "$(sudo env | grep '^PATH=')"
r tracefs "$(findmnt -no TARGET,OPTIONS -t tracefs 2>&1 | tr '\n' ';') $(sudo ls -ld /sys/kernel/tracing 2>&1)"
r trace_event "$(sudo cat /sys/kernel/tracing/events/sched/sched_process_exec/enable 2>&1)"

section "Name lookup"
ls -l /etc/resolv.conf; cat /etc/resolv.conf; resolvectl status; networkctl status --no-pager | head -40
ip -br address; ip route; ip -6 route
ls -la /etc/systemd/resolved.conf.d /run/systemd/resolved.conf.d /run/systemd/network 2>&1
sudo cat /run/systemd/netif/leases/* 2>/dev/null | grep -viE 'CLIENTID|HOSTNAME'
grep '^hosts' /etc/nsswitch.conf
endsection

section "Listeners"
sudo ss -H -lntup
endsection
section "Listening socket files"
sudo ss -H -xlp
endsection
section "Socket files any user can connect to"
sudo ss -H -xl | awk '{print $5}' | grep '^/' | sort -u | while read -r s; do
  if [[ -w "$s" ]]; then echo "connectable $(sudo stat -c '%A %U:%G' "$s") $s"; else echo "closed $(sudo stat -c '%A %U:%G' "$s") $s"; fi
done
endsection
section "Services that touch the network"
for u in egress-dns-resolver.service egress-outbound-proxy.service walinuxagent.service hosted-compute-agent.service; do
  echo "== $u"; systemctl show "$u" -p LoadState,ActiveState,User,ExecStart,FragmentPath,MainPID --no-pager | cut -c1-400
done
systemctl list-units --type=service,socket --state=running,listening --no-legend --no-pager
sudo nft list ruleset 2>&1 | head -150
endsection
section "User session"
id; loginctl list-sessions --no-legend; loginctl show-user "$USER" 2>&1 | grep -E 'Linger|State|Sessions'
systemctl status "user@$(id -u).service" --no-pager 2>&1 | head -20
for n in Runner.Listener Runner.Worker; do for p in $(pgrep -x "$n"); do echo "$n $(cat "/proc/$p/cgroup") uid=$(awk '/^Uid/{print $2}' "/proc/$p/status")"; done; done
echo "step shell $(cat /proc/self/cgroup)"
env | grep -E '^(XDG_|DBUS_|SSH_)' | cut -d= -f1
ls -la "/run/user/$(id -u)" 2>&1
endsection
section "What may start programs for a caller (state only)"
pkaction --verbose --action-id org.freedesktop.systemd1.manage-units 2>&1
sudo ls -l /etc/polkit-1/rules.d /usr/share/polkit-1/rules.d 2>&1
ls -l /usr/bin/crontab /usr/bin/at /usr/sbin/atd 2>&1; systemctl is-active cron atd ssh ssh.socket
sudo sshd -T 2>/dev/null | grep -iE '^(passwordauthentication|pubkeyauthentication|authorizedkeysfile|permitemptypasswords|usepam) '
ls -la ~/.ssh 2>&1
endsection
section "Docker"
docker info 2>&1 | head -50; sudo cat /etc/docker/daemon.json
systemctl show docker containerd -p KillMode,ExecStart --no-pager | cut -c1-300
endsection
section "Home and work folders"
ls -la "$HOME" "$(dirname "$RUNNER_TEMP")"
endsection
exit 0
