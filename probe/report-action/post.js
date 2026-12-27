const { execFileSync } = require("node:child_process");
const { appendFileSync } = require("node:fs");
const { connect } = require("node:net");
const started = Date.now();
let sudo = "closed";
try {
  execFileSync("sudo", ["-n", "true"], { stdio: "ignore" });
  sudo = "open";
} catch {}
console.log(`RESULT|report|sudo_in_end_step|${sudo}`);
let text = "";
const socket = connect("/run/builds-probe/report.sock");
socket.setTimeout(10000, () => {
  console.log("RESULT|report|answer|TIMEOUT");
  socket.destroy();
});
socket.on("data", (data) => { text += data; });
socket.on("error", (error) => console.log(`RESULT|report|answer|ERROR ${error.code}`));
socket.on("end", () => {
  const report = JSON.parse(text);
  console.log(`RESULT|report|answer|uid ${report.uid}, ${Date.now() - started} ms, memory ${report.memory_kb} kB`);
  console.log(`RESULT|report|masked_value|${report.value}`);
  appendFileSync(process.env.GITHUB_STEP_SUMMARY, `## Report probe\n\nThe root service answered as uid ${report.uid}. Made-up value: ${report.value}\n`);
  console.log("RESULT|report|summary|written");
});
