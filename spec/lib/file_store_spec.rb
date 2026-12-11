# frozen_string_literal: true

require "tmpdir"
require_relative "../../lib/discourse_topic_render/file_store"

RSpec.describe DiscourseTopicRender::FileStore do
  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      @store = described_class.new(dir, ttl: 60, budget: 8192)
      example.run
    end
  end

  let(:variant) { "a" * 64 }
  let(:document) { "b" * 64 }

  it "reads the saved public variant after reopening" do
    @store.publish(variant: variant, html: "olá")
    reopened = described_class.new(@dir, ttl: 60, budget: 8192)
    expect(reopened.read(variant: variant)).to eq("olá")
  end

  it "rejects expired, corrupt and missing entries" do
    expect(@store.read(variant: variant)).to be_nil
    @store.publish(variant: variant, html: "page")
    path = File.join(@dir, "#{variant}.render")
    File.utime(Time.now - 61, Time.now - 61, path)
    expect(@store.read(variant: variant)).to be_nil
    File.binwrite(path, document + "incomplete")
    expect(@store.read(variant: variant)).to be_nil
    expect { @store.read(variant: "../escape") }.to raise_error(ArgumentError)
  end

  it "only refreshes the publication that triggered the job" do
    @store.publish(variant: variant, html: "old")
    stamp = nil
    @store.read(variant: variant) { |mtime| stamp = mtime.to_r.to_s }
    path = File.join(@dir, "#{variant}.render")
    File.utime(Time.now - 10, Time.now - 10, path)
    expect(@store.publish(variant: variant, html: "late", expected_mtime: stamp)).to be(false)
    current = File.mtime(path).to_r.to_s
    @store.publish(variant: variant, html: "fresh", expected_mtime: current)
    expect(@store.read(variant: variant)).to eq("fresh")
  end

  it "signals oversized publications to the job and keeps the prior entry" do
    @store.publish(variant: variant, html: "saved")
    expect { @store.publish(variant: variant, html: "x" * described_class::MAX_HTML_SIZE) }
      .to raise_error(described_class::EntryTooLarge)
    over_budget = Random.new(42).bytes(8192)
    expect { @store.publish(variant: variant, html: over_budget) }
      .to raise_error(described_class::EntryTooLarge)
    expect(@store.read(variant: variant)).to eq("saved")
  end

  it "bounds separate variants and leaves a prior file intact on a failed rename" do
    [variant, document, "c" * 64].each { |key| @store.publish(variant: key, html: key) }
    expect(Dir.glob(File.join(@dir, "*.render")).size).to eq(2)
    allow(File).to receive(:rename).and_raise(Errno::ENOSPC)
    expect { @store.publish(variant: "c" * 64, html: "replacement") }.to raise_error(Errno::ENOSPC)
    expect(@store.read(variant: "c" * 64)).to eq("c" * 64)
  end

  it "only exposes complete documents during concurrent replacements" do
    pages = ["a" * 16000, "z" * 32000]
    @store.publish(variant: variant, html: pages.first)
    writers = pages.map { |page| Thread.new { 20.times { @store.publish(variant: variant, html: page) } } }
    100.times { expect(pages).to include(@store.read(variant: variant)) }
    writers.each(&:value)
  end
end
