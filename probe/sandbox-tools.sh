#!/usr/bin/env bash
# Runs public builds inside the sandbox, first with nothing extra and then with the folders we expect each tool to need.
set -uo pipefail
cd "$(dirname "$0")" || exit 1
source ./common.sh
PROBE=tools
projects="$GITHUB_WORKSPACE/projects"

sandboxed() { # label, folder, script, then the wrapper's options
  local label="$1" folder="$2" script="$RUNNER_TEMP/tool.sh" start since log="$RUNNER_TEMP/tool.log"
  printf 'cd %q\n%s\n' "$folder" "$3" >"$script"
  since="$(date '+%Y-%m-%d %H:%M:%S')"
  start=$(ms)
  if timeout 240 /usr/local/bin/probe-sandbox "${@:4}" "$script" >"$log" 2>&1; then
    r "$label" "WORKS in $(($(ms) - start)) ms, options: ${*:4}"
  else
    r "$label" "FAILS, options: ${*:4}: $(grep -iE 'error|denied|cannot|fatal|failed' "$log" | head -4 | tr '\n' ';' | cut -c1-500)"
  fi
  r "$label, refused paths" "$(journalctl -k --since "$since" --no-pager -o cat 2>/dev/null | grep -oE 'domain=\S+ blockers=\S+ path="[^"]*"' | sed -E 's/domain=\S+ //' | sort | uniq -c | sort -rn | head -12 | tr -s ' ' | tr '\n' ';')"
}

sandboxed "start of the wrapper only" "$projects" true
sandboxed "npm ci, nothing extra" "$projects/npm" 'npm ci'
sandboxed "npm ci" "$projects/npm" 'rm -rf node_modules; npm ci && npm --version' --write ~/.npm
sandboxed "pnpm install, nothing extra" "$projects/pnpm" 'pnpm install --frozen-lockfile'
sandboxed "pnpm install" "$projects/pnpm" 'pnpm install --frozen-lockfile' --write ~/.local/share/pnpm --write ~/.cache/pnpm --write ~/.local/state/pnpm
sandboxed "uv sync, nothing extra" "$projects/uv" 'uv sync'
sandboxed "uv sync" "$projects/uv" 'uv sync' --write ~/.cache/uv --write ~/.local/share/uv
sandboxed "cargo build, nothing extra" "$projects/cargo" 'cargo build -q'
sandboxed "cargo build" "$projects/cargo" 'cargo build -q' --read ~/.rustup --read ~/.cargo/bin --write ~/.cargo/registry --write ~/.cargo/git
sandboxed "git status, no saved login" "$GITHUB_WORKSPACE" 'git status --short | wc -l'
sandboxed "git status, login saved by checkout v7" "$GITHUB_WORKSPACE/checkout-v7" 'git status --short | wc -l'
sandboxed "git status, login saved by checkout v5" "$GITHUB_WORKSPACE/checkout-v5" 'git status --short | wc -l'
sandboxed "checkout v5: saved login readable inside" "$GITHUB_WORKSPACE/checkout-v5" 'grep -q extraheader .git/config'
sandboxed "checkout v7: saved login readable inside" "$GITHUB_WORKSPACE/checkout-v7" 'grep -q extraheader .git/config'
if command -v nix >/dev/null; then
  nix='nix-build --no-out-link -E "derivation { name = \"probe-$RANDOM\"; system = builtins.currentSystem; builder = \"/bin/sh\"; args = [\"-c\" \"echo hello > \$out\"]; }"'
  r "nix daemon" "$(systemctl is-active nix-daemon.socket nix-daemon.service | tr '\n' ' '), socket $(stat -c '%A %U' /nix/var/nix/daemon-socket/socket 2>&1)"
  sandboxed "nix build, nothing extra" "$projects" "$nix"
  sandboxed "nix build" "$projects" "$nix" --read /nix --read /var/lib/nix --write ~/.cache/nix --write ~/.local/state/nix
fi
exit 0
