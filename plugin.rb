# frozen_string_literal: true

# name: discourse-topic-render
# about: Render public Discourse pages in Sidekiq and cache the full HTML.
# version: 0.1.0
# authors: Compara Jogos

enabled_site_setting :topic_render_enabled
register_asset "stylesheets/preview.scss"

require_relative "lib/discourse_topic_render/cache"
require_relative "lib/discourse_topic_render/integration"

require_relative "lib/discourse_topic_render/member_preview"
require_relative "lib/discourse_topic_render/font_preload"

register_html_builder("server:before-script-load") do |controller|
  if (href = DiscourseTopicRender::FontPreload.href)
    controller.helpers.tag.link(rel: "preload", as: "font", type: "font/woff2", crossorigin: "anonymous", href: href)
  end
end

register_modifier(:member_route_document) do |document, controller|
  document || DiscourseTopicRender::MemberPreview.document(controller)
end

after_initialize do
  require_relative "app/jobs/regular/build_topic_render"
  Middleware::AnonymousCache::Helper.prepend(DiscourseTopicRender::Integration)
end
