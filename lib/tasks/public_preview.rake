# frozen_string_literal: true

namespace :public_preview do
  desc "Compile the preview renderer with the installed Discourse and theme assets"
  task build: :environment do
    require_relative "../discourse_topic_render/renderer_build"

    DiscourseTopicRender::RendererBuild.new(DiscourseTopicRender::ROOT).build
  end
end

Rake::Task["assets:precompile"].enhance do
  if ENV["SKIP_DB_AND_REDIS"] != "1" && SiteSetting.topic_render_enabled && !SiteSetting.login_required
    Rake::Task["public_preview:build"].invoke
  end
end
