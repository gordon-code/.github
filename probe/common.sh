# shellcheck shell=bash
# Sourced by every probe. Prints one line per fact, so results can be searched in the logs.
r() { printf 'RESULT|%s|%s|%s\n' "${PROBE:-recon}" "$1" "${*:2}"; }

cloud() {
  local vendor
  vendor="$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null || true)"
  case "$vendor" in
    *Microsoft*) echo azure ;;
    *Amazon*) echo aws ;;
    *) echo "unknown($vendor)" ;;
  esac
}

facts() {
  r cloud "$(cloud)"
  r kernel "$(uname -r)"
  r kernel_lockdown "$(sudo -n cat /sys/kernel/security/lockdown 2>/dev/null || cat /sys/kernel/security/lockdown 2>&1 || true)"
  r run_mount "$(findmnt -no OPTIONS /run)"
  r image "$ImageOS $ImageVersion"
  r cpus "$(nproc) mem_kb $(awk '/MemTotal/{print $2}' /proc/meminfo)"
}

# Processors 2 and up are switched off, to match a private runner.
two_cpus() {
  local f
  for f in /sys/devices/system/cpu/cpu[2-9]*/online; do
    [[ -e "$f" ]] && echo 0 | sudo tee "$f" >/dev/null 2>&1
  done
  r two_cpus "$(nproc) online $(cat /sys/devices/system/cpu/online)"
}

ms() { date +%s%3N; }
