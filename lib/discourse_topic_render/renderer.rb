# frozen_string_literal: true
require_relative "cache"
require "mini_racer"
require "nokogiri"

class DiscourseTopicRender::Renderer
  # A render that cannot be used, as opposed to a bug in the renderer.
  class Rejected < StandardError
  end

  def initialize(config, snapshot)
    @config = config
    @snapshot = snapshot
  end

  def render(html:, route:, device:)
    doc = Nokogiri.HTML5(html, max_tree_depth: 1024)
    root = doc.at_css("section#main")
    raise Rejected, "expected empty application root" unless root && root.text.strip.empty?
    setup = doc.at_css("#data-discourse-setup")
    data = JSON.parse(doc.at_css("#data-preloaded").content)
    raise Rejected, "unexpected viewer" if data.key?("currentUser")
    scripts = doc.css("script[src]").map { |n| n["src"] }
    links = doc.css('link[rel="modulepreload"]').map { |n| n["href"] }
    imports = JSON.parse(doc.at_css('script[type="importmap"]').content)
    original = @config.fetch("original_map")
    expected = original.fetch("imports")
    disabled = expected.keys - imports.fetch("imports").keys
    unless disabled.all? { |name| name.start_with?("discourse/plugins/") } &&
             imports == original.merge("imports" => expected.except(*disabled))
      raise Rejected, "unknown import map"
    end
    expected_links = @config.fetch("links")
    missing = expected_links - links
    # Discourse activates plugins from the modulepreloads in the current document.
    # A snapshot may contain unused factories for disabled plugins.
    unless scripts == @config.fetch("scripts") && links == expected_links - missing &&
             missing.all? { |url|
               disabled.any? &&
                 URI(url).path.start_with?("#{setup["data-base-uri"]}/assets/js/plugins/")
             } && setup["data-svg-sprite-path"] == @config.fetch("sprite")
      raise Rejected, "asset set changed"
    end
    base_url = setup["data-base-url"]
    raise Rejected, "invalid canonical origin" unless base_url && base_url.start_with?("https://")
    url = base_url.delete_suffix("/") + route
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    ctx = MiniRacer::Context.new(snapshot: @snapshot, timeout: 8000)
    ctx.call("initializeDOMRuntime")
    ctx.call("boot", doc.to_html, url, @config.fetch("viewports").fetch(device))
    until ctx.call("ready")
      if Process.clock_gettime(Process::CLOCK_MONOTONIC) - start >= 8
        raise Rejected, "render deadline"
      end
      ctx.call("tick")
      ctx.perform_microtask_checkpoint
      sleep 0.001
    end
    view = JSON.parse(ctx.call("serializeRoute"))
    unless view.dig("route", "url") == route && view["build"] == setup["data-asset-version"] &&
             view["theme_id"].to_s == doc.at_css('meta[name="discourse_theme_id"]')&.[]("content")
      raise Rejected, "route or build changed"
    end
    view.slice("html_classes", "body_classes", "sprite").merge("fragment" => view.fetch("html"))
  rescue MiniRacer::Error => error
    raise Rejected, error.message
  ensure
    ctx&.dispose
  end
end
