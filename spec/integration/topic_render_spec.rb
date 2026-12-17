# frozen_string_literal: true

RSpec.describe DiscourseTopicRender do
  def helper(accept: "text/html", user_agent: "Mozilla/5.0 (X11; Linux x86_64) Chrome/135.0")
    Middleware::AnonymousCache::Helper.new(
      Rack::MockRequest.env_for(
        "http://#{Discourse.current_hostname}/any-page",
        "HTTP_ACCEPT" => accept,
        "HTTP_USER_AGENT" => user_agent,
      ),
    )
  end

  it "shares a variant across browsers that only differ in their Accept header" do
    expect(described_class.variant(helper(accept: "text/html,*/*;q=0.8"), "/any-page")).to eq(
      described_class.variant(helper, "/any-page"),
    )
    expect(
      described_class.variant(
        helper(user_agent: "Mozilla/5.0 (iPhone) Mobile Safari"),
        "/any-page",
      ),
    ).not_to eq(described_class.variant(helper, "/any-page"))
  end

  describe Jobs::BuildTopicRender do
    fab!(:post)

    let(:variant) { "e" * 64 }
    let(:args) do
      { variant: variant, route: post.topic.relative_url, device: "desktop", headers: {} }
    end
    let(:renderer) { instance_double(DiscourseTopicRender::Renderer) }

    around do |example|
      Dir.mktmpdir do |dir|
        @store = DiscourseTopicRender::FileStore.new(dir, ttl: 60, budget: 1.megabyte)
        example.run
      end
    end

    before do
      SiteSetting.topic_render_enabled = true
      allow(DiscourseTopicRender).to receive(:store).and_return(@store)
      allow(described_class).to receive(:renderer).and_return(renderer)
      Discourse.redis.set(DiscourseTopicRender::PENDING_KEY, "1")
    end

    it "renders the anonymous page without a preview and holds the render slot as long" do
      allow(renderer).to receive(:render) do |html:, route:, device:, stylesheets:|
        expect(html).to include(post.topic.title)
        expect(html).not_to include("data-discourse-route-preview")
        expect([route, device]).to eq([post.topic.relative_url, "desktop"])
        own = stylesheets.find { |sheet| sheet[:href].include?("/discourse-topic-render_") }
        expect(own).to include(media: "all")
        expect(DiscourseTopicRender.stylesheet(own[:href])).to include(
          "data-discourse-route-preview",
        )
        '{"fragment":"new"}'
      end

      described_class.new.execute(args)

      expect(renderer).to have_received(:render)
      data, = @store.read(variant)
      expect(JSON.parse(data)).to include("fragment" => "new")
      expect(Discourse.redis.pttl(DiscourseTopicRender::PENDING_KEY)).to be > 0
    end

    it "keeps the saved preview without rendering while the page stays the same" do
      allow(renderer).to receive(:render).and_return('{"fragment":"new"}')
      described_class.new.execute(args)
      _, rendered_at = @store.read(variant)

      freeze_time 10.seconds.from_now
      described_class.new.execute(args)

      expect(renderer).to have_received(:render).once
      data, written_at = @store.read(variant)
      expect(JSON.parse(data)).to include("fragment" => "new")
      expect(written_at).to be > rendered_at

      post.update_columns(cooked: "<p>A changed post</p>")
      described_class.new.execute(args)

      expect(renderer).to have_received(:render).twice
    end

    it "backs off a failed render" do
      allow(renderer).to receive(:render).and_raise("render deadline")

      described_class.new.execute(args)

      expect(Discourse.redis.ttl(DiscourseTopicRender.skip_key(variant))).to be_between(1, 300)
      expect(Discourse.redis.pttl(DiscourseTopicRender::PENDING_KEY)).to be > 0
    end
  end
end
