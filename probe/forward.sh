#!/usr/bin/env bash
# Root service: waits until Docker has let go of a port, then forwards it. Usage: forward.sh <port> <address:port>
set -u
port="$1" target="$2"
for _ in $(seq 600); do
  pgrep -x dockerd >/dev/null || pgrep -x docker-proxy >/dev/null || break
  sleep 0.1
done
# Long enough for the test to see the port without a forward first.
sleep 25
exec systemd-run -q --unit="probe-forward-$port" --socket-property=ListenStream="127.0.0.1:$port" \
  -p DynamicUser=yes -p NoNewPrivileges=yes /usr/lib/systemd/systemd-socket-proxyd "$target"
