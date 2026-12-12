# frozen_string_literal: true
require_relative "cache"
require "mini_racer"

class DiscourseTopicRender::Renderer
  VIEWPORTS =
    JSON.parse(File.read(File.join(DiscourseTopicRender::ROOT, "script/renderer/viewports.json")))
  DEADLINE = 8

  def initialize(snapshot)
    @snapshot = snapshot
  end

  # Boots the app on the given page and returns the preview entry as JSON.
  def render(html:, route:, device:)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + DEADLINE
    ctx = MiniRacer::Context.new(snapshot: @snapshot, timeout: DEADLINE * 1000)
    ctx.call("initializeDOMRuntime")
    ctx.call("boot", html, Discourse.base_url + route, VIEWPORTS.fetch(device))
    until ctx.call("tick", route)
      raise "render deadline" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      sleep 0.001
    end
    ctx.call("serializeRoute", route)
  ensure
    ctx&.dispose
  end
end
