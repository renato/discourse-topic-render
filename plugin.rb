# frozen_string_literal: true

# name: discourse-topic-render
# about: Render public Discourse pages in Sidekiq and cache the full HTML.
# version: 0.1.0
# authors: Compara Jogos

enabled_site_setting :topic_render_enabled
register_asset "stylesheets/preview.scss"

require_relative "lib/discourse_topic_render/cache"
require_relative "lib/discourse_topic_render/integration"

after_initialize do
  require_relative "app/jobs/regular/build_topic_render"
  Middleware::AnonymousCache::Helper.prepend(DiscourseTopicRender::Integration)
end
