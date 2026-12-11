# frozen_string_literal: true

require_relative "public_document"

module DiscourseTopicRender
  module Integration
    REFRESH_INPUT = "discourse_topic_render.refresh_input"
    VARIANT_COOKIES = %w[locale automatically_translate forced_color_mode color_scheme_id dark_scheme_id theme_ids].freeze

    def render_route(env)
      return unless SiteSetting.topic_render_enabled && DiscourseTopicRender.release && !SiteSetting.login_required
      return unless env["REQUEST_METHOD"] == "GET" && env["QUERY_STRING"].to_s.empty? &&
        env["HTTP_HOST"] == Discourse.current_hostname_with_port && !is_crawler? && !key_is_old_browser? &&
        ActionDispatch::Request.new(env).format.html? &&
        %w[HTTP_X_SHARED_SESSION_KEY HTTP_AUTHORIZATION HTTP_API_KEY HTTP_USER_API_KEY HTTP_X_REQUESTED_WITH DISCOURSE_FORCE_ANON].none? { |k| env[k].present? }

      # REQUEST_URI contains the externally mounted URL even when Rack has
      # already moved the mount prefix from PATH_INFO into SCRIPT_NAME.
      path = env["REQUEST_URI"].presence || Rack::Request.new(env).path
      base = Discourse.base_path.to_s
      return unless path == base || path.start_with?(base + "/")
      path = path.delete_prefix(base)
      path.empty? ? "/" : path
    end

    def cached(env = {})
      return if env[REFRESH_INPUT]
      return super unless (route = render_route(env))
      response = super
      return unless response
      status, headers = response
      return response unless usable_document?(status, headers)
      # Core removes Set-Cookie before storage. Require explicit admission at write time.
      return response unless headers["X-Discourse-Render-Admitted"] == "1"
      rendered_response(response, route, "before-controller")
    end

    def cache(response, env = {})
      return response if env[REFRESH_INPUT] && !cache_duration.to_i.positive?
      return super unless cache_duration.to_i.positive? && (route = render_route(env))
      status, headers, stream = response
      return super unless usable_document?(status, headers)
      body = +""
      begin
        stream.each { |part| body << part }
      ensure
        stream.close if stream.respond_to?(:close)
      end
      ordinary = [status, headers, [body]]
      input = renderer_input(body, headers)
      return super(ordinary, env) unless input
      if (capture = env[REFRESH_INPUT])
        capture[:html] = input if DiscourseTopicRender.variant(self, route) == capture[:variant]
        return ordinary
      end
      headers["X-Discourse-Render-Admitted"] = "1"
      ordinary = super(ordinary, env)
      case ordinary[1]["X-Discourse-Cached"]
      when "store", "skip"
        rendered_response(ordinary, route, "after-controller", input: input)
      else
        ordinary
      end
    end

    def read_render(route, variant)
      DiscourseTopicRender.store.read(variant: variant) do |mtime|
        next if mtime > Time.now - SiteSetting.public_preview_revalidate_seconds
        begin
          schedule_render(route, nil, variant, expected_mtime: mtime.to_r.to_s)
        rescue StandardError => error
          Rails.logger.warn("Could not schedule preview refresh: #{error.class}")
        end
      end
    end

    private

    def usable_document?(status, headers)
      status == 200 && headers["Content-Type"].to_s.start_with?("text/html") &&
        !headers["Content-Encoding"] && !headers["Set-Cookie"] &&
        DiscourseTopicRender::TOKENS.all? { |name| headers[name].present? }
    end

    def renderer_input(body, headers)
      return if body.bytesize >= 1_000_000 || body.exclude?('id="data-preloaded"')
      normalized = body.dup
      DiscourseTopicRender::TOKENS.each do |header|
        marker = token_marker(header)
        return if normalized.include?(marker)
        normalized.gsub!(headers.fetch(header), marker)
      end
      DiscourseTopicRender::PublicDocument.for_renderer(normalized)
    end

    def token_marker(header)
      Digest::SHA256.hexdigest(Rails.application.secret_key_base + header)
    end

    def rendered_response(response, route, layer, input: nil)
      status, headers, parts = response
      variant = DiscourseTopicRender.variant(self, route)
      if (html = read_render(route, variant))
        DiscourseTopicRender::TOKENS.each do |header|
          html.gsub!(token_marker(header), headers.fetch(header))
        end
        html = DiscourseTopicRender::PublicDocument.with_current_preload(html, parts.first)
        updated = headers.except("Content-Length","ETag","Last-Modified").merge(
          "Cache-Control"=>"private, no-store", "X-Topic-Render"=>"plugin-hit",
          "X-Discourse-Render-Path"=>layer)
        return [status, updated, [html]]
      end
      input ||= renderer_input(parts.first, headers)
      if input && schedule_render(route, input, variant)
        headers["X-Topic-Render"] = "plugin-scheduled"
      end
      response
    rescue StandardError => error
      Rails.logger.warn("Discourse HTML render unavailable: #{error.class} #{error.message.to_s.truncate(150)}")
      response
    end

    def public_request_headers
      headers = @env.slice("HTTP_ACCEPT", "HTTP_USER_AGENT", "HTTP_ACCEPT_ENCODING", "HTTP_ACCEPT_LANGUAGE")
      cookies = Rack::Request.new(@env).cookies.slice(*VARIANT_COOKIES)
      headers["HTTP_COOKIE"] = cookies.map { |k, v| "#{k}=#{Rack::Utils.escape(v)}" }.join("; ") if cookies.any?
      headers
    end

    def schedule_render(route, html, variant, expected_mtime: nil)
      return if Discourse.redis.get("topic-render:skip:#{variant}")
      ticket = SecureRandom.hex(16)
      return unless Discourse.redis.set("topic-render:pending", ticket, nx: true, ex: 90)
      begin
        # Reuse admitted HTML when the worker starts promptly. The queued request
        # can independently obtain fresh anonymous input after this hint expires.
        request = {
          variant: variant,
          route: route,
          device: is_mobile? ? "mobile" : "desktop",
          headers: public_request_headers,
          expected_mtime: expected_mtime,
        }
        # Older workers read the complete job from this key during a rolling deploy.
        hint = request.merge(key: variant, html: html)
        Discourse.redis.setex("topic-render:input:#{ticket}", 90, Zlib.deflate(hint.to_json))
        Jobs.enqueue(:build_topic_render, **request, ticket: ticket)
        true
      rescue StandardError
        DiscourseTopicRender.release_slot(ticket)
        raise
      end
    end
  end
end
