# frozen_string_literal: true

require "digest"
require_relative "file_store"

module DiscourseTopicRender
  ROOT = File.expand_path("../..", __dir__)
  WORKER = File.join(ROOT, "renderer", "worker.js")
  PENDING_KEY = "topic-render:pending"
  REVALIDATE_AFTER = 30.seconds
  # Marks in-process requests that collect renderer input, so they never show a preview.
  SKIP_ENV = "discourse_topic_render.skip"

  def self.store
    tenant = Digest::SHA256.hexdigest(RailsMultisite::ConnectionManagement.current_db)
    root =
      ENV.fetch("DISCOURSE_RENDER_CACHE_DIR") { Rails.root.join("tmp", "discourse-topic-render") }
    FileStore.new(File.join(root, "v4", tenant), ttl: 7.days.to_i, budget: 256.megabytes)
  end

  def self.release
    @release ||= File.mtime(WORKER).to_i.to_s
  rescue Errno::ENOENT
    nil
  end

  def self.variant(helper, route)
    key = [
      release,
      route,
      Middleware::AnonymousCache.build_cache_key(helper),
      Discourse.assets_digest,
    ]
    Digest::SHA256.hexdigest(key.to_json)
  end

  # Identifies a page by its content, leaving out the values every response draws anew.
  def self.page_digest(html)
    doc = Nokogiri.HTML5(html)
    doc.css("[nonce]").each { |element| element.remove_attribute("nonce") }
    doc.at_css('meta[name="discourse-track-view-session-id"]')&.remove
    Digest::SHA256.hexdigest(doc.to_html)
  end

  # The stylesheets the page links, in order, with their contents.
  def self.stylesheets(html)
    Nokogiri
      .HTML5(html)
      .css("discourse-assets-stylesheets link[rel=stylesheet]")
      .map do |link|
        path = URI(link["href"]).path.delete_prefix(Discourse.base_path)
        status, _, css = request(path, "HTTP_ACCEPT" => "text/css")
        raise "Cannot read stylesheet #{path} (HTTP #{status})" unless status == 200
        { href: link["href"], media: link["media"].presence || "all", css: css }
      end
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
    [status, response_headers, body.force_encoding(Encoding::UTF_8)]
  ensure
    stream.close if stream.respond_to?(:close)
  end
end
