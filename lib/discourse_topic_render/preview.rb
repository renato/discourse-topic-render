# frozen_string_literal: true

module DiscourseTopicRender
  # A saved route preview shown inside the page Discourse renders for this request.
  class Preview
    ENV_KEY = "discourse_topic_render.preview"
    # Pages the app renders from preloaded data, without waiting on the network.
    ACTIONS = %w[topics#show categories#index tags#show].freeze
    FORWARDED_HEADERS = %w[HTTP_ACCEPT HTTP_USER_AGENT HTTP_ACCEPT_LANGUAGE].freeze
    VARIANT_COOKIES = %w[
      locale
      automatically_translate
      forced_color_mode
      color_scheme_id
      dark_scheme_id
      theme_ids
    ].freeze

    def self.for(controller)
      env = controller.request.env
      env.fetch(ENV_KEY) { env[ENV_KEY] = find(controller) }
    end

    def self.find(controller)
      return unless eligible?(controller)
      request = controller.request
      helper = Middleware::AnonymousCache::Helper.new(request.env)
      return if helper.is_crawler? || helper.key_is_old_browser?

      route = route_for(controller)
      variant = DiscourseTopicRender.variant(helper, route)
      data, written_at = DiscourseTopicRender.store.read(variant)
      stale =
        if written_at
          written_at < DiscourseTopicRender::REVALIDATE_AFTER.ago
        else
          # Members only refresh previews that anonymous visits created.
          controller.current_user.nil?
        end
      scheduled = stale && schedule(request.env, helper, route, variant)

      preview = new(JSON.parse(data)) if data
      status = preview ? "hit" : ("scheduled" if scheduled)
      controller.response.set_header("X-Topic-Render", status) if status
      preview
    rescue StandardError => error
      Discourse.warn_exception(error, message: "Topic render preview unavailable")
      nil
    end

    def self.eligible?(controller)
      request = controller.request
      DiscourseTopicRender.release && !SiteSetting.login_required &&
        !request.env[DiscourseTopicRender::SKIP_ENV] && controller.response.status == 200 &&
        request.get? && !request.xhr? && request.format.html? && request.query_string.empty? &&
        (
          controller.controller_name == "list" ||
            ACTIONS.include?("#{controller.controller_name}##{controller.action_name}")
        )
    end

    # One route per page of posts, so visits cannot ask for unlimited renders of a topic.
    def self.route_for(controller)
      request = controller.request
      path =
        ActionDispatch::Journey::Router::Utils.normalize_path(
          request.path.delete_prefix(Discourse.base_path),
        )
      post_number = request.path_parameters[:post_number]
      return path if controller.controller_name != "topics" || post_number.blank?

      highest = Topic.where(id: request.path_parameters[:topic_id]).pick(:highest_post_number).to_i
      number = post_number.to_i.clamp(1, [highest, 1].max)
      first = (number - 1) / TopicView.chunk_size * TopicView.chunk_size + 1
      path.delete_suffix("/#{post_number}") + (first > 1 ? "/#{first}" : "")
    end

    def self.schedule(env, helper, route, variant)
      redis = Discourse.redis
      return false if redis.get(DiscourseTopicRender.skip_key(variant))
      return false unless redis.set(DiscourseTopicRender::PENDING_KEY, "1", nx: true, ex: 90)

      headers = env.slice(*FORWARDED_HEADERS)
      cookies = Rack::Request.new(env).cookies.slice(*VARIANT_COOKIES)
      if cookies.any?
        headers["HTTP_COOKIE"] = cookies.map { |k, v| "#{k}=#{Rack::Utils.escape(v)}" }.join("; ")
      end
      Jobs.enqueue(
        :build_topic_render,
        variant: variant,
        route: route,
        device: helper.is_mobile? ? "mobile" : "desktop",
        headers: headers,
      )
      true
    end

    private_class_method :find, :eligible?, :route_for, :schedule

    def initialize(entry)
      @fragment = entry.fetch("fragment").to_s
      @sprite = entry.fetch("sprite").to_s
      @css = entry.fetch("critical_css").to_s
      @saved = {
        "html" => Array(entry.fetch("html_classes")),
        "body" => Array(entry.fetch("body_classes")),
      }
      @added = {}
    end

    # Adds the layout classes the saved route had, remembering them for removal on reveal.
    def classes(element, live)
      @added[element] = @saved.fetch(element) - live
      live + @added[element]
    end

    def markup
      attributes =
        {
          "data-discourse-route-preview" => "",
          "data-html-classes" => @added["html"]&.join(" "),
          "data-body-classes" => @added["body"]&.join(" "),
        }.filter_map { |name, value| %(#{name}="#{ERB::Util.html_escape(value)}") if value }
      # The preview carries the rules it paints with; the first hides it from visitors without scripts.
      css = "@media (scripting: none){[data-discourse-route-preview]{display:none}}#{@css}"
      <<~HTML.html_safe
        <section #{attributes.join(" ")} inert><style>#{css.gsub("</", "<\\/")}</style><div hidden>#{@sprite}</div>#{@fragment}</section>
      HTML
    end
  end
end
