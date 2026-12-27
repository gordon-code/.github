const { execFileSync } = require("node:child_process");
const { join } = require("node:path");
const started = Date.now();
const root = (...args) => execFileSync("sudo", args, { stdio: "inherit" });
root("install", "-d", "-m", "0755", "/run/builds-probe");
root("install", "-m", "0644", join(__dirname, "service.py"), "/run/builds-probe/service.py");
root("systemd-run", "-q", "--unit=probe-report", "/usr/bin/python3", "-I", "/run/builds-probe/service.py");
console.log(`RESULT|report|service_start_ms|${Date.now() - started}`);
