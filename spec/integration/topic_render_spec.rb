# frozen_string_literal: true

RSpec.describe DiscourseTopicRender do
  it "retains the public variant across a site JSON cache broadcast" do
    helper = instance_double(Middleware::AnonymousCache::Helper, cache_key: "public variant")
    initial = described_class.variant(helper, "/any-page")
    Site.clear_anon_cache!
    expect(described_class.variant(helper, "/any-page")).to eq(initial)
  end

  it "keeps the variant across a signup and an unrelated post edit" do
    helper = instance_double(Middleware::AnonymousCache::Helper, cache_key: "public variant")
    initial = described_class.variant(helper, "/any-page")
    Fabricate(:user)
    Fabricate(:post).update_column(:cooked, "<p>Updated</p>")
    expect(described_class.variant(helper, "/any-page")).to eq(initial)
  end

  context "when a queued job outlives its admission window" do
    let(:variant) { "e" * 64 }
    let(:args) { { ticket: SecureRandom.hex(16), variant: variant, headers: {}, route: "/example", device: "desktop" } }
    let(:worker) { Jobs::BuildTopicRender.new }

    around do |example|
      Dir.mktmpdir do |dir|
        @store = DiscourseTopicRender::FileStore.new(dir, ttl: 60, budget: 8192)
        example.run
      end
    end

    before do
      SiteSetting.topic_render_enabled = true
      allow(DiscourseTopicRender).to receive(:store).and_return(@store)
      allow(worker).to receive(:fresh_public_input).and_return("current public input")
    end

    it "rebuilds from fresh anonymous input without a pending ticket or input hint" do
      renderer = double
      allow(Jobs::BuildTopicRender).to receive(:renderer).and_return(renderer)
      expect(renderer).to receive(:render).with(hash_including("html" => "current public input")).and_return("new")
      worker.execute(args)
      expect(@store.read(variant: variant)).to eq("new")
    end

    it "preserves a competing publication made during a cold render" do
      renderer = double
      allow(Jobs::BuildTopicRender).to receive(:renderer).and_return(renderer)
      expect(renderer).to receive(:render) do
        @store.publish(variant: variant, html: "winner", expected_mtime: nil)
        "late"
      end
      worker.execute(args)
      expect(@store.read(variant: variant)).to eq("winner")
    end
  end

  it "backs off oversized results for the same document and releases the render slot" do
    require_relative "../../lib/discourse_topic_render/renderer"
    SiteSetting.topic_render_enabled = true
    ticket = SecureRandom.hex(16)
    input = { variant: "a" * 64, html: "admitted HTML" }
    Discourse.redis.setex("topic-render:pending", 90, ticket)
    Discourse.redis.setex("topic-render:input:#{ticket}", 90, Zlib.deflate(input.to_json))
    html = "x" * DiscourseTopicRender::FileStore::MAX_HTML_SIZE
    renderer = instance_double(DiscourseTopicRender::Renderer, render: html)
    allow(Jobs::BuildTopicRender).to receive(:renderer).and_return(renderer)

    Jobs::BuildTopicRender.new.execute(ticket: ticket)

    expect(Discourse.redis.ttl("topic-render:skip:#{input[:variant]}")).to be_between(1, 300)
    expect(Discourse.redis.get("topic-render:pending")).to be_nil
  end
end
