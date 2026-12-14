# frozen_string_literal: true

# name: discourse-topic-render
# about: Render public Discourse pages in Sidekiq and show them as previews until Ember boots.
# version: 0.1.0
# authors: Compara Jogos

enabled_site_setting :topic_render_enabled
register_asset "stylesheets/preview.scss"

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

# The preview comes before the stylesheets, so it paints with its own rules while they load.
register_html_builder("server:before-stylesheets") do |controller|
  DiscourseTopicRender::Preview.for(controller)&.markup
end

register_html_builder("server:before-head-close") do |controller|
  if DiscourseTopicRender::Preview.for(controller)
    controller.view_context.render(partial: "common/discourse_preload_stylesheet")
  end
end

after_initialize { require_relative "app/jobs/regular/build_topic_render" }
