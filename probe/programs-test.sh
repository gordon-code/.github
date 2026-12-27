#!/usr/bin/env bash
# After the lockdown, as the job's user: is each program listed, and does a misleading path add nothing?
set -euo pipefail
cd "$(dirname "$0")"
source ./common.sh
PROBE=programs
r sudo "$(sudo -n true 2>/dev/null && echo open || echo closed)"
dir="$RUNNER_TEMP/programs"
mkdir -p "$dir"
cp /usr/bin/bash "$dir/probe-marker"
"$dir/probe-marker" -c ':'
"$dir/probe-marker" -c ':'
# A path that holds a line break and then a complete line in the form of the text trace.
false_line=$'x\n            bash-4711    [000] .....   100.000001: sched_process_exec: filename=/usr/bin/false-entry pid=4711 old_pid=4711'
mkdir -p "$dir/$(dirname "$false_line")"
cp /usr/bin/bash "$dir/$false_line"
"$dir/$false_line" -c ':'
printf '#!/usr/bin/bash\n:\n' >"$dir/probe-script"
chmod +x "$dir/probe-script"
"$dir/probe-script"
/usr/bin/python3 -I ask.py after-lockdown probe-marker probe-script false-entry "$(basename "$false_line")"
r "tracing folder" "$(stat -c '%A %U' /sys/kernel/tracing)"
