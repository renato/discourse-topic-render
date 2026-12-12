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

  it "reads the saved entry after reopening" do
    @store.write(variant, "olá")
    reopened = described_class.new(@dir, ttl: 60, budget: 8192)
    data, written_at = reopened.read(variant)
    expect(data).to eq("olá")
    expect(written_at).to be_within(5.seconds).of(Time.now)
  end

  it "rejects expired, corrupt and missing entries" do
    expect(@store.read(variant)).to be_nil
    @store.write(variant, "page")
    path = File.join(@dir, "#{variant}.render")
    File.utime(Time.now - 61, Time.now - 61, path)
    expect(@store.read(variant)).to be_nil
    File.binwrite(path, "incomplete")
    expect(@store.read(variant)).to be_nil
    expect { @store.read("../escape") }.to raise_error(ArgumentError)
  end

  it "rejects oversized entries and keeps the prior one" do
    @store.write(variant, "saved")
    over_budget = Random.new(42).bytes(8192)
    expect { @store.write(variant, over_budget) }.to raise_error(described_class::EntryTooLarge)
    expect(@store.read(variant).first).to eq("saved")
  end

  it "bounds separate variants and leaves a prior file intact on a failed rename" do
    [variant, document, "c" * 64].each { |key| @store.write(key, key) }
    expect(Dir.glob(File.join(@dir, "*.render")).size).to eq(2)
    allow(File).to receive(:rename).and_raise(Errno::ENOSPC)
    expect { @store.write("c" * 64, "replacement") }.to raise_error(Errno::ENOSPC)
    expect(@store.read("c" * 64).first).to eq("c" * 64)
  end

  it "only exposes complete entries during concurrent replacements" do
    pages = ["a" * 16_000, "z" * 32_000]
    @store.write(variant, pages.first)
    writers = pages.map { |page| Thread.new { 20.times { @store.write(variant, page) } } }
    100.times { expect(pages).to include(@store.read(variant).first) }
    writers.each(&:value)
  end
end
