import { captureRoute } from "./capture-route.mjs";
import { readFile, writeFile } from "node:fs/promises";
import { createInterface } from "node:readline";
import { dirname, join } from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";
import { parseHTML } from "linkedom";
import { build, transform } from "esbuild";
import { init, parse } from "es-module-lexer";

const [input, documentURL, output, dist] = process.argv.slice(2);
if (!dist)
  throw new Error(
    "Expected HTML file, canonical document URL, output file, and matching Discourse frontend dist directory"
  );
const require = createRequire(import.meta.url);
const here = dirname(fileURLToPath(import.meta.url));
const { document } = parseHTML(await readFile(input, "utf8"));
const map = JSON.parse(document.querySelector('script[type="importmap"]').textContent);
const imports = map.imports;
const setup = document.querySelector("#data-discourse-setup").dataset;
const base = setup.baseUri || "";
const origin = new URL(documentURL).origin;
const cdn = setup.cdn?.replace(/\/$/, "");
// Assets keep the URLs the document uses; the site serves the same paths a CDN mirrors.
const assetURL = (path) => (cdn || origin) + base + path;
const siteURL = (url) => (cdn && url.startsWith(cdn + "/") ? origin + url.slice(cdn.length) : url);
const urlOf = (path, ref = documentURL) => new URL(path, ref).href;
const manifest = JSON.parse(await readFile(join(dist, "manifest/manifest.json"), "utf8"));
const localFiles = new Map(Object.values(manifest.importMap).map(file => [assetURL("/" + file), file]));
const collect = (selector, attribute) =>
  [...document.querySelectorAll(selector)].map(node => node.getAttribute(attribute));
const scripts = collect("script[src]", "src");
const links = collect('link[rel="modulepreload"]', "href");
const entry = document.querySelector('script[data-discourse-entrypoint="discourse"]').getAttribute("src");
if (urlOf(entry) !== assetURL("/" + manifest.entrypoints.discourse)) {
  throw new Error("Frontend dist and document entry points differ");
}
const sprite = setup.svgSpritePath;
const config = {
  scripts, links, sprite, original_map: map,
  viewports: JSON.parse(await readFile(join(here, "viewports.json"), "utf8")),
};
const responses = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
const modules = new Set(localFiles.keys());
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
for (const [name, path] of Object.entries(imports)) {
  if (name.startsWith("discourse/plugins/")) modules.add(urlOf(path));
}
if (sprite) classics.add(assetURL(sprite));
async function source(url) {
  const parsed = new URL(siteURL(url));
  if (parsed.origin !== origin && !url.startsWith("data:text/javascript,")) {
    throw new Error("Unexpected module origin: " + parsed.origin);
  }
  if (localFiles.has(url)) {
    return readFile(join(dist, localFiles.get(url)), "utf8");
  }
  if (parsed.protocol === "data:") return (await fetch(url)).text();
  // Rails serves the installed site's compiled plugin, theme, and locale assets locally.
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
      urlOf(
        imports[name] ||
          imports[new URL(name, url).href] ||
          imports[new URL(name, url).pathname] ||
          name,
        url
      )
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
process.stdin.destroy();
