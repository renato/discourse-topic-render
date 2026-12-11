# frozen_string_literal: true
module Jobs
  class BuildTopicRender < ::Jobs::Base
    cluster_concurrency 1
    sidekiq_options queue: "low", retry: false
    def self.renderer
      require_relative "../../../lib/discourse_topic_render/renderer"
      @renderer ||= begin
        dir = DiscourseTopicRender::RELEASE
        snapshot = MiniRacer::Snapshot.load(File.binread(File.join(dir,"renderer.snapshot")))
        DiscourseTopicRender::Renderer.new(JSON.parse(File.read(File.join(dir,"config.json"))),snapshot)
      end
    end

    def execute(args)
      ticket = args.fetch(:ticket)
      return unless SiteSetting.topic_render_enabled
      bytes = Discourse.redis.get("topic-render:input:#{ticket}")
      hint = bytes ? JSON.parse(Zlib.inflate(bytes)) : {}
      job = hint.merge(args.stringify_keys)
      return unless job["variant"] # An expired ticket-only job from before the upgrade.

      variant = job.fetch("variant")
      store = DiscourseTopicRender.store
      version = store.version(variant: variant)
      if job["expected_mtime"]
        return unless version == job["expected_mtime"]
      elsif version && store.read(variant: variant)
        return
      end

      job["html"] ||= fresh_public_input(job)
      raise "Public variant unavailable" unless job["html"]
      html = self.class.renderer.render(job)
      store.publish(variant: variant, html: html, expected_mtime: version)
    rescue StandardError => error
      Discourse.redis.setex("topic-render:skip:#{variant}", 300, "1") if variant
      Rails.logger.warn("Discourse HTML render rejected: #{error.class} #{error.message.to_s.truncate(180)}")
    ensure
      if ticket
        Discourse.redis.del("topic-render:input:#{ticket}")
        DiscourseTopicRender.release_slot(ticket)
      end
    end

    private

    def fresh_public_input(job)
      route = job.fetch("route")
      env = Rack::MockRequest.env_for(
        Discourse.base_url + route,
        job.fetch("headers").merge(
          "HTTP_HOST" => Discourse.current_hostname_with_port,
          "REQUEST_URI" => Discourse.base_path + route,
          "SCRIPT_NAME" => Discourse.base_path,
          "PATH_INFO" => route,
          "REMOTE_ADDR" => "127.0.0.1",
          "discourse.request_tracker.skip" => true,
          "HTTP_DISCOURSE_TRACK_VIEW" => "0",
        ),
      )
      capture = { variant: job.fetch("variant") }
      env[DiscourseTopicRender::Integration::REFRESH_INPUT] = capture
      status, _, body = Rails.application.call(env)
      body.each { |_chunk| }
      capture[:html] if status == 200
    ensure
      body.close if body.respond_to?(:close)
    end
  end
end
