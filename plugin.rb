# frozen_string_literal: true

# name: discourse-topic-render
# about: Render public Discourse pages in Sidekiq and cache the full HTML.
# version: 0.1.0
# authors: Compara Jogos

enabled_site_setting :topic_render_enabled

require_relative "lib/discourse_topic_render/cache"
