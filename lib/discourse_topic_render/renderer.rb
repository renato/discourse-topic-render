# frozen_string_literal: true
require_relative "cache"
require "io/wait"
require "open3"

# Renders routes in a Node process that this Ruby process starts on demand.
class DiscourseTopicRender::Renderer
  VIEWPORTS =
    JSON.parse(File.read(File.join(DiscourseTopicRender::ROOT, "script/renderer/viewports.json")))
  SERVER = File.join(DiscourseTopicRender::ROOT, "script/renderer/server.mjs")
  DEADLINE = 8
  # Restarts are cheap once the compiled script is saved, so memory is freed between bursts.
  IDLE = 30
  # Time to start Node and compile the worker before the first render begins.
  STARTUP = 5

  def initialize(worker, deadline: DEADLINE, idle: IDLE)
    @worker = worker
    @deadline = deadline
    @idle = idle
    @lock = Mutex.new
  end

  # Boots the app on the given page and returns the preview entry as JSON.
  def render(html:, route:, device:, stylesheets:)
    request = {
      html: html,
      url: Discourse.base_url + route,
      route: route,
      viewport: VIEWPORTS.fetch(device),
      stylesheets: stylesheets,
    }.to_json
    @lock.synchronize do
      response = exchange(request) || (stop && exchange(request))
      raise "Renderer exited during the render" unless response
      raise response["error"] if response["error"]
      response.fetch("entry")
    end
  end

  def stop
    if @pid == Process.pid
      begin
        Process.kill("KILL", @process.pid) if @process.alive?
      rescue Errno::ESRCH
      end
      @process.join
      @input.close
      @output.close
    end
    @pid = nil
    true
  end

  private

  # Returns nil when the process had already gone idle, so the caller can start another.
  def exchange(request)
    stop if @pid == Process.pid && !@process.alive?
    start if @pid != Process.pid
    @input.puts(request)
    @input.flush
    unless @output.wait_readable(@deadline + STARTUP)
      stop
      raise "render deadline"
    end
    line = @output.gets
    JSON.parse(line) if line
  rescue Errno::EPIPE
    nil
  end

  # Renders run on one thread at the lowest priority, so requests on the host keep their CPU.
  # Without a heap limit V8 collects late and holds about twice the memory, for no speed gain.
  def start
    @input, @output, @process =
      Open3.popen2(
        "node",
        "--single-threaded",
        "--max-old-space-size=384",
        SERVER,
        @worker,
        @idle.to_s,
        @deadline.to_s,
      )
    Process.setpriority(Process::PRIO_PROCESS, @process.pid, 19)
    @pid = Process.pid
  end
end
