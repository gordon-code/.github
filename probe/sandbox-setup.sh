#!/usr/bin/env bash
# Installs the sandbox wrapper before the lockdown. CLOSE_SESSION=yes also stops the job user's systemd session.
set -euo pipefail
cd "$(dirname "$0")"
source ./common.sh
PROBE=sandbox
facts
start=$(ms)
sudo install -m 0755 -o root -g root sandbox.py /usr/local/bin/probe-sandbox
r "wrapper before the lockdown" "$(stat -c '%A %U' /usr/local/bin/probe-sandbox), folder $(stat -c '%A %U' /usr/local/bin)"
if [[ "${CLOSE_SESSION:-yes}" == yes ]]; then
  uid="$(id -u)"
  sudo loginctl disable-linger "$USER"
  sudo systemctl mask --runtime "user@$uid.service"
  sudo systemctl stop "user@$uid.service" "user-runtime-dir@$uid.service"
  r "user session" "$(systemctl is-active "user@$uid.service" || true), $(systemctl is-enabled "user@$uid.service" 2>&1 || true)"
fi
r setup_ms "$(($(ms) - start))"
# Lets the kernel log what the sandbox refuses, to find the folders each tool needs.
sudo /usr/bin/python3 -I audit-on.py
# The folder for marker files from inside, so that a refusal is not only a missing folder.
mkdir -p "$HOME/way-out-inside"
# A process outside the sandbox with a made-up marker in its environment.
echo "made-up" >"$HOME/probe-private.txt"
BUILDS_PROBE_MARKER=made-up nohup sleep 3000 9<"$HOME/probe-private.txt" >/dev/null 2>&1 &
echo "$!" >"$GITHUB_WORKSPACE/marker.pid"
