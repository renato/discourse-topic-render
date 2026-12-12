import { next } from "@ember/runloop";

export default {
  name: "topic-render-signal",

  initialize(owner) {
    if (!globalThis.discourseSerializeRoute) {
      return;
    }
    // Tells the renderer when the first route is ready, after first-page theme updates settle.
    owner.lookup("service:app-events").one("page:changed", () => {
      next(() =>
        document
          .getElementById("main")
          .dispatchEvent(new Event("discourse:route-rendered"))
      );
    });
  },
};
