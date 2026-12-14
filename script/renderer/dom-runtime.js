class TextEncoder {
  encode(s) {
    return Uint8Array.from(Buffer.from(String(s), "utf8"));
  }
  encodeInto(s, out) {
    const b = this.encode(s);
    out.set(b.subarray(0, out.length));
    return { written: Math.min(b.length, out.length), read: s.length };
  }
}
class TextDecoder {
  decode(b) {
    return Buffer.from(b || []).toString("utf8");
  }
}
const jobs = new Map();
let timer = 0;
function later(fn, ms = 0, interval = 0, args = []) {
  const id = ++timer;
  jobs.set(id, { fn, at: Date.now() + Number(ms || 0), interval, args });
  return id;
}
Object.assign(globalThis, {
  setTimeout: (fn, ms, ...args) => later(fn, ms, 0, args),
  setInterval: (fn, ms, ...args) => later(fn, ms, ms || 1, args),
  clearTimeout: (id) => jobs.delete(id),
  clearInterval: (id) => jobs.delete(id),
  queueMicrotask: (fn) => Promise.resolve().then(fn),
  requestAnimationFrame: (fn) => later(() => fn(Date.now()), 1),
  cancelAnimationFrame: (id) => jobs.delete(id),
  performance: {
    now: () => Date.now(),
    mark() {},
    measure() {},
    getEntriesByType: () => [],
  },
  console: {
    log() {},
    info() {},
    warn() {},
    error() {},
  },
});
// Runs due timers and reports whether the route has rendered. One more turn after
// it renders lets the work the first page schedules run before the capture.
function tick(route) {
  for (const [id, j] of [...jobs]) {
    if (!jobs.has(id) || j.at > Date.now()) continue;
    if (j.interval) j.at = Date.now() + j.interval;
    else jobs.delete(id);
    j.fn(...j.args);
  }
  if (error) throw Error(error);
  const rendered =
    bootComplete &&
    window.Discourse.lookup("service:router").currentURL === route &&
    !!document.getElementById("main").firstElementChild;
  const ready = rendered && settled;
  settled = rendered;
  return ready;
}
let bootComplete = false,
  error = null,
  settled = false;
