#!/usr/bin/env bash
# Starts the recorder of addresses and names. Needs sudo, so it runs before the lockdown.
set -euo pipefail
cd "$(dirname "$0")"
source ./common.sh
PROBE=observe
start=$(ms)
sudo install -d -m 0755 /run/builds-probe
sudo install -m 0644 observer.py /run/builds-probe/
sudo nft -f observe.nft
sudo systemd-run -q --unit=probe-observer -p Restart=on-failure /usr/bin/python3 -I /run/builds-probe/observer.py probe
# resolvectl's own monitor, to compare with what the packets show.
sudo systemd-run -q --unit=probe-monitor -p StandardOutput=file:/run/builds-probe/monitor.json /usr/bin/resolvectl monitor --json=short
for _ in $(seq 100); do [[ -s /run/builds-probe/nft.json ]] && break; sleep 0.1; done
[[ -s /run/builds-probe/nft.json ]]
r setup_ms "$(($(ms) - start))"
r resolv_conf "$(readlink /etc/resolv.conf || echo 'a plain file') $(grep ^nameserver /etc/resolv.conf | tr '\n' ' ')"
r egress_services "$(systemctl is-active egress-dns-resolver egress-outbound-proxy | tr '\n' ' ')"
