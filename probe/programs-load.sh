#!/usr/bin/env bash
# Times a public build with and without the recorder, three times each, on two processors.
# Runs without the lockdown, because it starts and stops the recorder. Usage: programs-load.sh npm|cargo|make|burst
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/common.sh"
PROBE="load-$1"
facts
two_cpus
work="$RUNNER_TEMP/load"
mkdir -p "$work"
cd "$work"
case "$1" in
  npm)
    git clone -q --depth 1 --branch v24.7.0 https://github.com/WordPress/gutenberg.git project
    cd project
    r packages "$(jq '.packages | length' package-lock.json)"
    build() { rm -rf node_modules; npm ci --prefer-offline --no-audit --no-fund; }
    ;;
  cargo)
    git clone -q --depth 1 --branch 16.0.0 https://github.com/BurntSushi/ripgrep.git project
    cd project
    cargo fetch -q
    build() { cargo clean -q; cargo build -q --offline; }
    ;;
  make)
    git clone -q --depth 1 --branch v2.56.1 https://github.com/git/git.git project
    cd project
    build() { make -s clean; make -s -j4 NO_CURL=1 NO_EXPAT=1 NO_GETTEXT=1 NO_OPENSSL=1 NO_TCLTK=1 NO_RUST=1; }
    ;;
  burst)
    mkdir project
    cd project
    printf 'all: $(addprefix t,$(shell seq 20000))\nt%%:\n\t@/usr/bin/true\n' >Makefile
    build() { make -s -j4; }
    ;;
esac
warm=$(ms)
build >"$work/build.log" 2>&1 || { tail -30 "$work/build.log"; exit 1; }
r warm_up_ms "$(($(ms) - warm))"
for mode in off on on off off on; do
  [[ "$mode" == off ]] || "$here/recorder-start.sh" 1024
  start=$(ms)
  build >"$work/build.log" 2>&1 || { tail -30 "$work/build.log"; exit 1; }
  r "time_$mode" "$(($(ms) - start)) ms"
  if [[ "$mode" == on ]]; then
    /usr/bin/python3 -I "$here/ask.py" "$1"
    sudo systemctl stop probe-programs
  fi
done