function record(e) {
  error = String(e?.stack || e);
}
function storage() {
  const m = new Map();
  return {
    setItem: (k, v) => m.set(k, String(v)),
    getItem: (k) => m.get(k) ?? null,
    removeItem: (k) => m.delete(k),
    clear: () => m.clear(),
  };
}
function matchesViewport(query, viewport) {
  const boundary = /^\((min|max)-width:\s*([\d.]+)(rem|px)\)$/.exec(query);
  if (boundary) {
    const threshold = Number(boundary[2]) * (boundary[3] === "rem" ? 16 : 1);
    return boundary[1] === "min"
      ? viewport.width >= threshold
      : viewport.width <= threshold;
  }
  return (
    query === "(prefers-color-scheme: light)" ||
    viewport.queries.includes(query)
  );
}
function boot(html, url, viewport) {
  const w = globalThis,
    dom = ld;
  w.window = w.self = w.top = w.parent = w;
  w.Window = class Window {};
  w.constructor = w.Window;
  const { document: doc, window: original } = dom.parseHTML(html);
  doc.addEventListener("discourse-error", (event) =>
    record(event.detail?.error ?? "theme initialization failed")
  );
  Object.assign(w, dom, {
    document: doc,
    navigator: {
      userAgent: viewport.userAgent,
    },
    location: new URL(url),
    MutationObserver: original.MutationObserver,
    localStorage: storage(),
    sessionStorage: storage(),
    devicePixelRatio: viewport.pixelRatio,
    innerWidth: viewport.width,
    innerHeight: viewport.height,
  });
  w.MessageChannel = class {
    constructor() {
      const port = () => ({ start() {}, close() {} });
      this.port1 = port();
      this.port2 = port();
      for (const [a, b] of [
        [this.port1, this.port2],
        [this.port2, this.port1],
      ])
        a.postMessage = (data) => later(() => b.onmessage?.({ data }), 0);
    }
  };

  const ev = new dom.EventTarget();
  for (const k of ["dispatchEvent", "addEventListener", "removeEventListener"])
    w[k] = ev[k].bind(ev);
  w.history = {
    state: null,
    replaceState(s, _, u) {
      this.state = s;
      if (u) w.location = new URL(u, w.location.href);
    },
    pushState(s, t, u) {
      this.replaceState(s, t, u);
    },
    scrollRestoration: "auto",
  };
  Object.defineProperties(doc, {
    defaultView: { value: w },
    location: { get: () => w.location },
    baseURI: { get: () => w.location.href },
    URL: { get: () => w.location.href },
    scrollingElement: { value: doc.documentElement },
    activeElement: { get: () => doc.body },
    referrer: { value: "" },
    readyState: { value: "complete" },
    scripts: { get: () => doc.querySelectorAll("script") },
    implementation: {
      value: {
        createHTMLDocument: () =>
          dom.parseHTML("<html><head></head><body></body></html>").document,
      },
    },
  });
  // The parser makes an HTML fragment the root element; browsers put it in the body.
  w.DOMParser = class extends dom.DOMParser {
    parseFromString(markup, type) {
      const parsed = super.parseFromString(markup, type);
      return type === "text/html" &&
        parsed.documentElement?.localName !== "html"
        ? super.parseFromString(`<html><body>${markup}</body></html>`, type)
        : parsed;
    }
  };
  doc.adoptNode = (n) => {
    n.remove();
    function visit(x) {
      x.ownerDocument = doc;
      for (const c of x.childNodes) visit(c);
    }
    visit(n);
    return n;
  };
  // Server-side layout has no scrollable viewport.
  dom.Element.prototype.scrollTo = () => {};
  w.getComputedStyle = (e) => e.style;
  w.scrollTo = () => {};
  w.matchMedia = (q) => ({
    matches: matchesViewport(q, viewport),
    media: q,
    addListener() {},
    removeListener() {},
    addEventListener() {},
    removeEventListener() {},
  });
  w.CSS = {
    escape: String,
    supports: () => false,
  };
  for (const k of ["ResizeObserver", "IntersectionObserver"])
    w[k] = class {
      observe() {}
      unobserve() {}
      disconnect() {}
    };
  Object.defineProperty(w.HTMLElement.prototype, "innerText", {
    get() {
      return this.textContent;
    },
    set(v) {
      this.textContent = v;
    },
  });
  for (const [ctor, prop] of [
    [dom.HTMLScriptElement, "src"],
    [dom.HTMLAnchorElement, "href"],
    [dom.HTMLLinkElement, "href"],
    [dom.HTMLImageElement, "src"],
  ])
    Object.defineProperty(ctor.prototype, prop, {
      get() {
        const s = this.getAttribute(prop);
        return s ? new URL(s, w.location.href).href : "";
      },
      set(s) {
        this.setAttribute(prop, s);
      },
    });
  w.AbortSignal = class extends dom.EventTarget {
    aborted = false;
    throwIfAborted() {
      if (this.aborted) throw Error("aborted");
    }
  };
  w.AbortController = class {
    signal = new w.AbortSignal();
    abort() {
      this.signal.aborted = true;
      this.signal.dispatchEvent(new dom.Event("abort"));
    }
  };
  w.FormData = class FormData {};

  // A route that needs the network stays pending until the render deadline.
  w.XMLHttpRequest = class extends dom.EventTarget {
    open() {}
    setRequestHeader() {}
    abort() {}
    send() {}
  };
  w.fetch = () => new Promise(() => {});
  const map = JSON.parse(
      doc.querySelector("script[type=importmap]").textContent
    ).imports,
    mods = new Map();
  function resolve(k, ref) {
    const url = new URL(k, ref);
    return new URL(map[k] || map[url.href] || map[url.pathname] || k, ref).href;
  }
  function load(u) {
    if (mods.has(u)) return mods.get(u).exports;
    const f = factories[u];
    if (!f) throw Error("missing module " + u);
    const m = { exports: {} };
    mods.set(u, m);
    f(
      (k) => load(resolve(k, u)),
      m,
      m.exports,
      { url: u, resolve: (k) => resolve(k, u) },
      (k) => loadAsync(resolve(k, u))
    );
    return m.exports;
  }
  // Loads the core modules a module and its static imports await before they run.
  async function loadAsync(u) {
    const names = new Set(),
      seen = new Set(),
      stack = [u];
    while (stack.length) {
      const v = stack.pop();
      if (seen.has(v) || mods.has(v)) continue;
      seen.add(v);
      const [deps = [], preload = []] = graph[v] || [];
      for (const name of preload) names.add(name);
      stack.push(...deps);
    }
    if (names.size) await w.moduleBroker.load([...names]);
    return load(u);
  }
  new w.MutationObserver((rs) => {
    for (const r of rs)
      for (const el of r.addedNodes) {
        if (el.nodeName === "SCRIPT" && classics[el.src]) {
          (0, eval)(classics[el.src]);
          el.dispatchEvent(new w.Event("load"));
        }
      }
  }).observe(doc.documentElement, { childList: true, subtree: true });
  const scripts = [...doc.scripts];
  for (const el of scripts.filter((s) => !s.src && !s.type))
    (0, eval)(el.textContent);
  Promise.resolve()
    .then(async () => {
      for (const el of scripts.filter((s) => s.src)) {
        // Only scripts the build bundled belong to the page render.
        if (el.type === "module") {
          if (factories[el.src]) load(el.src);
        } else if (classics[el.src]) {
          (0, eval)(classics[el.src]);
        }
        await Promise.resolve();
      }
      doc.dispatchEvent(new w.Event("DOMContentLoaded"));
      w.dispatchEvent(new w.Event("load"));
      bootComplete = true;
    })
    .catch(record);
}
// The classes and ids of the rendered route and the elements its layout classes go on.
function usedTokens() {
  const used = new Set();
  for (const el of document.querySelectorAll(
    "html, body, #main, #main [class], #main [id]"
  )) {
    for (const name of el.classList) used.add("." + name);
    if (el.id) used.add("#" + el.id);
  }
  return [...used];
}
function serializeRoute(route) {
  const root = document.getElementById("main");
  const owner = window.Discourse;
  const router = owner.lookup("service:router");
  if (router.currentURL !== route || !root.firstElementChild) {
    throw new Error("The route did not render: " + router.currentURL);
  }
  const classes = owner.lookup("service:element-classes");
  const sprite = document.getElementById("svg-sprites")?.cloneNode(true);
  if (sprite) {
    const symbols = new Map(
      [...sprite.querySelectorAll("symbol[id]")].map((el) => ["#" + el.id, el])
    );
    const refs = (node) =>
      [...(node?.querySelectorAll("use") || [])].map(
        (el) => el.getAttribute("href") || el.getAttribute("xlink:href")
      );
    const used = new Set(refs(root));
    for (const id of used)
      for (const nested of refs(symbols.get(id))) used.add(nested);
    for (const [id, symbol] of symbols) if (!used.has(id)) symbol.remove();
  }
  return JSON.stringify({
    fragment: root.innerHTML,
    sprite: sprite?.innerHTML || "",
    html_classes: [...classes.classesFor(document.documentElement)],
    body_classes: [...classes.classesFor(document.body)],
  });
}
