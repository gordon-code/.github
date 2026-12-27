#!/usr/bin/env bash
# After the lockdown, as the job's user: do the containers still run and answer?
set -uo pipefail
cd "$(dirname "$0")" || exit 1
source ./common.sh
PROBE=services
json="$RUNNER_TEMP/containers.json"
export PGPASSWORD=made-up-password PGCONNECT_TIMEOUT=5
pg_ip="$(jq -r 'select(.image | test("postgres")) | .ip' "$json")"
redis_ip="$(jq -r 'select(.image | test("redis")) | .ip' "$json")"
pg() { timeout 15 psql -h "$1" -U postgres -Atc "$2" 2>&1 | tail -1 | cut -c1-150; }
redis() { timeout 5 bash -c 'exec 3<>"/dev/tcp/$0/6379"; echo PING >&3; head -1 <&3' "$1" 2>&1 | tr -d '\r' | tail -1 | cut -c1-150; }
r docker "$(docker ps 2>&1 | head -1)"
while read -r pid image; do
  if [[ -d "/proc/$pid" ]]; then r "same process, $image" "pid $pid still runs, $(<"/proc/$pid/comm")"; else r "same process, $image" "pid $pid is GONE"; fi
done < <(jq -r '"\(.pid) \(.image)"' "$json")
r docker_proxy_after "$(pgrep -cx docker-proxy || true) processes"
r "postgres by its own address" "$(pg "$pg_ip" 'select 1+1')"
r "redis by its own address" "$(redis "$redis_ip")"
r "postgres on localhost, no forward yet" "$(pg 127.0.0.1 'select 1+1')"
r "redis on localhost, no forward yet" "$(redis 127.0.0.1)"
sleep 40
r "postgres on localhost, socket-proxyd" "$(pg 127.0.0.1 'select 1+1')"
r "redis on localhost, socket-proxyd" "$(redis 127.0.0.1)"
r "forwards run as" "$(pgrep -f systemd-socket-proxyd | xargs -r ps -o user=,args= -p | tr '\n' ';')"
# Each failed statement logs about 1 kB, so 600 of them is far more than a pipe holds.
long="$(printf 'x%.0s' $(seq 900))"
start=$(ms)
for i in $(seq 600); do echo "select no_such_function('$i $long');"; done | timeout 60 psql -h "$pg_ip" -U postgres -f - >/dev/null 2>&1
r "600 failing statements" "exit $? after $(($(ms) - start)) ms (124 means it stalled)"
r "postgres after the errors" "[$(pg "$pg_ip" 'select 2+2')] (empty means no answer)"
r "log reader" "$(systemctl is-active probe-log-reader) $(systemctl show probe-log-reader -p MemoryPeak,CPUUsageNSec | tr '\n' ' ')"
r "log reader output" "$(journalctl -u probe-log-reader --no-pager -o cat 2>&1 | tail -8 | tr '\n' ';')"
# State only: who may open these sockets.
for file in /run/containerd/containerd.sock /run/containerd/containerd.sock.ttrpc /run/docker.sock; do
  r "socket $file" "$(stat -c '%A %U:%G' "$file" 2>&1)"
done
