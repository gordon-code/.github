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
  /usr/bin/find /usr/bin/mount /usr/bin/sudo /usr/bin/systemctl /usr/bin/true
  /usr/bin/truncate /usr/sbin/sysctl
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

# Root lists the user's rules, because a failed listing by the user proves nothing.
# shellcheck disable=SC2016 # bash -c expands it
rules="$(as_root /usr/bin/bash -c '/usr/bin/truncate -s 0 /etc/sudoers.d/runner; /usr/bin/sudo -n -l -U "$1"' _ "$(id -un)" 2>&1)" || true
[[ "$rules" == *"is not allowed to run sudo"* ]] || fail "sudo still works"

echo "Runner locked down: process memory, core dumps, .NET diagnostics, container daemons, write access to the runner's program files and to system folders, root rights of the FUSE mount programs, and sudo are closed."
