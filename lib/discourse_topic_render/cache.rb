# frozen_string_literal: true
require "zlib"
require "digest"
require_relative "file_store"
module DiscourseTopicRender
  ROOT = File.expand_path("../..", __dir__)
  RELEASE = File.join(ROOT, "renderer", "release")
  TTL = 7.days
  BUDGET = 256.megabytes
  TOKENS = %w[Discourse-CSP-Nonce-Placeholder Discourse-Track-View-Session-Id-Placeholder].freeze
  def self.store
    tenant = Digest::SHA256.hexdigest(RailsMultisite::ConnectionManagement.current_db)
    root = ENV.fetch("DISCOURSE_RENDER_CACHE_DIR") { Rails.root.join("tmp", "discourse-topic-render") }
    FileStore.new(File.join(root, "v1", tenant), ttl: TTL.to_i, budget: BUDGET)
  end

  def self.release
    @release ||= File.read(File.join(RELEASE, "version")).strip
  rescue Errno::ENOENT
    nil
  end

  def self.variant(helper, route)
    # Only durable inputs belong here. Discourse rebroadcasts /site_json on boot.
    variant = [
      release, Discourse.base_url, route, helper.cache_key, Discourse.git_version,
      Discourse.assets_digest, SiteSetting.base_font, DiscourseFonts::VERSION,
      Discourse.asset_host, "v13"
    ]
    Digest::SHA256.hexdigest(variant.to_json)
  end

  def self.release_slot(ticket)
    # DiscourseRedis prefixes EVAL keys via EvalHelper.
    RELEASE_SLOT.eval(Discourse.redis, [Discourse.redis.namespace_key("topic-render:pending")], [ticket])
  rescue Redis::BaseError
    nil # The lease expires independently.
  end
  RELEASE_SLOT = DiscourseRedis::EvalHelper.new("if redis.call('get',KEYS[1])==ARGV[1] then return redis.call('del',KEYS[1]) end")
end
