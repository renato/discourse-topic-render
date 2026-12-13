# frozen_string_literal: true

# name: discourse-topic-render
# about: Render public Discourse pages in Sidekiq and show them as previews until Ember boots.
# version: 0.1.0
# authors: Compara Jogos

enabled_site_setting :topic_render_enabled
register_asset "stylesheets/preview.scss"

# Cuts the heap of each render by a third or more without slowing other V8 work.
# Must run before any context exists.
MiniRacer::Platform.set_flags!(:optimize_for_size)

require_relative "lib/discourse_topic_render/cache"
require_relative "lib/discourse_topic_render/preview"

register_modifier(:html_classes) do |classes, controller|
  DiscourseTopicRender::Preview.for(controller)&.classes("html", classes) || classes
end

register_modifier(:body_classes) do |classes, controller|
  DiscourseTopicRender::Preview.for(controller)&.classes("body", classes) || classes
end

register_modifier(:include_splash_screen) do |include_splash, controller|
  include_splash && !DiscourseTopicRender::Preview.for(controller)
end

register_html_builder("server:after-main") do |controller|
  DiscourseTopicRender::Preview.for(controller)&.markup
end

after_initialize { require_relative "app/jobs/regular/build_topic_render" }
