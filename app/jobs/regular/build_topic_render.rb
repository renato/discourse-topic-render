# frozen_string_literal: true

require_relative "../../../lib/discourse_topic_render/renderer"

module Jobs
  class BuildTopicRender < ::Jobs::Base
    cluster_concurrency 1
    sidekiq_options queue: "low", retry: false

    def self.renderer
      @renderer ||=
        begin
          dir = DiscourseTopicRender::RELEASE
          snapshot = MiniRacer::Snapshot.load(File.binread(File.join(dir, "renderer.snapshot")))
          config = JSON.parse(File.read(File.join(dir, "config.json")))
          DiscourseTopicRender::Renderer.new(config, snapshot)
        end
    end

    def execute(args)
      variant = args[:variant]
      return unless SiteSetting.topic_render_enabled
      store = DiscourseTopicRender.store
      _, written_at = store.read(variant)
      return if written_at && written_at > SiteSetting.topic_render_revalidate_seconds.seconds.ago

      route = args[:route]
      status, _, html = DiscourseTopicRender.request(route, args[:headers])
      unless status == 200
        raise DiscourseTopicRender::Renderer::Rejected, "#{route} returned HTTP #{status}"
      end
      html.force_encoding(Encoding::UTF_8)
      entry = self.class.renderer.render(html: html, route: route, device: args[:device])
      store.write(variant, entry.to_json)
    rescue StandardError => error
      # A failing route would otherwise take the render slot on every visit.
      Discourse.redis.setex(DiscourseTopicRender.skip_key(variant), 300, "1") if variant
      case error
      when DiscourseTopicRender::Renderer::Rejected, DiscourseTopicRender::FileStore::EntryTooLarge
        Rails.logger.warn("Topic render rejected: #{error.message.to_s.truncate(180)}")
      else
        raise
      end
    ensure
      Discourse.redis.del(DiscourseTopicRender::PENDING_KEY)
    end
  end
end
