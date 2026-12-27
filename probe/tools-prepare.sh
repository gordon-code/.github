#!/usr/bin/env bash
# Fetches small public projects and the missing tools, before the lockdown.
set -euo pipefail
projects="$GITHUB_WORKSPACE/projects"
mkdir -p "$projects"
git clone -q --depth 1 --branch v7.0.1 https://github.com/actions/checkout.git "$projects/npm"
git clone -q --depth 1 https://github.com/unjs/ufo.git "$projects/pnpm"
git clone -q --depth 1 https://github.com/pallets/flask.git "$projects/uv"
git clone -q --depth 1 --branch 16.0.0 https://github.com/BurntSushi/ripgrep.git "$projects/cargo"
npm install --global --silent pnpm@10
sudo apt-get update -qq
sudo apt-get install -y -qq nix-bin >/dev/null 2>&1 || echo "nix-bin could not be installed"
mkdir -p ~/.npm ~/.local/share/pnpm ~/.cache/pnpm ~/.local/state/pnpm ~/.cache/uv ~/.local/share/uv ~/.cargo/registry ~/.cargo/git ~/.cache/nix ~/.local/state/nix
