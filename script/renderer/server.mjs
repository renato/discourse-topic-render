// Renders routes for the Ruby side, one request per line, until stdin closes or it sits idle.
import { createHash } from "node:crypto";
import {
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { basename, dirname, join } from "node:path";
import { createInterface } from "node:readline";
import { setTimeout as sleep } from "node:timers/promises";
import vm from "node:vm";

const [workerPath, idleSeconds, deadlineSeconds] = process.argv.slice(2);
const source = readFileSync(workerPath, "utf8");
// V8 accepts compiled code for any script of the same length, so the name carries the content.
const cacheName = `${basename(workerPath)}.${createHash("sha256").update(source).digest("hex").slice(0, 16)}.cache`;
const cachePath = join(dirname(workerPath), cacheName);
let cachedData;
try {
  cachedData = readFileSync(cachePath);
} catch {}
// Contexts share the compiled script, so later renders skip most compilation.
const worker = new vm.Script(source, { filename: "worker.js", cachedData });
let cacheSaved = !!cachedData && !worker.cachedDataRejected;
let idle;

// Saved after a render, so the next process also skips compiling what that render needed.
function saveCache() {
  cacheSaved = true;
  try {
    const temporary = `${cachePath}.${process.pid}`;
    writeFileSync(temporary, worker.createCachedData());
    renameSync(temporary, cachePath);
    for (const name of readdirSync(dirname(workerPath))) {
      if (
        name !== cacheName &&
        name.startsWith(`${basename(workerPath)}.`) &&
        name.endsWith(".cache")
      ) {
        rmSync(join(dirname(workerPath), name), { force: true });
      }
    }
  } catch {}
}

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
    if (!cacheSaved) {
      saveCache();
    }
  } catch (error) {
    response = { error: String(error?.stack || error) };
  }
  process.stdout.write(JSON.stringify(response) + "\n");
  waitForWork();
}
process.exit(0);
