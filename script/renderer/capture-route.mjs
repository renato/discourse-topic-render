export function captureRoute(requestURL) {
  const root = document.getElementById("main");
  const setup = document.getElementById("data-discourse-setup").dataset;
  const owner = window.Discourse;
  const router = owner.lookup("service:router");
  const requested = new URL(requestURL);
  const expected =
    (requested.pathname.slice((setup.baseUri || "").length) || "/") +
    requested.search;
  const viewer = JSON.parse(
    JSON.parse(document.getElementById("data-preloaded").textContent)
      .currentUser || "null"
  );
  if (
    globalThis.renderFailed ||
    viewer ||
    router.currentURL !== expected ||
    owner.lookup("service:current-user")?.id !== viewer?.id ||
    !root.firstElementChild
  ) {
    throw new Error(
      "The public route did not finish rendering"
    );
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
  return {
    route: { name: router.currentRouteName, url: router.currentURL },
    html: root.innerHTML,
    sprite: sprite?.outerHTML || "",
    build: setup.assetVersion,
    theme_id: Number(
      document.querySelector("meta[name=discourse_theme_id]").content
    ),
    html_classes: [...classes.classesFor(document.documentElement)],
    body_classes: [...classes.classesFor(document.body)],
  };
}
