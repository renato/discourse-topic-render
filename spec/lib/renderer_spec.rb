# frozen_string_literal: true

require_relative "../../lib/discourse_topic_render/renderer"

RSpec.describe DiscourseTopicRender::Renderer do
  let(:worker) do
    file = Tempfile.new(%w[worker .js])
    file.write(<<~JS)
      let page;
      function initializeDOMRuntime() {}
      function boot(html, url, viewport) {
        page = { html, url, width: viewport.width, ticks: 0 };
        while (html === "hang") {}
        if (html === "reject") Promise.reject(new Error("a lazy module is missing"));
      }
      function tick(route) {
        if (page.html === "fail") throw new Error("the page failed");
        return page.html !== "stall" && ++page.ticks > 2;
      }
      function usedTokens() {
        return [".used", "#main"];
      }
      function serializeRoute(route) {
        return JSON.stringify({ route, url: page.url, width: page.width, ticks: page.ticks });
      }
    JS
    file.close
    file
  end
  let(:stylesheets) { {} }
  let(:fetched) { [] }
  let(:renderer) do
    described_class.new(
      worker.path,
      deadline: 1,
      idle: 0.3,
      stylesheet: ->(href) do
        fetched << href
        stylesheets.fetch(href)
      end,
    )
  end

  after do
    renderer.stop
    FileUtils.rm_f(Dir["#{worker.path}.*.cache"])
    worker.unlink
  end

  it "renders each route in a fresh page of one process" do
    allow(Open3).to receive(:popen2).and_call_original

    first = renderer.render(html: "ok", route: "/latest", device: "desktop", stylesheets: [])
    second = renderer.render(html: "ok", route: "/categories", device: "mobile", stylesheets: [])

    expect(JSON.parse(first)).to eq(
      "route" => "/latest",
      "url" => "#{Discourse.base_url}/latest",
      "width" => described_class::VIEWPORTS.dig("desktop", "width"),
      "ticks" => 3,
      "critical_css" => "",
    )
    expect(JSON.parse(second)).to include("route" => "/categories", "ticks" => 3)
    expect(Open3).to have_received(:popen2).once
  end

  it "renders pages that leave a promise rejection unhandled, as browsers do" do
    entry = renderer.render(html: "reject", route: "/t/1", device: "desktop", stylesheets: [])

    expect(JSON.parse(entry)).to include("route" => "/t/1", "ticks" => 3)
  end

  it "keeps the stylesheet rules the rendered page can use, ahead of the same rules" do
    stylesheets["/common.css"] = <<~CSS
      .used { color: red; }
      .unused { color: blue; }
      .used > .missing { margin: 0; }
      #main a[href$=".pdf"]:not(.gone), .missing { margin: 1px; }
      .used::before { content: "x"; }
      @media (min-width: 1px) { .unused { color: green; } .used { color: black; } }
      @font-face { font-family: Inter; src: url("/inter.woff2"); }
      @keyframes spin { to { rotate: 1turn; } }
    CSS
    stylesheets["/dark.css"] = ".unused { color: red; }"
    links = [
      { href: "/common.css", media: "all" },
      { href: "/dark.css", media: "(prefers-color-scheme: dark)" },
    ]

    entry = renderer.render(html: "ok", route: "/", device: "desktop", stylesheets: links)

    css = JSON.parse(entry).fetch("critical_css")
    expect(css).to start_with('.used:not(#\#){color: red;}')
    expect(css).to include('#main a[href$=".pdf"]:not(.gone):not(#\#){margin: 1px;}')
    expect(css).to include('.used:not(#\#)::before{content: "x";}')
    expect(css).to include('@media (min-width: 1px) {.used:not(#\#){color: black;}}')
    expect(css).to include("@font-face", "@keyframes spin")
    expect(css).not_to include(".unused", ".missing", "prefers-color-scheme")
  end

  it "sends each stylesheet once to a process" do
    stylesheets.merge!("/a.css" => ".used { color: red; }", "/b.css" => "#main { margin: 0; }")
    a = { href: "/a.css", media: "all" }
    b = { href: "/b.css", media: "all" }

    first = renderer.render(html: "ok", route: "/", device: "desktop", stylesheets: [a])
    second = renderer.render(html: "ok", route: "/", device: "desktop", stylesheets: [a, b])
    expect(fetched).to eq(%w[/a.css /b.css])
    expect(JSON.parse(first)["critical_css"]).to include("color: red")
    expect(JSON.parse(second)["critical_css"]).to include("color: red", "margin: 0")

    renderer.stop
    renderer.render(html: "ok", route: "/", device: "desktop", stylesheets: [a])
    expect(fetched).to eq(%w[/a.css /b.css /a.css])
  end

  it "starts later processes from the compiled script of the same code only" do
    renderer.render(html: "ok", route: "/latest", device: "desktop", stylesheets: [])
    renderer.stop
    expect(Dir["#{worker.path}.*.cache"].size).to eq(1)

    source = File.read(worker.path)
    changed = source.sub("ticks: page.ticks", "ticks: page.html ")
    expect(changed.bytesize).to eq(source.bytesize)
    File.write(worker.path, changed)

    entry =
      described_class.new(worker.path).render(
        html: "ok",
        route: "/",
        device: "desktop",
        stylesheets: [],
      )
    expect(JSON.parse(entry)).to include("ticks" => "ok")
  end

  it "starts a new process once the previous one has gone idle" do
    allow(Open3).to receive(:popen2).and_call_original
    renderer.render(html: "ok", route: "/latest", device: "desktop", stylesheets: [])

    sleep 0.8

    expect(
      renderer.render(html: "ok", route: "/latest", device: "desktop", stylesheets: []),
    ).to include("/latest")
    expect(Open3).to have_received(:popen2).twice
  end

  it "reports a page that fails or never renders" do
    expect {
      renderer.render(html: "fail", route: "/", device: "desktop", stylesheets: [])
    }.to raise_error(/the page failed/)
    expect {
      renderer.render(html: "stall", route: "/", device: "desktop", stylesheets: [])
    }.to raise_error(/render deadline/)
  end

  it "stops a render that blocks the process and recovers" do
    stub_const(described_class, "STARTUP", 1) do
      expect {
        renderer.render(html: "hang", route: "/", device: "desktop", stylesheets: [])
      }.to raise_error(/render deadline/)
      expect(
        renderer.render(html: "ok", route: "/latest", device: "desktop", stylesheets: []),
      ).to include("/latest")
    end
  end
end
