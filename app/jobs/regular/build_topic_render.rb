# frozen_string_literal: true

require_relative "../../../lib/discourse_topic_render/renderer"

module Jobs
  class BuildTopicRender < ::Jobs::Base
    sidekiq_options queue: "low", retry: false

    def self.renderer
      @renderer ||= DiscourseTopicRender::Renderer.new(DiscourseTopicRender::WORKER)
    end

    def execute(args)
      return unless SiteSetting.topic_render_enabled
      route = args[:route]
      status, _, html = DiscourseTopicRender.request(route, args[:headers])
      raise "#{route} returned HTTP #{status}" unless status == 200
      store = DiscourseTopicRender.store
      page = DiscourseTopicRender.page_digest(html)
      saved, = store.read(args[:variant])
      if saved && JSON.parse(saved)["page"] == page
        store.write(args[:variant], saved)
        return
      end
      entry =
        self.class.renderer.render(
          html: html,
          route: route,
          device: args[:device],
          stylesheets: DiscourseTopicRender.stylesheets(html),
        )
      store.write(args[:variant], JSON.parse(entry).merge("page" => page).to_json)
    rescue StandardError => error
      # A failing route would otherwise take the render slot on every visit.
      Discourse.redis.setex(DiscourseTopicRender.skip_key(args[:variant]), 300, "1")
      Discourse.warn_exception(error, message: "Topic render failed", env: { route: route })
    ensure
      Discourse.redis.del(DiscourseTopicRender::PENDING_KEY)
    end
  end
end
