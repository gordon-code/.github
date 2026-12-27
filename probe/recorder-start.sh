#!/usr/bin/env bash
# Starts the program recorder. Usage: recorder-start.sh [buffer size in kB per processor]
set -euo pipefail
cd "$(dirname "$0")"
sudo install -d -m 0755 /run/builds-probe
sudo install -m 0644 recorder.py /run/builds-probe/recorder.py
sudo rm -f /run/builds-probe/programs.sock
sudo systemd-run -q --collect --unit=probe-programs /usr/bin/python3 -I /run/builds-probe/recorder.py "${1:-1024}"
for _ in $(seq 100); do
  [[ -S /run/builds-probe/programs.sock ]] && exit 0
  sleep 0.05
done
sudo journalctl -u probe-programs --no-pager | tail -20
exit 1
