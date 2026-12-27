#!/usr/bin/env bash
# npm outside and inside the sandbox for comparison, and a Nix build through the Nix daemon.
set -uo pipefail
cd "$(dirname "$0")" || exit 1
source ./common.sh
PROBE=tools2
projects="$GITHUB_WORKSPACE/projects"
timed() {
  local start log="$RUNNER_TEMP/tool.log"
  start=$(ms)
  if timeout 240 "${@:2}" >"$log" 2>&1; then
    r "$1" "WORKS in $(($(ms) - start)) ms, last line: $(tail -1 "$log" | cut -c1-150)"
  else
    r "$1" "FAILS after $(($(ms) - start)) ms: $(tail -3 "$log" | tr '\n' ';' | cut -c1-400)"
  fi
}
wrapper=/usr/local/bin/probe-sandbox
printf 'cd %q\nrm -rf node_modules\nnpm ci\n' "$projects/npm" >"$RUNNER_TEMP/npm.sh"
timed "npm ci outside, first" bash -e "$RUNNER_TEMP/npm.sh"
timed "npm ci inside" "$wrapper" --write ~/.npm "$RUNNER_TEMP/npm.sh"
timed "npm ci outside, again" bash -e "$RUNNER_TEMP/npm.sh"
timed "npm ci inside, again" "$wrapper" --write ~/.npm "$RUNNER_TEMP/npm.sh"

# The builder prints who it runs as.
cat >"$RUNNER_TEMP/nix.sh" <<'EOF'
nix-build --no-out-link -E 'derivation { name = "probe"; stamp = builtins.currentTime; system = builtins.currentSystem; builder = "/bin/sh"; args = [ "-c" "echo builder ran >$out" ]; }'
EOF
r "nix" "$(nix --version 2>&1), daemon $(systemctl is-active nix-daemon.service nix-daemon.socket | tr '\n' ' '), socket $(stat -c '%a %U' /nix/var/nix/daemon-socket/socket 2>&1)"
timed "nix build outside" bash -e "$RUNNER_TEMP/nix.sh"
timed "nix build inside" "$wrapper" --read /nix --write ~/.cache/nix --write ~/.local/state/nix "$RUNNER_TEMP/nix.sh"
