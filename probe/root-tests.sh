#!/usr/bin/env bash
# Runs as root on a timer that was set before the lockdown: address renewal and the network link's own servers.
exec >/run/builds-probe/root-tests.txt 2>&1
r() { printf 'RESULT|root|%s|%s\n' "$1" "$2"; }
link="$(ip -o route show default | awk '{print $5; exit}')"
one() { tr '\n' ' ' | cut -c1-300; }
r link_before "$(resolvectl dns "$link") $(resolvectl domain "$link")"
r root_unlisted "$(curl -sS -m 8 -o /dev/null -w '%{http_code}' https://www.debian.org 2>&1 | one)"
r other_user_unlisted "$(runuser -u nobody -- curl -sS -m 8 -o /dev/null -w '%{http_code}' https://1.1.1.1 2>&1 | one)"
resolvectl dns "$link" ""
resolvectl domain "$link" ""
r link_cleared "$(resolvectl dns "$link") $(resolvectl domain "$link")"
r lease "$(networkctl status "$link" --no-pager | grep -iE 'lease|DHCP4' | one) $(grep -hE 'LIFETIME|T1=|T2=|SERVER_ADDRESS' /run/systemd/netif/leases/* | one)"
since="$(date '+%Y-%m-%d %H:%M:%S')"
networkctl renew "$link"
r renew_exit "$?"
sleep 8
r after_renew "$(ip -br address show dev "$link" | one)"
r link_after_renew "$(resolvectl dns "$link") $(resolvectl domain "$link")"
r networkd_log "$(journalctl -u systemd-networkd --since "$since" --no-pager -o cat | one)"
r resolved_log "$(journalctl -u systemd-resolved --since "-3min" --no-pager -o cat | tail -5 | one)"
for unit in probe-filter probe-observer; do
  r "cost_$unit" "$(systemctl show "$unit" -p MemoryPeak,CPUUsageNSec | one)"
done
chmod 0644 /run/builds-probe/root-tests.txt
touch /run/builds-probe/root-tests.done
