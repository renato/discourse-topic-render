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

  def initialize(
    worker,
    deadline: DEADLINE,
    idle: IDLE,
    stylesheet: DiscourseTopicRender.method(:stylesheet)
  )
    @worker = worker
    @deadline = deadline
    @idle = idle
    @stylesheet = stylesheet
    @lock = Mutex.new
  end

  # Boots the app on the given page and returns the preview entry as JSON.
  def render(html:, route:, device:, stylesheets:)
    request = {
      html: html,
      url: Discourse.base_url + route,
      route: route,
      viewport: VIEWPORTS.fetch(device),
    }
    @lock.synchronize do
      response = exchange(request, stylesheets) || (stop && exchange(request, stylesheets))
      raise "Renderer exited during the render" unless response
      if response["error"]
        @sent = Set.new
        raise response["error"]
      end
      @sent = stylesheets.to_set { it[:href] }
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
  def exchange(request, stylesheets)
    stop if @pid == Process.pid && !@process.alive?
    start if @pid != Process.pid
    # The process keeps the stylesheets of its last render, which their URLs identify.
    links =
      stylesheets.map do |sheet|
        @sent.include?(sheet[:href]) ? sheet : sheet.merge(css: @stylesheet.call(sheet[:href]))
      end
    @input.puts(request.merge(stylesheets: links).to_json)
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
    @sent = Set.new
  end
end
