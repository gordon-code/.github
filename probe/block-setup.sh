#!/usr/bin/env bash
# Starts the name filter and the firewall. Needs sudo, so it runs before the lockdown.
# WATCHDOG=no leaves GitHub's watchdog host out. ORDER=wrong puts "existing connections" first.
# KILL_AFTER=<seconds> kills the filter then. RESTART=no keeps it down.
set -euo pipefail
cd "$(dirname "$0")"
source ./common.sh
PROBE=block
start=$(ms)
upstream="$(resolvectl dns | grep -v Global | grep -oE '([0-9]+\.){3}[0-9]+' | head -1)"
r upstream "$upstream"
# Some machines keep no lease file, so this reads networkd's log.
dhcp="$(sudo journalctl -b -u systemd-networkd -o cat --no-pager | grep -o 'acquired from [0-9.]*' | tail -1 | cut -d' ' -f3)"
[[ -n "$dhcp" ]]
r dhcp_server "$dhcp"
sudo useradd --system --no-create-home --shell /usr/sbin/nologin probe-filter
uid="$(id -u probe-filter)"
sudo install -d -m 0755 /run/builds-probe
sudo install -d -m 0755 -o probe-filter /run/builds-probe-filter
sudo install -m 0644 filter.py observer.py /run/builds-probe/

{
  printf '%s\n' github.com api.github.com '*.actions.githubusercontent.com' example.com
  cat github-storage.txt
  [[ "${WATCHDOG:-yes}" == no ]] || echo '*.githubapp.com'
} | jq -R . | jq -s --arg up "$upstream" --argjson refusal "${REFUSAL:-5}" '{upstream: $up, refusal: $refusal, allow: .}' | sudo tee /run/builds-probe/filter.json >/dev/null

sudo nft -f - <<'NFT'
table inet lockdown_probe {
  set allowed { type ipv4_addr . inet_service; size 65535; }
  set refused { type uid . ipv4_addr . inet_proto . inet_service; size 500; flags dynamic; }
  set refused6 { type ipv6_addr . inet_proto . inet_service; size 500; flags dynamic; }
}
NFT

restart=on-failure
[[ "${RESTART:-yes}" == yes ]] || restart=no
sudo tee /run/systemd/system/probe-filter.socket >/dev/null <<'UNIT'
[Socket]
ListenDatagram=127.0.0.77:53
ListenStream=127.0.0.77:53
UNIT
sudo tee /run/systemd/system/probe-filter.service >/dev/null <<UNIT
[Unit]
Requires=probe-filter.socket
StartLimitIntervalSec=0
[Service]
User=probe-filter
AmbientCapabilities=CAP_NET_ADMIN
CapabilityBoundingSet=CAP_NET_ADMIN
NoNewPrivileges=yes
Restart=$restart
RestartSec=1
ExecStart=/usr/bin/python3 -I /run/builds-probe/filter.py
UNIT
sudo systemctl daemon-reload
sudo systemctl start probe-filter.socket probe-filter.service
for _ in $(seq 100); do grep -q STARTED /run/builds-probe-filter/filter.log 2>/dev/null && break; sleep 0.1; done
grep -q STARTED /run/builds-probe-filter/filter.log
r filter_ready_ms "$(($(ms) - start))"

worker="$(pgrep -x Runner.Worker)"
listener="$(pgrep -x Runner.Listener)"
runner_connections() { sudo ss -Htnp state established | grep -E "pid=($worker|$listener)," | awk '{print $3" "$4}' | sort || true; }
runner_connections >"$RUNNER_TEMP/before.txt"

# To see whether resolvectl's monitor survives the restart below.
sudo systemd-run -q --unit=probe-monitor -p StandardOutput=file:/run/builds-probe/monitor.json /usr/bin/resolvectl monitor --json=short

# The name of the drop-in has to sort after GitHub's own 90-egress-proxy.conf.
sudo install -d -m 0755 /run/systemd/resolved.conf.d
printf '[Resolve]\nDNS=\nDNS=127.0.0.77\nDomains=~.\n' | sudo tee /run/systemd/resolved.conf.d/99-probe.conf >/dev/null
sudo systemctl restart systemd-resolved
if [[ "$(readlink -f /etc/resolv.conf)" != /run/systemd/resolve/stub-resolv.conf ]]; then
  printf 'nameserver 127.0.0.53\noptions edns0 trust-ad\n' | sudo tee /run/builds-probe/resolv.conf >/dev/null
  sudo mount --bind -o ro /run/builds-probe/resolv.conf /etc/resolv.conf
  r resolv_conf "replaced a plain file"
else
  r resolv_conf "points to the stub"
fi

wrong=""
[[ "${ORDER:-right}" == right ]] || wrong="ct state established counter accept"
sed -e "s/FILTER_UID/$uid/; s/UPSTREAM/$upstream/; s/DHCP_SERVER/$dhcp/; s/WRONG_ORDER/$wrong/" block.nft | sudo nft -f -
r setup_ms "$(($(ms) - start))"
sudo systemd-run -q --unit=probe-observer -p Restart=on-failure /usr/bin/python3 -I /run/builds-probe/observer.py lockdown_probe

sleep 3
runner_connections >"$RUNNER_TEMP/after.txt"
r runner_connections "before $(wc -l <"$RUNNER_TEMP/before.txt"), still open 3 s after the rules $(comm -12 "$RUNNER_TEMP/before.txt" "$RUNNER_TEMP/after.txt" | wc -l)"
monitor_size="$(stat -c %s /run/builds-probe/monitor.json)"
resolvectl query --cache=no example.com >/dev/null 2>&1 || true
sleep 1
r monitor_after_resolved_restart "$(systemctl is-active probe-monitor.service || true), $(($(stat -c %s /run/builds-probe/monitor.json) - monitor_size)) bytes added by a lookup"

if [[ -n "${KILL_AFTER:-}" ]]; then
  if [[ "$restart" == no ]]; then
    sudo systemd-run -q --on-active="$KILL_AFTER" --timer-property=AccuracySec=1s /usr/bin/systemctl stop probe-filter.socket probe-filter.service
  else
    sudo systemd-run -q --on-active="$KILL_AFTER" --timer-property=AccuracySec=1s /usr/bin/systemctl kill -s KILL probe-filter.service
  fi
fi
if [[ "${ROOT_TESTS:-no}" == yes ]]; then
  sudo install -m 0755 root-tests.sh /run/builds-probe/
  sudo systemd-run -q --on-active=45 --timer-property=AccuracySec=1s /usr/bin/bash /run/builds-probe/root-tests.sh
fi
