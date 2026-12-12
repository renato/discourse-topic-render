# frozen_string_literal: true

require "tmpdir"
require_relative "../../lib/discourse_topic_render/file_store"

RSpec.describe DiscourseTopicRender::FileStore do
  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      example.run
    end
  end

  let(:store) { described_class.new(@dir, ttl: 60, budget: 120) }
  let(:variant) { "a" * 64 }

  it "reads the saved entry" do
    store.write(variant, "olá")
    data, written_at = described_class.new(@dir, ttl: 60, budget: 120).read(variant)
    expect(data).to eq("olá")
    expect(written_at).to be_within(5.seconds).of(Time.now)
  end

  it "ignores expired, corrupt and missing entries" do
    expect(store.read(variant)).to be_nil
    store.write(variant, "page")
    path = File.join(@dir, "#{variant}.render")
    File.utime(Time.now - 61, Time.now - 61, path)
    expect(store.read(variant)).to be_nil
    File.binwrite(path, "incomplete")
    expect(store.read(variant)).to be_nil
  end

  it "keeps the newest entries within the budget" do
    keys = %w[b c d].map { |letter| letter * 64 }
    keys.each_with_index do |key, index|
      store.write(key, Random.new(index).bytes(40))
      File.utime(Time.now - 10 + index, Time.now - 10 + index, File.join(@dir, "#{key}.render"))
    end
    expect(keys.map { |key| store.read(key).present? }).to eq([false, true, true])
  end
end
