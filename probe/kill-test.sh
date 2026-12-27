#!/usr/bin/env bash
# Looks up a listed and an unlisted name every 2 seconds while a timer set before the lockdown kills the filter.
set -uo pipefail
cd "$(dirname "$0")" || exit 1
source ./common.sh
PROBE="kill"
state=""
for _ in $(seq 40); do
  listed="$(timeout 10 resolvectl query --cache=no --legend=no -4 api.github.com >/dev/null 2>&1 && echo works || echo fails)"
  unlisted="$(timeout 10 resolvectl query --cache=no --legend=no -4 www.kernel.org >/dev/null 2>&1 && echo WORKS || echo fails)"
  now="listed $listed, unlisted $unlisted, filter $(systemctl is-active probe-filter.service)"
  [[ "$now" == "$state" ]] || r "$(date -u +%T)" "$now"
  state="$now"
  sleep 2
done
grep STARTED /run/builds-probe-filter/filter.log
