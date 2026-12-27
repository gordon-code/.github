#!/usr/bin/env bash
# A local IPv6 test peer: a network namespace with a small web server that serves an empty folder.
set -euo pipefail
sudo ip netns add peer
sudo ip link add probe0 type veth peer name probe1 netns peer
sudo ip addr add fd00:99::1/64 dev probe0 nodad
sudo ip link set probe0 up
sudo ip netns exec peer ip addr add fd00:99::2/64 dev probe1 nodad
sudo ip netns exec peer ip link set probe1 up
sudo install -d -m 0755 /run/builds-probe-empty
sudo systemd-run -q --unit=probe-peer -p NetworkNamespacePath=/run/netns/peer -p User=nobody \
  /usr/bin/python3 -I -m http.server --bind fd00:99::2 --directory /run/builds-probe-empty 8080
for _ in $(seq 50); do
  curl -sf --max-time 1 -o /dev/null 'http://[fd00:99::2]:8080/' && exit 0
  sleep 0.1
done
echo "::error::the IPv6 peer does not answer"
sudo systemctl status probe-peer --no-pager
exit 1
