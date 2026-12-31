#!/bin/bash -p
# Every protection needs proof that it works. Anything else fails the job.
# -p ignores the start-up file that an earlier step may have set in BASH_ENV.
set -euo pipefail
PATH=/usr/sbin:/usr/bin:/sbin:/bin

fail() {
  echo "::error title=Runner lockdown failed::$1"
  exit 1
}

[[ "$(uname -s)" == Linux ]] || fail "only Linux runners are supported"

# sudo's own search list has /usr/local/bin, where every user can write, before /usr/bin.
# So everything that runs as root has a full path and is listed here.
# The kernel runs /bin/false, for each crash.
root_programs=(
  /bin/false /usr/bin/bash /usr/bin/chattr /usr/bin/chmod /usr/bin/chown /usr/bin/env
  /usr/bin/find /usr/bin/mount /usr/bin/rm /usr/bin/sudo /usr/bin/systemctl
  /usr/bin/true /usr/bin/truncate /usr/sbin/sysctl
)
for program in "${root_programs[@]}"; do
  [[ -f "$program" && -x "$program" ]] || fail "$program is missing or not executable"
done
# namei lists the mode and owner of every folder, link and file on the way to a program.
# The 6th and 9th letters of a mode are write access for the group and for everyone.
# Access given by an ACL shows as group write. A link's own mode means nothing.
changeable="$(namei -mo "${root_programs[@]}" | awk -v programs="${#root_programs[@]}" '
  $1 == "f:" { program = $2; listed++; next }
  $2 != "root" || ($1 !~ /^l/ && $1 ~ /^.(....w|.......w)/) { print program " (" $4 ")" }
  END { exit listed != programs }
')" || fail "could not check who can change the programs that run as root"
[[ -z "$changeable" ]] || fail "programs that run as root must be owned by root and not writable by a group or everyone: ${changeable//$'\n'/, }"

# env -i drops the variables that sudo passes on, and the new PATH keeps sudo's
# search list away from anything these programs start.
as_root() {
  [[ " ${root_programs[*]} " == *" $1 "* ]] || fail "$1 is not on the list of programs that run as root"
  /usr/bin/sudo -n /usr/bin/env -i PATH=/usr/sbin:/usr/bin LC_ALL=C "$@"
}
# shellcheck disable=SC2329 # only a call that should use as_root gets here
sudo() {
  fail "use as_root instead of sudo"
}

/usr/bin/sudo -n /usr/bin/true || fail "passwordless sudo is needed to apply the lockdown"
worker="$(pgrep -x Runner.Worker)" || fail "could not find Runner.Worker"
listener="$(pgrep -x Runner.Listener)" || fail "could not find Runner.Listener"

# Opens the runner's memory as root and reads nothing. Prints the error, if any.
open_runner_memory() {
  as_root /usr/bin/bash -c ": < /proc/$worker/mem" 2>&1
}
open_runner_memory || fail "could not open the runner's memory before the lockdown, so the result can't be checked"

# 3 blocks attaching to any process, even for root, and stays until reboot.
as_root /usr/sbin/sysctl -qw kernel.yama.ptrace_scope=3 || fail "could not set ptrace_scope"
[[ "$(</proc/sys/kernel/yama/ptrace_scope)" == 3 ]] || fail "ptrace_scope is not 3"
if result="$(open_runner_memory)"; then
  fail "process memory is still readable"
fi
[[ "$result" == *"Permission denied"* ]] || fail "could not tell whether process memory is closed"

# Ubuntu saves crash dumps where the crashed process's user can read them.
as_root /usr/sbin/sysctl -qw 'kernel.core_pattern=|/bin/false' || fail "could not turn off core dumps"
[[ "$(</proc/sys/kernel/core_pattern)" == '|/bin/false' ]] || fail "core dumps are still on"

# The runner is a .NET program. Its diagnostics socket and debugger pipes let
# any process of the same user read its memory, whatever ptrace_scope says.
# Root takes them over instead of deleting them: the runner reopens the pipes by
# name, so a deleted one could be recreated. In /tmp only the owner can delete a file.
[[ -k /tmp && "$(stat -c %u /tmp)" == 0 ]] || fail "/tmp does not protect files from other users"
for pid in "$listener" "$worker"; do
  for file in "clr-debug-pipe-$pid-*-in" "clr-debug-pipe-$pid-*-out" "dotnet-diagnostic-$pid-*-socket"; do
    compgen -G "/tmp/$file" >/dev/null || fail "the runner's .NET diagnostics files are not in /tmp"
  done
done
diagnostics=(/tmp/clr-debug-pipe-* /tmp/dotnet-diagnostic-*)
# chmod follows links, so root first takes ownership without following them.
# After that nobody else can swap a file between the type check and chmod.
as_root /usr/bin/chown -h root:root "${diagnostics[@]}" || fail "could not take over the .NET diagnostics files"
for file in "${diagnostics[@]}"; do
  [[ ! -L "$file" && (-S "$file" || -p "$file") ]] || fail "$file is not a socket or pipe"
done
as_root /usr/bin/chmod 0000 "${diagnostics[@]}" || fail "could not close the .NET diagnostics files"
for file in "${diagnostics[@]}"; do
  [[ "$(stat -c '%u %a' "$file")" == "0 0" ]] || fail "$file is still open"
done
# The kernel lists every socket with its path. State 01 is a socket without a connection.
sockets="$(grep -F dotnet-diagnostic- /proc/net/unix)" || fail "could not list the .NET diagnostics sockets"
while read -r _ _ _ _ _ state _ path; do
  [[ "$state" == 01 ]] || fail "a process is already connected to a .NET diagnostics socket"
  [[ "$path" == /tmp/dotnet-diagnostic-* ]] || fail "a .NET diagnostics socket is outside /tmp"
done <<<"$sockets"

# Stopping the daemons closes all their endpoints and connections, not just known paths.
units=()
for unit in docker.socket docker.service containerd.service podman.socket podman.service; do
  [[ "$(systemctl show -P LoadState "$unit")" == not-found ]] || units+=("$unit")
done
if ((${#units[@]})); then
  as_root /usr/bin/systemctl stop "${units[@]}" || fail "could not stop the container services"
fi
# pgrep exits 1 only when it worked and found nothing.
found=0
pgrep -u 0 -x 'dockerd|containerd|podman|buildkitd|crio' >/dev/null || found=$?
((found == 1)) || fail "a container daemon is still running"

# These can run as root for every user, to mount something on a folder that the user can
# write to. The home folder above the runner is such a folder, and a mount on it would
# cover the runner's folder. fusermount is a link to fusermount3, unless the older fuse
# package is installed. mount, umount and mount.cifs can run as root too, but let users
# mount only what /etc/fstab allows.
for name in fusermount3 fusermount ntfs-3g; do
  helper="/usr/bin/$name"
  [[ -e "$helper" ]] || continue
  as_root /usr/bin/chmod u-s "$helper" || fail "could not turn off mounts through $name"
  [[ ! -u "$helper" ]] || fail "$name still runs as root"
done

# The job's user can write to the runner's files and to the agent that starts the runner.
# A read-only mount wouldn't be enough: links in /proc, such as the runner's current folder,
# lead to the files without that mount. So root takes the files over, except the logs that
# the runner writes during the job.
worker_program="$(readlink "/proc/$worker/exe")" || fail "could not find the runner's files"
[[ "$worker_program" =~ ^(/home/[^/]+/[^/]+)/(.+/)?bin/Runner\.Worker$ ]] || fail "the runner is in an unexpected folder: $worker_program"
top="${BASH_REMATCH[1]}"
runner="${worker_program%/bin/*}"
[[ "$(readlink "/proc/$listener/exe")" == "${worker_program%Worker}Listener" ]] || fail "Runner.Listener is not in the same folder as Runner.Worker"
# The job couldn't go on if root took over its work folder.
[[ "$RUNNER_TEMP" != "$top"/* ]] || fail "the job's work folder is inside the runner's folder"
agent="$(readlink "/proc/$(awk '$1 == "PPid:" { print $2 }' "/proc/$listener/status")/exe")" || fail "could not find the program that started the runner"
[[ "$agent" =~ ^/opt/[^/]+/[^/]+$ ]] || fail "the runner was started by an unexpected program: $agent"
trees=("$top" "$agent")
pinned=("$top" "${agent%/*}")
# The runner's Node.js programs. On some images this is a link to a folder in /opt.
externals="$(readlink -f "$runner/externals")" || fail "could not find the runner's Node.js programs"
if [[ "$externals" =~ ^/opt/[^/]+/[^/]+$ ]]; then
  trees+=("$externals")
  pinned+=("${externals%/*}")
elif [[ "$externals" != "$top"/* ]]; then
  fail "the runner's Node.js programs are in an unexpected folder: $externals"
fi
skip_logs=(-path "$runner/_diag" -prune -o)
as_root /usr/bin/find "${trees[@]}" "${skip_logs[@]}" -exec /usr/bin/chown -h root:root {} + || fail "could not take over the runner's files"
as_root /usr/bin/find "${trees[@]}" "${skip_logs[@]}" ! -type l -exec /usr/bin/chmod go-w {} + || fail "could not close the runner's files"
# The user can still write to the folders above these, so they could rename one and put
# another in its place. Nobody can rename an immutable folder, or anything directly in it.
as_root /usr/bin/chattr +i "${pinned[@]}" || fail "could not keep the runner's folders in place"
movable="$(lsattr -d "${pinned[@]}" | awk -v folders="${#pinned[@]}" '
  $1 !~ /i/ { print $2 }
  END { exit NR != folders }
')" || fail "could not check whether the runner's folders can be moved"
[[ -z "$movable" ]] || fail "the runner's folders can still be moved: ${movable//$'\n'/, }"
# The user could rename their own home folder, and with it the immutable folder inside,
# if they could write to /home.
[[ ! -O /home && ! -w /home ]] || fail "/home can still be changed"
# The same rule as for the programs above, for every file and folder.
changeable="$(find "${trees[@]}" "${skip_logs[@]}" -printf '%M %u %p\n' | awk -v program="$worker_program" '
  $3 == program { listed = 1 }
  $2 != "root" || ($1 !~ /^l/ && $1 ~ /^.(....w|.......w)/) { print $3 }
  END { exit !listed }
')" || fail "could not check who can change the runner's files"
[[ -z "$changeable" ]] || fail "the runner's files can still be changed: ${changeable%%$'\n'*}"
# Files behind links are only safe in the folders that root took over, and not in the
# log folder. Other runner versions beside this one can have links too, but the job
# doesn't use them.
outside="$(find "$runner" "$externals" "${skip_logs[@]}" -type l -exec readlink -m {} + |
  awk -v top="$top/" -v externals="$externals/" -v logs="$runner/_diag/" '
    { target = $0 "/" }
    index(target, logs) == 1 || (index(target, top) != 1 && index(target, externals) != 1)
')" || fail "could not check the links in the runner's folder"
[[ -z "$outside" ]] || fail "the runner's folder has links to other places: ${outside%%$'\n'*}"

# The images let everyone write to hundreds of thousands of files in /usr and /opt,
# and to a few in /var/lib/gems.
# Changing all their permissions takes minutes; a read-only mount takes no time.
# --bind leaves out mounts below the folder, so a writable one there gets covered too.
folders=(/usr /opt)
[[ ! -d /var/lib/gems ]] || folders+=(/var/lib/gems)
for dir in "${folders[@]}"; do
  as_root /usr/bin/mount --bind -o ro "$dir" "$dir" || fail "could not make $dir read-only"
  # Later mounts are listed later, and the last one on a folder is the one in use.
  options="$(awk -v dir="$dir" '$5 == dir { options = $6 } END { print options }' /proc/self/mountinfo)"
  [[ ",$options," == *,ro,* ]] || fail "$dir is still writable"
done

# Root services that a job doesn't need. The images have different ones, so a name that
# isn't there is fine. Some of these start again on demand, through D-Bus, a path, or a socket.
unneeded=(
  ModemManager.service accounts-daemon.service acpid.path acpid.service acpid.socket
  apport-autoreport.path 'autovt@*.service' avahi-daemon.service avahi-daemon.socket
  chrony.service cron.service fwupd.service 'getty@*.service' haveged.service 'hv-*-daemon.service'
  irqbalance.service iscsid.service iscsid.socket lxd-installer.socket multipathd.service
  multipathd.socket netavark-dhcp-proxy.service netavark-dhcp-proxy.socket
  networkd-dispatcher.service open-vm-tools.service packagekit.service
  'php*-fpm.service' polkit-agent-helper.socket polkit.service rpcbind.service rpcbind.socket
  rsyslog.service 'serial-getty@*.service' snapd.service snapd.socket ssh.service ssh.socket
  sshd-unix-local.socket sshd-vsock.socket syslog.socket systemd-ask-password.socket
  'systemd-ask-password@*.service' systemd-creds.socket 'systemd-creds@*.service'
  systemd-factory-reset.socket 'systemd-factory-reset@*.service' systemd-fsckd.service
  systemd-fsckd.socket systemd-importd.service systemd-importd.socket systemd-machined.service
  systemd-machined.socket systemd-mountfsd.service systemd-mountfsd.socket
  systemd-nsresourced.service systemd-nsresourced.socket systemd-timedated.service udisks2.service
  unattended-upgrades.service upower.service uuidd.service uuidd.socket vgauth.service
  wpa_supplicant.service
)
# The system, its network, and the programs that connect the machine to GitHub and Azure.
# systemd has other services that a job doesn't need, such as systemd-machined, so each
# allowed one is named here.
allowed_services=(
  dbus-broker.service dbus.service egress-dns-resolver.service egress-outbound-proxy.service
  hosted-compute-agent.service systemd-hostnamed.service systemd-journald.service
  systemd-logind.service systemd-networkd.service systemd-resolved.service
  systemd-timesyncd.service systemd-tmpfiles-clean.service systemd-udevd.service
  systemd-userdbd.service walinuxagent.service
)
# The exact sockets of D-Bus, dhcpcd's unprivileged status socket, and the allowed systemd services.
is_allowed_socket() {
  local path="$1"
  case "$path" in
    /run/dbus/system_bus_socket | \
    /run/systemd/notify | \
    /run/systemd/journal/dev-log | /run/systemd/journal/socket | /run/systemd/journal/stdout | /run/systemd/journal/io.systemd.journal | \
    /run/systemd/io.systemd.Hostname | /run/systemd/io.systemd.Login | /run/systemd/io.systemd.ManagedOOM | /run/systemd/io.systemd.Manager | /run/systemd/io.systemd.Network | \
    /run/systemd/netif/io.systemd.Network | /run/systemd/resolve.hook/io.systemd.Network | \
    /run/systemd/resolve/io.systemd.Resolve | /run/systemd/resolve/io.systemd.Resolve.Monitor | \
    /run/systemd/userdb/io.systemd.DropIn | /run/systemd/userdb/io.systemd.DynamicUser | /run/systemd/userdb/io.systemd.Multiplexer | \
    /run/udev/io.systemd.Udev)
      return 0
      ;;
  esac
  [[ "$path" =~ ^/run/dhcpcd/[^/]+\.unpriv\.sock$ ]]
}
matches() {
  local name="$1" pattern
  shift
  for pattern; do
    # shellcheck disable=SC2053 # the lists have patterns
    [[ "$name" != $pattern ]] || return 0
  done
  return 1
}
loaded="$(systemctl list-units --all --full --plain --no-legend --type=service,socket,path,timer)" || fail "could not list the system services"
installed="$(systemctl list-unit-files --full --no-legend --type=service,socket,path)" || fail "could not list the installed services"
# Timers start more root services later, so all of them stop. Stop any non-allowed
# service that a loaded timer triggers too, in case it just fired before the lockdown.
# Stop triggers (sockets, paths, timers) before services so systemd does not cancel a
# socket stop job or re-activate a service while stopping it.
units=()
triggers=()
services=()
timer_services=()
while read -r unit load state _; do
  if [[ "$unit" == *.timer && "$load" != not-found ]]; then
    triggered="$(systemctl show -P Triggers "$unit")" || fail "could not inspect timer $unit"
    read -ra triggered_units <<<"$triggered"
    for svc in "${triggered_units[@]}"; do
      [[ "$svc" == *.service ]] || continue
      if ! matches "$svc" "${allowed_services[@]}" && ! matches "$svc" "${timer_services[@]}"; then
        timer_services+=("$svc")
      fi
    done
  fi
  [[ "$state" != inactive && "$state" != failed ]] || continue
  if [[ "$unit" == *.timer ]] || matches "$unit" "${unneeded[@]}"; then
    units+=("$unit")
    if [[ "$unit" == *.service ]]; then
      services+=("$unit")
    else
      triggers+=("$unit")
    fi
  fi
done <<<"$loaded"
if ((${#timer_services[@]})); then
  while read -r unit _ state _; do
    [[ "$state" != inactive && "$state" != failed ]] || continue
    if matches "$unit" "${timer_services[@]}" && ! matches "$unit" "${units[@]}"; then
      units+=("$unit")
      services+=("$unit")
    fi
  done <<<"$loaded"
fi
if ((${#triggers[@]})); then
  as_root /usr/bin/systemctl stop "${triggers[@]}" || true
fi
if ((${#services[@]})); then
  as_root /usr/bin/systemctl stop "${services[@]}" || true
fi
# Retry any unit whose stop job systemd canceled during a concurrent activation race;
# the ActiveState check below fails closed if anything is still active.
still_active=()
for unit in "${units[@]}"; do
  active_state="$(systemctl show -P ActiveState "$unit")" || fail "could not verify $unit stopped"
  [[ "$active_state" == inactive || "$active_state" == failed ]] || still_active+=("$unit")
done
if ((${#still_active[@]})); then
  as_root /usr/bin/systemctl stop "${still_active[@]}" || fail "could not stop the unneeded services"
fi
# Masking keeps a service from starting again. It comes after the stop, because systemd
# forgets how to stop a masked service. An alias is only another name for a listed unit.
# A name with nothing after the @ is a template. Masking it, under each of its names, stops
# new units from being made from it. Most units are in both lists.
masked=()
while read -r unit state _; do
  [[ -n "$unit" && "$state" != not-found ]] || continue
  [[ "$state" != alias || "$unit" == *@.* ]] || continue
  if matches "$unit" "${unneeded[@]}" && ! matches "$unit" "${masked[@]}"; then
    masked+=("$unit")
  fi
done <<<"$loaded"$'\n'"$installed"
# Preinstalled D-Bus system services can be started on demand through /run/dbus/system_bus_socket.
# Mask any SystemdService target outside allowed_services, resolving aliases first.
if compgen -G '/usr/share/dbus-1/system-services/*.service' >/dev/null; then
  while read -r svc; do
    [[ -n "$svc" ]] || continue
    state="$(systemctl show -P LoadState "$svc")" || fail "could not inspect D-Bus service $svc"
    [[ "$state" != not-found ]] || continue
    resolved="$(systemctl show -P Id "$svc")" || fail "could not inspect D-Bus service $svc"
    [[ -n "$resolved" ]] || resolved="$svc"
    if ! matches "$resolved" "${allowed_services[@]}" && ! matches "$resolved" "${masked[@]}"; then
      masked+=("$resolved")
    fi
  done < <(awk -F= '$1 == "SystemdService" && $2 != "" { print $2 }' /usr/share/dbus-1/system-services/*.service)
  wait "$!" || fail "could not list the D-Bus system services"
fi
# A stopped socket unit leaves its file behind, which would look like an open socket.
# Inspect Listen before masking, because systemd returns nothing for a masked unit.
leftovers=()
for unit in docker.socket podman.socket "${units[@]}" "${masked[@]}"; do
  [[ "$unit" == *.socket ]] || continue
  paths="$(systemctl show -P Listen "$unit")" || fail "could not find the socket files of $unit"
  while read -r path; do
    case "$path" in
      /run/*' (Stream)' | /run/*' (Datagram)' | /run/*' (SequentialPacket)' | \
      /var/run/*' (Stream)' | /var/run/*' (Datagram)' | /var/run/*' (SequentialPacket)')
        socket_path="${path% (*)}"
        leftovers+=("${socket_path#/var}")
        ;;
      'Stream: /run/'* | 'Datagram: /run/'* | 'SequentialPacket: /run/'* | \
      'Stream: /var/run/'* | 'Datagram: /var/run/'* | 'SequentialPacket: /var/run/'*)
        socket_path="${path#*: }"
        leftovers+=("${socket_path#/var}")
        ;;
    esac
  done <<<"$paths"
done
[[ ! -S /run/multipathd.socket ]] || leftovers+=(/run/multipathd.socket)
if ((${#leftovers[@]})); then
  as_root /usr/bin/rm -f -- "${leftovers[@]}" || fail "could not remove the files of stopped sockets"
fi
if ((${#masked[@]})); then
  as_root /usr/bin/systemctl mask --runtime "${masked[@]}" || fail "could not keep the unneeded services from starting"
fi
for unit in "${units[@]}"; do
  active_state="$(systemctl show -P ActiveState "$unit")" || fail "could not verify $unit stopped"
  [[ "$active_state" == inactive || "$active_state" == failed ]] || fail "$unit is still $active_state"
done
for unit in "${masked[@]}"; do
  # Only a unit made from a template has a state, so this asks about one that isn't in use.
  [[ "$(systemctl show -P LoadState "${unit/@./@lockdown.}")" == masked ]] || fail "$unit can still be started"
done

# Anything else that runs as root, or that this user can connect to, is unknown.
unexpected=()
running="$(systemctl list-units --all --full --plain --no-legend --type=service,timer)" || fail "could not list the services that still run"
# Services of another user can have root processes too. The slashes keep one unit's name
# from matching the end of another's.
root_groups="$(ps -ww -eo euid=,cgroup= | awk '$1 == 0 { print $2 "/" }')" || fail "could not list the root processes"
[[ "$running" == *systemd-journald.service* && "$root_groups" == */systemd-journald.service/* ]] || fail "could not list the services that still run"
while read -r unit _ state sub _; do
  [[ "$state" != inactive && "$state" != failed ]] || continue
  ! matches "$unit" "${allowed_services[@]}" || continue
  if [[ "$unit" == *.service && "$root_groups" != *"/$unit/"* ]]; then
    # A service that did its work at boot counts as active, but nothing runs.
    [[ "$sub" != exited ]] || continue
    user="$(systemctl show -P User "$unit")" || fail "could not find the user of $unit"
    [[ -z "$user" || "$user" == root || "$user" == 0 ]] || continue
  fi
  unexpected+=("$unit")
done <<<"$running"
# Root lists the sockets, because the user can't look into every folder. The user then
# tests each one, which covers modes, groups, ACLs and the folders above it. A name can have
# spaces and line breaks, so a null character ends each one.
mapfile -d '' sockets < <(as_root /usr/bin/find /run -ignore_readdir_race -type s -print0)
wait "$!" || fail "could not list the sockets in /run"
[[ " ${sockets[*]} " == *" /run/dbus/system_bus_socket "* ]] || fail "could not list the sockets in /run"
for socket in "${sockets[@]}"; do
  [[ -w "$socket" ]] || continue
  ! is_allowed_socket "$socket" || continue
  # The user's own services have their sockets here. Another user's socket doesn't belong here.
  [[ "$socket" != "/run/user/$UID/"* || ! -O "$socket" ]] || continue
  unexpected+=("${socket//$'\n'/\\n}")
done
if ((${#unexpected[@]})); then
  names="$(printf ', %s' "${unexpected[@]}")"
  fail "there are root services, timers or open sockets that the lockdown doesn't know: ${names:2}"
fi

# Root lists the user's rules, because a failed listing by the user proves nothing.
# shellcheck disable=SC2016 # bash -c expands it
rules="$(as_root /usr/bin/bash -c '/usr/bin/truncate -s 0 /etc/sudoers.d/runner; /usr/bin/sudo -n -l -U "$1"' _ "$(id -un)" 2>&1)" || true
[[ "$rules" == *"is not allowed to run sudo"* ]] || fail "sudo still works"

echo "Runner locked down: process memory, core dumps, .NET diagnostics, container daemons, unneeded root services, write access to the runner's program files and to system folders, root rights of the FUSE mount programs, and sudo are closed."
