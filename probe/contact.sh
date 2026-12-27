#!/usr/bin/env bash
# Contacts a different public host with each tool, so each shows up under its own name.
set -uo pipefail
cd "$(dirname "$0")" || exit 1
source ./common.sh
PROBE=contact
try() { if timeout 20 "${@:2}" >/dev/null 2>&1; then r "$1" "done"; else r "$1" "failed, exit $?"; fi; }
server="$(resolvectl dns | grep -oE '([0-9]+\.){3}[0-9]+' | head -1)"
try "curl: example.com" curl -sS https://example.com
try "python: pypi.org" /usr/bin/python3 -c 'import urllib.request; urllib.request.urlopen("https://pypi.org/simple/pip/", timeout=10)'
try "node dns.lookup: nodejs.org" node -e 'require("https").get("https://nodejs.org/dist/index.json", r => { r.resume(); r.on("end", () => process.exit(0)) })'
try "node dns.resolve: registry.npmjs.org" node -e 'require("dns").promises.resolve4("registry.npmjs.org").then(a => require("net").connect(443, a[0], () => process.exit(0)))'
try "git: gitlab.com" git ls-remote https://gitlab.com/gitlab-org/gitlab-test.git HEAD
try "dig at the cloud's DNS server: www.w3.org" dig +short +time=3 "@$server" www.w3.org
try "DNS over HTTPS: www.ietf.org" curl -sS -H 'accept: application/dns-json' 'https://1.1.1.1/dns-query?name=www.ietf.org'
try "UDP: 192.0.2.1 port 9999" bash -c 'echo probe >/dev/udp/192.0.2.1/9999'
try "IPv6 test peer" curl -sS 'http://[fd00:99::2]:8080/'
try "IPv6 without a route" curl -sS --max-time 4 'https://[2606:4700:4700::1111]/'
# The job's user may not read or change the table.
r "sudo" "$(sudo -n true 2>/dev/null && echo open || echo closed)"
if out="$(nft list ruleset 2>&1)"; then r "user lists the rules" ALLOWED; else r "user lists the rules" "refused: $(head -1 <<<"$out")"; fi
if out="$(nft delete table inet probe 2>&1)"; then r "user deletes the table" ALLOWED; else r "user deletes the table" "refused: $(head -1 <<<"$out")"; fi
sleep 3
