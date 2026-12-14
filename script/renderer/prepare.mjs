import { readFile, writeFile } from "node:fs/promises";
import { createInterface } from "node:readline";
import { dirname, join } from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";
import { parseHTML } from "linkedom";
import { build, transform } from "esbuild";
import { init, parse } from "es-module-lexer";

const [input, documentURL, output] = process.argv.slice(2);
if (!output) {
  throw new Error("Expected HTML file, canonical document URL, and output file");
}
const require = createRequire(import.meta.url);
const here = dirname(fileURLToPath(import.meta.url));
const { document } = parseHTML(await readFile(input, "utf8"));
const imports = JSON.parse(document.querySelector('script[type="importmap"]').textContent).imports;
const setup = document.querySelector("#data-discourse-setup").dataset;
const base = setup.baseUri || "";
const origin = new URL(documentURL).origin;
const cdn = setup.cdn?.replace(/\/$/, "");
// Assets keep the URLs the document uses; the site serves the same paths a CDN mirrors.
const assetURL = (path) => (cdn || origin) + base + path;
const siteURL = (url) => (cdn && url.startsWith(cdn + "/") ? origin + url.slice(cdn.length) : url);
const urlOf = (path, ref = documentURL) => new URL(path, ref).href;
const sprite = setup.svgSpritePath;
const responses = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
const modules = new Set();
const classics = new Set();
for (const el of document.querySelectorAll("script[src]")) {
  const url = urlOf(el.getAttribute("src"));
  const file = new URL(url).pathname.split("/").pop();
  if (
    !siteURL(url).startsWith(origin + base + "/") ||
    /^(browser-detect|browser-update|google-universal-analytics|google-tag-manager)/.test(file)
  )
    continue;
  (el.type === "module" ? modules : classics).add(url);
}
for (const el of document.querySelectorAll("link[rel=modulepreload]")) {
  modules.add(urlOf(el.getAttribute("href")));
}
// Mapped modules include chunks the page only imports lazily.
for (const path of Object.values(imports)) modules.add(urlOf(path));
if (sprite) classics.add(assetURL(sprite));
async function source(url) {
  const parsed = new URL(siteURL(url));
  if (parsed.origin !== origin && !url.startsWith("data:text/javascript,")) {
    throw new Error("Unexpected module origin: " + parsed.origin);
  }
  if (parsed.protocol === "data:") return (await fetch(url)).text();
  process.stdout.write(JSON.stringify(siteURL(url)) + "\n");
  const response = await responses.next();
  if (response.done) throw new Error("Missing asset: " + url);
  return JSON.parse(response.value);
}
const shims = await build({
  stdin: {
    resolveDir: here,
    contents: `
    globalThis.Buffer = require("buffer/").Buffer;
    globalThis.atob = text => Buffer.from(text, "base64").toString("binary");
    globalThis.btoa = text => Buffer.from(text, "binary").toString("base64");
    require("core-js/web/structured-clone");
    require("core-js/web/url");
    globalThis.ld = require(${JSON.stringify(join(dirname(require.resolve("linkedom/package.json")), "worker.js"))});
  `,
  },
  tsconfigRaw: {},
  bundle: true,
  platform: "browser",
  write: false,
  minify: true,
});
const chunks = [
  "function initializeDOMRuntime(){",
  shims.outputFiles[0].text,
  "}",
  "const factories=Object.create(null),classics=Object.create(null),graph=Object.create(null);",
];
await init;
const PRELOAD = "await window.moduleBroker.load(";
// Core emits this await first in plugin and theme code; factories are synchronous, so it moves to the graph.
function liftPreload(body) {
  const start = body.indexOf(PRELOAD);
  if (start === -1) return [body, []];
  const open = start + PRELOAD.length;
  const close = body.indexOf("])", open) + 1;
  return [body.slice(0, start) + "void 0" + body.slice(close + 1), JSON.parse(body.slice(open, close))];
}
for (const url of modules) {
  const [body, preload] = liftPreload(await source(url));
  const key = JSON.stringify(url);
  if (url.includes("/extra-locales/")) {
    chunks.push(`factories[${key}] = function(){${body}\n};`);
    continue;
  }
  const entries = parse(body)[0];
  const deps = [];
  for (const entry of entries) {
    if (!entry.n || entry.t === 3) continue;
    const name = entry.n;
    const resolved = urlOf(
      imports[name] ||
        imports[new URL(name, url).href] ||
        imports[new URL(name, url).pathname] ||
        name,
      url
    );
    modules.add(resolved);
    if (entry.t === 1) deps.push(resolved);
  }
  // Dynamic imports go through the runtime, which first loads what core modules the target awaits.
  let rewritten = body;
  for (const entry of entries.filter((e) => e.t === 2).reverse()) {
    rewritten = rewritten.slice(0, entry.ss) + "__import" + rewritten.slice(entry.d);
  }
  if (deps.length || preload.length) {
    chunks.push(`graph[${key}] = ${JSON.stringify([deps, preload])};`);
  }
  const { code } = await transform(rewritten, {
    format: "cjs",
    target: "es2022",
    supported: { "dynamic-import": false },
    define: {
      "import.meta": "__meta",
      require: "globalThis.require",
      exports: "globalThis.exports",
      module: "globalThis.module",
    },
    minifyWhitespace: true,
  });
  chunks.push(
    `factories[${key}] = function(require,module,exports,__meta,__import){${code}\n};`
  );
}
for (const url of classics)
  chunks.push(
    `classics[${JSON.stringify(url)}] = ${JSON.stringify(await source(url))};`
  );
chunks.push(await readFile(join(here, "dom-runtime.js"), "utf8"));
await writeFile(output, chunks.join("\n"));
process.stdin.destroy();
