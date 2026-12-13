# frozen_string_literal: true

require "open3"
require "tmpdir"
require_relative "cache"

module DiscourseTopicRender
  # Bundles the app the anonymous homepage loads into the script the renderer boots.
  def self.build_renderer
    scripts = File.join(ROOT, "script", "renderer")
    system("npm", "ci", "--no-audit", "--no-fund", chdir: scripts, exception: true)
    FileUtils.mkdir_p(File.dirname(WORKER))
    Dir.mktmpdir("build-", File.dirname(WORKER)) do |tmp|
      status, _, html = request("/", "HTTP_ACCEPT" => "text/html")
      raise "Cannot build from the anonymous homepage (HTTP #{status})" unless status == 200
      File.write(File.join(tmp, "input.html"), html)
      worker = File.join(tmp, "worker.js")
      command = [
        "node",
        File.join(scripts, "prepare.mjs"),
        File.join(tmp, "input.html"),
        Discourse.base_url + "/",
        worker,
      ]
      Open3.popen2(*command) do |input, output, process|
        output.each_line do |line|
          path = URI(JSON.parse(line)).path.delete_prefix(Discourse.base_path)
          status, _, body = request(path, "HTTP_ACCEPT" => "*/*")
          raise "Cannot read renderer asset #{path} (HTTP #{status})" unless status == 200
          input.puts(JSON.generate(body))
        end
        raise "Renderer compilation failed" unless process.value.success?
      end
      # Running renderers keep the script they loaded.
      File.rename(worker, WORKER)
    end
  end
end
