// Renders routes for the Ruby side, one request per line, until stdin closes or it sits idle.
import { parse as parseSelectors, stringify as stringifySelectors } from "css-what";
import { parse as parseStylesheet } from "cssomnom/parse";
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
const CSSRULE_STYLE = 1;
const CSSRULE_KEYFRAMES = 7;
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

// Browsers only report these, and pages leave some, such as lazy modules the build did not bundle.
process.on("unhandledRejection", () => {});
// Stylesheets of the last render by URL, which changes with their content. The Ruby side
// only sends the text of the others.
let stylesheets = new Map();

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

// Never matches an element, but counts as an id.
const [[RAISE]] = parseSelectors(":not(#\\#)");

// The selectors the page can match: every class and id they require outside pseudo-classes
// is on the page. Each is raised by one id, so the preview keeps its rules over the same rules
// in stylesheets that arrive while others load; it holds every rule that can match it, so their
// order among themselves still decides.
function usedSelectors(selectors, used) {
  const applicable = selectors.filter((selector) =>
    selector.every(
      ({ type, name, action, value }) =>
        type !== "attribute" ||
        (name === "class" && action === "element"
          ? used.has(`.${value}`)
          : name !== "id" || action !== "equals" || used.has(`#${value}`))
    )
  );
  return stringifySelectors(
    applicable.map((selector) => {
      const end = selector.findIndex(({ type }) => type === "pseudo-element");
      return selector.toSpliced(end < 0 ? selector.length : end, 0, RAISE);
    })
  );
}

// A stylesheet's rules with their selectors parsed and their text serialized, which renders
// then reuse while the stylesheet stays the same.
function prepareRules(rules) {
  return Array.from(rules, (rule) => {
    if (rule.type === CSSRULE_STYLE) {
      let selectors = [];
      try {
        selectors = parseSelectors(rule.selectorText);
      } catch {}
      return { selectors, declarations: rule.style.cssText };
    } else if (rule.cssRules && rule.type !== CSSRULE_KEYFRAMES) {
      const text = rule.cssText;
      return {
        prelude: text.slice(0, text.indexOf("{")),
        rules: prepareRules(rule.cssRules),
      };
    }
    return { text: rule.cssText };
  });
}

function usedRules(rules, used) {
  let css = "";
  for (const rule of rules) {
    if (rule.selectors) {
      const selectors = usedSelectors(rule.selectors, used);
      if (selectors) {
        css += `${selectors}{${rule.declarations}}`;
      }
    } else if (rule.rules) {
      const inner = usedRules(rule.rules, used);
      if (inner) {
        css += `${rule.prelude}{${inner}}`;
      }
    } else {
      css += rule.text;
    }
  }
  return css;
}

// The rules the page uses, so its preview can paint before the stylesheets arrive.
function criticalCSS(links, used) {
  const parsed = new Map();
  let css = "";
  for (const { href, media, css: text } of links) {
    let sheet = stylesheets.get(href);
    if (!sheet) {
      if (typeof text !== "string") {
        throw new Error(`Stylesheet ${href} was not sent`);
      }
      sheet = prepareRules(parseStylesheet(text).cssRules);
    }
    parsed.set(href, sheet);
    const rules = usedRules(sheet, used);
    if (rules) {
      css += media === "all" ? rules : `@media ${media}{${rules}}`;
    }
  }
  stylesheets = parsed;
  return css;
}

async function render({ html, url, route, viewport, stylesheets: links }) {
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
  const entry = JSON.parse(page.serializeRoute(route));
  entry.critical_css = criticalCSS(links, new Set(page.usedTokens()));
  return JSON.stringify(entry);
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
