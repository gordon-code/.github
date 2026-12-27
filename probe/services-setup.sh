#!/usr/bin/env bash
# Prepares running service containers for the lockdown, which stops Docker. LOG_READER=yes|no
set -euo pipefail
cd "$(dirname "$0")"
source ./common.sh
PROBE=services
facts
start=$(ms)
containers="$RUNNER_TEMP/containers.json"
[[ -f /etc/docker/daemon.json ]] || echo '{}' | sudo tee /etc/docker/daemon.json >/dev/null
sudo jq '. + {"live-restore": true}' /etc/docker/daemon.json >"$RUNNER_TEMP/daemon.json"
sudo install -m 0644 "$RUNNER_TEMP/daemon.json" /etc/docker/daemon.json
sudo systemctl reload docker
for _ in $(seq 50); do
  [[ "$(docker info -f '{{.LiveRestoreEnabled}}')" == true ]] && break
  sleep 0.1
done
r live_restore "$(docker info -f '{{.LiveRestoreEnabled}}'), daemon.json $(jq -c . /etc/docker/daemon.json)"
docker ps --no-trunc --format '{{.ID}}' | while read -r id; do
  docker inspect "$id" | jq -c '.[0] | {id: .Id, image: .Config.Image, pid: .State.Pid, ip: ([.NetworkSettings.Networks[].IPAddress][0]), ports: .NetworkSettings.Ports, aliases: ([.NetworkSettings.Networks[].Aliases][0])}'
done >"$containers"
r containers "$(jq -c 'del(.id)' "$containers" | tr '\n' ' ')"
r docker_proxy_before "$(pgrep -cx docker-proxy || true) processes"
mapfile -t ids < <(jq -r .id "$containers")
for id in "${ids[@]}"; do
  r "log pipes ${id:0:12}" "$(sudo find /run/docker /run/containerd -path "*$id*" -type p -printf '%p %M; ' 2>/dev/null)"
done
# A name lookup between containers, while Docker still runs.
redis_name="$(jq -r 'select(.image | test("redis")) | .aliases[0]' "$containers")"
r "name lookup between containers, before" "$(docker exec "$(jq -r 'select(.image | test("postgres")) | .id' "$containers")" getent hosts "$redis_name" 2>&1 | head -1)"

sudo install -d -m 0755 /run/builds-probe
sudo install -m 0644 log-reader.py forward.sh /run/builds-probe/
if [[ "${LOG_READER:-yes}" == yes ]]; then
  sudo systemd-run -q --unit=probe-log-reader /usr/bin/python3 -I /run/builds-probe/log-reader.py "${ids[@]}"
fi
jq -r '. as $c | .ports | to_entries[] | select(.value) | "\(.value[0].HostPort) \($c.ip):\(.key | split("/")[0])"' "$containers" | sort -u | while read -r port target; do
  r forward "$port to $target"
  sudo systemd-run -q --unit="probe-wait-$port" /usr/bin/bash /run/builds-probe/forward.sh "$port" "$target"
done
r prepare_ms "$(($(ms) - start))"
