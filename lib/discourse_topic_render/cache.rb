# frozen_string_literal: true

require "digest"
require_relative "file_store"

module DiscourseTopicRender
  ROOT = File.expand_path("../..", __dir__)
  RELEASE = File.join(ROOT, "renderer", "release")
  PENDING_KEY = "topic-render:pending"
  # Marks in-process requests that collect renderer input, so they never show a preview.
  SKIP_ENV = "discourse_topic_render.skip"

  def self.store
    tenant = Digest::SHA256.hexdigest(RailsMultisite::ConnectionManagement.current_db)
    root =
      ENV.fetch("DISCOURSE_RENDER_CACHE_DIR") { Rails.root.join("tmp", "discourse-topic-render") }
    FileStore.new(File.join(root, "v2", tenant), ttl: 7.days.to_i, budget: 256.megabytes)
  end

  def self.release
    @release ||= File.read(File.join(RELEASE, "version")).strip
  rescue Errno::ENOENT
    nil
  end

  def self.variant(helper, route)
    # Only durable inputs belong here. Discourse rebroadcasts /site_json on boot.
    variant = [
      release,
      Discourse.base_url,
      route,
      Middleware::AnonymousCache.build_cache_key(helper),
      Discourse.git_version,
      Discourse.assets_digest,
      SiteSetting.base_font,
      DiscourseFonts::VERSION,
      Discourse.asset_host,
      "v13",
    ]
    Digest::SHA256.hexdigest(variant.to_json)
  end

  def self.skip_key(variant)
    "topic-render:skip:#{variant}"
  end

  # Requests a page in process as an anonymous visitor, bypassing the anonymous cache.
  def self.request(path, headers = {})
    base = Discourse.base_path
    cookie = [headers["HTTP_COOKIE"].presence, "_bypass_cache=1"].compact.join("; ")
    env =
      Rack::MockRequest.env_for(
        Discourse.base_url_no_prefix + base + path,
        headers.merge(
          "HTTP_HOST" => Discourse.current_hostname_with_port,
          "SCRIPT_NAME" => base,
          "PATH_INFO" => path,
          "REQUEST_URI" => base + path,
          "REMOTE_ADDR" => "127.0.0.1",
          "HTTP_COOKIE" => cookie,
          "HTTP_DISCOURSE_TRACK_VIEW" => "0",
          "discourse.request_tracker.skip" => true,
          SKIP_ENV => true,
        ),
      )
    @app ||= ActionDispatch::Static.new(Rails.application, Rails.public_path.to_s)
    status, response_headers, stream = @app.call(env)
    body = +"".b
    stream.each { |part| body << part.b }
    [status, response_headers, body]
  ensure
    stream.close if stream.respond_to?(:close)
  end
end
