# frozen_string_literal: true

require "open3"
require "tmpdir"

module DiscourseTopicRender
  class RendererBuild
    def initialize(plugin_root)
      @plugin_root = plugin_root
      @origin = URI(Discourse.base_url + "/")
      @app = ActionDispatch::Static.new(Rails.application, Rails.public_path.to_s)
    end

    def build
      scripts = File.join(@plugin_root, "script")
      system("npm", "ci", "--no-audit", "--no-fund", chdir: File.join(scripts, "renderer"), exception: true)
      parent = File.join(@plugin_root, "renderer")
      FileUtils.mkdir_p(parent)
      Dir.mktmpdir("build-", parent) do |tmp|
        url = @origin
        5.times do
          status, headers, html = request(url)
          if status == 200
            File.binwrite(File.join(tmp, "input.html"), html)
            break
          end
          raise "Cannot build the anonymous document (HTTP #{status})" unless (300..399).cover?(status)
          url = URI.join(url, headers.fetch("location"))
        end
        raise "Anonymous homepage did not resolve" unless File.file?(File.join(tmp, "input.html"))
        worker = File.join(tmp, "worker.js")
        command = [
          "node", File.join(scripts, "renderer/prepare.mjs"), File.join(tmp, "input.html"),
          url.to_s, worker, Rails.root.join("frontend/discourse/dist").to_s
        ]
        Open3.popen2(*command) do |input, output, process|
          output.each_line do |line|
            asset = URI(JSON.parse(line))
            status, _, body = request(asset)
            raise "Cannot read renderer asset #{asset.path} (HTTP #{status})" unless status == 200
            input.puts(JSON.generate(body.force_encoding(Encoding::UTF_8)))
          end
          raise "Renderer compilation failed" unless process.value.success?
        end
        snapshot = File.join(tmp, "renderer.snapshot")
        system(RbConfig.ruby, File.join(scripts, "build-snapshot.rb"), worker, snapshot, exception: true)
        version = Digest::SHA256.file(snapshot).hexdigest
        # Publish only complete builds. Existing workers can finish on their previous snapshot.
        release = File.join(parent, version)
        unless File.directory?(release)
          artifact = File.join(tmp, "release")
          Dir.mkdir(artifact)
          FileUtils.mv([snapshot, File.join(tmp, "config.json")], artifact)
          File.write(File.join(artifact, "version"), version)
          File.rename(artifact, release)
        end
        link = File.join(tmp, "current")
        File.symlink(release, link)
        File.rename(link, File.join(parent, "release"))
      end
    end

    private

    def request(uri)
      base = Discourse.base_path
      unless uri.scheme == @origin.scheme && uri.host == @origin.host && uri.port == @origin.port &&
               (uri.path == base || uri.path.start_with?(base + "/"))
        raise "Renderer asset is outside the site"
      end
      env = Rack::MockRequest.env_for(uri.to_s,
        "SCRIPT_NAME" => base, "PATH_INFO" => uri.path.delete_prefix(base),
        "HTTP_ACCEPT" => "text/html,*/*", "REMOTE_ADDR" => "127.0.0.1",
        "discourse.request_tracker.skip" => true,
        Integration::REFRESH_INPUT => {},
      )
      status, headers, stream = @app.call(env)
      body = +"".b
      stream.each { |part| body << part.b }
      [status, headers, body]
    ensure
      stream.close if stream.respond_to?(:close)
    end
  end
end
