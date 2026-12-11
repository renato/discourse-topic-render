# frozen_string_literal: true

require "fileutils"
require "zlib"

module DiscourseTopicRender
  class FileStore
    class EntryTooLarge < StandardError
    end

    DIGEST = /\A[0-9a-f]{64}\z/
    MAX_ENTRY_SIZE = 2 * 1024 * 1024
    MAX_HTML_SIZE = 4 * 1024 * 1024

    def initialize(directory, ttl:, budget:)
      @directory = directory
      @ttl = ttl
      @budget = budget
    end

    def read(variant:)
      File.open(path_for(variant), "rb") do |file|
        stat = file.stat
        next if stat.mtime <= Time.now - @ttl || stat.size > MAX_ENTRY_SIZE
        key = file.read(64)
        next unless DIGEST.match?(key)
        html = Zlib.inflate(file.read).force_encoding(Encoding::UTF_8)
        yield(stat.mtime) if block_given?
        html
      end
    rescue Errno::ENOENT, Zlib::Error
      nil
    end

    def version(variant:)
      File.mtime(path_for(variant)).to_r.to_s
    rescue Errno::ENOENT
      nil
    end

    def publish(variant:, html:, expected_mtime: :unconditional)
      path = path_for(variant)
      raise EntryTooLarge, "HTML exceeds the cache entry limit" if html.bytesize >= MAX_HTML_SIZE
      # Keep the v1 fixed-width prefix so existing seven-day entries remain readable.
      payload = variant.b + Zlib.deflate(html, Zlib::BEST_SPEED)
      if payload.bytesize > MAX_ENTRY_SIZE || charge(payload.bytesize) > @budget
        raise EntryTooLarge, "Compressed HTML exceeds the cache entry limit"
      end

      FileUtils.mkdir_p(@directory, mode: 0o700)
      File.open(File.join(@directory, ".lock"), File::RDWR | File::CREAT, 0o600) do |lock|
        lock.flock(File::LOCK_EX)
        return false if expected_mtime != :unconditional && version(variant: variant) != expected_mtime
        pending = File.join(@directory, ".pending")
        begin
          File.open(pending, "wb", 0o600) { |file| file.write(payload) }
          prune(path, charge(payload.bytesize))
          File.rename(pending, path)
        ensure
          File.unlink(pending) if File.exist?(pending)
        end
      end
    end

    private

    def path_for(variant)
      raise ArgumentError, "invalid variant digest" unless DIGEST.match?(variant)
      File.join(@directory, "#{variant}.render")
    end

    # Charge at least one filesystem block so tiny entries also have a bound.
    def charge(size)
      ((size + 4095) / 4096) * 4096
    end

    def prune(replacement, used)
      cutoff = Time.now - @ttl
      entries = Dir.glob(File.join(@directory, "*.render")).filter_map do |path|
        next if path == replacement
        stat = File.stat(path)
        [stat.mtime, path, charge(stat.size)]
      end
      entries.sort_by(&:first).reverse_each do |mtime, path, size|
        if mtime <= cutoff || used + size > @budget
          File.unlink(path)
        else
          used += size
        end
      end
    end
  end
end
