# frozen_string_literal: true
require_relative "cache"
require "mini_racer"
require "nokogiri"

class DiscourseTopicRender::Renderer
  def initialize(config, snapshot)
    @config = config
    @snapshot = snapshot
  end

  def render(job)
    html = job.fetch("html")
    doc = Nokogiri::HTML5(html, max_tree_depth: 1024)
    root = doc.at_css("section#main")
    raise "expected empty application root" unless root && root.text.strip.empty?
    setup = doc.at_css("#data-discourse-setup")
    data = JSON.parse(doc.at_css("#data-preloaded").content)
    raise "unexpected viewer" if data.key?("currentUser")
    scripts = doc.css("script[src]").map { |n| n["src"] }
    links = doc.css('link[rel="modulepreload"]').map { |n| n["href"] }
    imports = JSON.parse(doc.at_css('script[type="importmap"]').content)
    original = @config.fetch("original_map")
    expected = original.fetch("imports")
    disabled = expected.keys - imports.fetch("imports").keys
    raise "unknown import map" unless disabled.all? { |name| name.start_with?("discourse/plugins/") } &&
      imports == original.merge("imports" => expected.except(*disabled))
    expected_links = @config.fetch("links")
    missing = expected_links - links
    # Discourse activates plugins from the modulepreloads in the current document.
    # A snapshot may contain unused factories for disabled plugins.
    raise "asset set changed" unless scripts == @config.fetch("scripts") &&
      links == expected_links - missing &&
      missing.all? { |url| disabled.any? && url.start_with?("#{setup["data-base-uri"]}/assets/js/plugins/") } &&
      setup["data-svg-sprite-path"] == @config.fetch("sprite")
    entry = doc.at_css('script[data-discourse-entrypoint="discourse"]')
    entry["src"] = @config.fetch("entry")
    map = @config.fetch("map")
    doc.at_css('script[type="importmap"]').content = JSON.generate(map.merge("imports" => map.fetch("imports").except(*disabled)))
    core_links = doc.css('link[rel="modulepreload"]').select do |link|
      link["href"].start_with?("#{setup["data-base-uri"]}/assets/js/") && !link["href"].include?("/plugins/")
    end
    @config.fetch("core_preloads").each do |href|
      link = core_links.first.dup
      link["href"] = href
      core_links.first.add_previous_sibling(link)
    end
    core_links.each(&:remove)
    base_url = setup["data-base-url"]
    raise "invalid canonical origin" unless base_url && base_url.start_with?("https://")
    url = base_url.delete_suffix("/") + job.fetch("route")
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    ctx = MiniRacer::Context.new(snapshot: @snapshot, timeout: 8000)
    ctx.call("initializeDOMRuntime")
    ctx.call("boot", doc.to_html, url, @config.fetch("viewports").fetch(job.fetch("device")))
    until ctx.call("ready")
      raise "render deadline" if Process.clock_gettime(Process::CLOCK_MONOTONIC) - start >= 8
      ctx.call("tick")
      ctx.perform_microtask_checkpoint
      sleep 0.001
    end
    view = JSON.parse(ctx.call("serializeRoute"))
    raise "route or build changed" unless view.dig("route", "url") == job.fetch("route") &&
      view["build"] == setup["data-asset-version"] && view["theme_id"].to_s == doc.at_css('meta[name="discourse_theme_id"]')&.[]("content")
    preview = Nokogiri::XML::Node.new("section", doc)
    preview["data-discourse-route-preview"] = ""
    preview["inert"] = ""
    root.add_next_sibling(preview)
    root["hidden"] = "hidden"
    preview.inner_html = view.fetch("html")
    lead_image = preview.at_css(".cooked img")
    preview.css(".cooked img:not([loading])").each do |image|
      image["loading"] = "lazy" unless image == lead_image
    end
    doc.at_css("discourse-assets-icons").inner_html = view.fetch("sprite")
    {"html" => "html_classes", "body" => "body_classes"}.each do |selector, field|
      node = doc.at_css(selector)
      original = node["class"].to_s.split
      added = view.fetch(field) - original
      node["class"] = (original + added).join(" ")
      node["data-rendered-layout-classes"] = added.join(" ") if added.any?
    end
    doc.at_css("#d-splash")&.remove
    doc.to_html
  ensure
    ctx&.dispose
  end
end
