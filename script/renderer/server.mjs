// Renders routes for the Ruby side, one request per line, until stdin closes or it sits idle.
import { readFileSync } from "node:fs";
import { createInterface } from "node:readline";
import { setTimeout as sleep } from "node:timers/promises";
import vm from "node:vm";

const [workerPath, idleSeconds, deadlineSeconds] = process.argv.slice(2);
// Contexts share the compiled script, so later renders skip most compilation.
const worker = new vm.Script(readFileSync(workerPath, "utf8"), {
  filename: "worker.js",
});
let idle;

function waitForWork() {
  clearTimeout(idle);
  idle = setTimeout(() => process.exit(0), Number(idleSeconds) * 1000);
}

async function render({ html, url, route, viewport }) {
  const page = vm.createContext({});
  worker.runInContext(page);
  page.initializeDOMRuntime();
  page.boot(html, url, viewport);
  const deadline = Date.now() + Number(deadlineSeconds) * 1000;
  while (!page.tick(route)) {
    if (Date.now() > deadline) {
      throw new Error("render deadline");
    }
    await sleep(1);
  }
  return page.serializeRoute(route);
}

waitForWork();
for await (const line of createInterface({ input: process.stdin })) {
  clearTimeout(idle);
  let response;
  try {
    response = { entry: await render(JSON.parse(line)) };
  } catch (error) {
    response = { error: String(error?.stack || error) };
  }
  process.stdout.write(JSON.stringify(response) + "\n");
  waitForWork();
}
process.exit(0);
