import { captureRoute } from "./capture-route.mjs";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { createHash } from "node:crypto";
import { dirname, join } from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";
import { parseHTML } from "linkedom";
import { build, transform } from "esbuild";
import { init, parse } from "es-module-lexer";

const [input, documentURL, output, dist, flag] = process.argv.slice(2);
if (!dist || (flag && flag !== "--offline"))
  throw new Error(
    "Expected HTML file, canonical document URL, output file, and matching Discourse frontend dist directory"
  );
const require = createRequire(import.meta.url);
const here = dirname(fileURLToPath(import.meta.url));
const { document } = parseHTML(await readFile(input, "utf8"));
const map = JSON.parse(document.querySelector('script[type="importmap"]').textContent);
const imports = map.imports;
const base =
  document.querySelector("#data-discourse-setup").dataset.baseUri || "";
const origin = new URL(documentURL).origin;
const urlOf = (path, ref = documentURL) => new URL(path, ref).href;
const manifest = JSON.parse(await readFile(join(dist, "manifest/manifest.json"), "utf8"));
const localFiles = new Map(Object.values(manifest.importMap).map(file => [urlOf(base + "/" + file), file]));
const collect = (selector, attribute) =>
  [...document.querySelectorAll(selector)].map(node => node.getAttribute(attribute));
const scripts = collect("script[src]", "src");
const links = collect('link[rel="modulepreload"]', "href");
const entry = document.querySelector('script[data-discourse-entrypoint="discourse"]').getAttribute("src");
if (urlOf(entry) !== urlOf(base + "/" + manifest.entrypoints.discourse)) {
  throw new Error("Frontend dist and document entry points differ");
}
const sprite = document.querySelector("#data-discourse-setup").dataset
  .svgSpritePath;
const config = {
  handoff: "replace", scripts, links, sprite, entry, original_map: map, map,
  core_preloads: links.filter(link => localFiles.has(urlOf(link))),
  viewports: JSON.parse(await readFile(join(here, "viewports.json"), "utf8")),
};
const inputs = join(dirname(output), "site-assets");
const lockPath = join(inputs, "assets.json");
const offline = flag === "--offline";
await mkdir(inputs, { recursive: true });
const fingerprints = offline ? JSON.parse(await readFile(lockPath, "utf8")) : {};
const digest = body => createHash("sha256").update(body).digest("hex");
const modules = new Set(localFiles.keys());
const classics = new Set();
for (const el of document.querySelectorAll("script[src]")) {
  const url = urlOf(el.getAttribute("src"));
  if (
    !url.startsWith(origin + base + "/") ||
    /browser-(detect|update)|analytics/.test(url)
  )
    continue;
  (el.type === "module" ? modules : classics).add(url);
}
for (const el of document.querySelectorAll("link[rel=modulepreload]")) {
  modules.add(urlOf(el.getAttribute("href")));
}
for (const [name, path] of Object.entries(imports)) {
  if (name.startsWith("discourse/plugins/")) modules.add(urlOf(path));
}
if (sprite) classics.add(urlOf(base + sprite));
async function source(url) {
  const parsed = new URL(url);
  if (parsed.origin !== origin && !url.startsWith("data:text/javascript,")) {
    throw new Error("Unexpected module origin: " + parsed.origin);
  }
  if (localFiles.has(url)) {
    return readFile(join(dist, localFiles.get(url)), "utf8");
  }
  if (offline) {
    const hash = fingerprints[url];
    if (!hash || !/^[0-9a-f]{64}$/.test(hash)) throw new Error("Missing asset: " + url);
    const body = await readFile(join(inputs, hash));
    if (digest(body) !== hash) throw new Error("Asset fingerprint mismatch: " + url);
    return body.toString("utf8");
  }
  const response = await fetch(url, { redirect: "error" });
  if (!response.ok) throw new Error("Asset unavailable: " + url);
  const body = Buffer.from(await response.arrayBuffer());
  const hash = digest(body);
  await writeFile(join(inputs, hash), body);
  fingerprints[url] = hash;
  return body.toString("utf8");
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
  "const factories=Object.create(null),classics=Object.create(null);",
];
await init;
for (const url of modules) {
  const body = await source(url);
  const key = JSON.stringify(url);
  if (url.includes("/extra-locales/")) {
    chunks.push(`factories[${key}] = function(){${body}\n};`);
    continue;
  }
  for (const entry of parse(body)[0]) {
    if (!entry.n || entry.t === 3) continue;
    const name = entry.n;
    modules.add(
      urlOf(imports[name] || imports[new URL(name, url).pathname] || name, url)
    );
  }
  const { code } = await transform(body, {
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
    `factories[${key}] = function(require,module,exports,__meta){${code}\n};`
  );
}
for (const url of classics)
  chunks.push(
    `classics[${JSON.stringify(url)}] = ${JSON.stringify(await source(url))};`
  );
chunks.push(captureRoute.toString());
chunks.push(await readFile(join(here, "dom-runtime.js"), "utf8"));
await writeFile(output, chunks.join("\n"));
await writeFile(join(dirname(output), "config.json"), JSON.stringify(config));
if (!offline) await writeFile(lockPath, JSON.stringify(fingerprints, null, 2));
