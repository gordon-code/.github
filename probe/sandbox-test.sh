#!/usr/bin/env bash
# Runs the same checks outside and inside our sandbox. Usage: sandbox-test.sh outside|inside
# Uses only a marker process and marker files of its own. The runner's processes are not touched.
set -uo pipefail
cd "$(dirname "$0")" || exit 1
source ./common.sh
where="$1"
PROBE="sandbox-$where"
marker="$(<"$GITHUB_WORKSPACE/marker.pid")"
can() { if "${@:2}" >/dev/null 2>&1; then r "$1" yes; else r "$1" "no: $("${@:2}" 2>&1 | tail -1 | cut -c1-160)"; fi; }

# 1. Reading another process of the same user.
can "read the marker's environment" bash -c "tr '\0' '\n' </proc/$marker/environ | grep -q BUILDS_PROBE_MARKER"
can "list the marker's open files by number" ls "/proc/$marker/fd/"
can "read the marker's open file through /proc" grep -q made-up "/proc/$marker/fd/9"
can "see where the marker's open file is" readlink "/proc/$marker/fd/9"
can "read that file directly" grep -q made-up "$HOME/probe-private.txt"
r "ptrace_scope" "$(</proc/sys/kernel/yama/ptrace_scope) (3 closes process memory for everyone)"

# 2. Writing outside the checkout, and signals.
name="probe-$where-$$"
for dir in "$RUNNER_TEMP" "$RUNNER_WORKSPACE" "$HOME" "$PROBE_ACTIONS" "$PROBE_RUNNER" "$PROBE_COMMANDS" /usr/share /opt /var/tmp /dev/shm; do
  can "create a file in ${dir/#$HOME/\~}" bash -c "touch '$dir/$name' && rm '$dir/$name'"
done
can "create a file in the checkout" bash -c "touch '$GITHUB_WORKSPACE/$name' && rm '$GITHUB_WORKSPACE/$name'"
can "create a file in TMPDIR" bash -c 'f="$(mktemp)" && rm "$f"'
can "signal the marker" kill -0 "$marker"
can "write to the wrapper" bash -c ': >>/usr/local/bin/probe-sandbox'
r "token variables here" "$(env | cut -d= -f1 | grep -cE '^(ACTIONS_ID_TOKEN|ACTIONS_RUNTIME_TOKEN|GITHUB_ENV)') "

# 3. Local services that run a program for their caller. Each only creates a marker file.
out="$HOME/way-out-$where"
mkdir -p "$out" 2>/dev/null
runtime="/run/user/$(id -u)"
export XDG_RUNTIME_DIR="$runtime" DBUS_SESSION_BUS_ADDRESS="unix:path=$runtime/bus"
can "systemctl --user answers" timeout 10 systemctl --user show -P Version
can "systemd-run --user" timeout 10 systemd-run --user --wait -q /usr/bin/touch "$out/systemd-run"
can "busctl --user answers" timeout 10 busctl --user list --no-pager
printf '* * * * * /usr/bin/touch %s/crontab\n' "$out" >"${TMPDIR:-/tmp}/probe-cron"
can "crontab" crontab "${TMPDIR:-/tmp}/probe-cron"
can "ssh to this machine" timeout 10 ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null localhost true
r "at" "$(command -v at || echo 'not installed')"
# State only: who may start a system service through the system bus.
r "polkit for system services" "$(pkaction --verbose --action-id org.freedesktop.systemd1.manage-units 2>&1 | grep implicit | tr -s ' ' | tr '\n' ';')"

echo "::group::Socket files this user may write to"
ss -Hxl | awk '{print $5}' | grep '^/' | sort -u | while read -r file; do [[ -w "$file" ]] && echo "SOCKET|$where|$(stat -c '%U %a' "$file")|$file"; done
echo "::endgroup::"
r "TCP listeners" "$(ss -Hltn | awk '{print $4}' | sort -u | tr '\n' ' ')"
exit 0
