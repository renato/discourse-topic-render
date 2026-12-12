# frozen_string_literal: true

require "fileutils"
require "zlib"

module DiscourseTopicRender
  class FileStore
    def initialize(directory, ttl:, budget:)
      @directory = directory
      @ttl = ttl
      @budget = budget
    end

    # Returns the saved data and when it was written, or nil.
    def read(variant)
      path = path_for(variant)
      written_at = File.mtime(path)
      return if written_at <= Time.now - @ttl
      [Zlib.inflate(File.binread(path)).force_encoding(Encoding::UTF_8), written_at]
    rescue Errno::ENOENT, Zlib::Error
      nil
    end

    def write(variant, data)
      FileUtils.mkdir_p(@directory)
      File.atomic_write(path_for(variant)) do |file|
        file.write(Zlib.deflate(data, Zlib::BEST_SPEED))
      end
      prune
    end

    private

    def path_for(variant)
      File.join(@directory, "#{variant}.render")
    end

    # Keeps the newest entries that fit the budget.
    def prune
      cutoff = Time.now - @ttl
      used = 0
      Dir
        .glob(File.join(@directory, "*.render"))
        .map { |path| [File.stat(path), path] }
        .sort_by { |stat, _| -stat.mtime.to_f }
        .each do |stat, path|
          used += stat.size
          File.unlink(path) if stat.mtime <= cutoff || used > @budget
        end
    rescue Errno::ENOENT
      nil
    end
  end
end
