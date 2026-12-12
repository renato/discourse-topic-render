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

  it "retains the public variant across a site JSON cache broadcast" do
    initial = described_class.variant(helper, "/any-page")
    Site.clear_anon_cache!
    expect(described_class.variant(helper, "/any-page")).to eq(initial)
  end

  it "keeps the variant across a signup and an unrelated post edit" do
    initial = described_class.variant(helper, "/any-page")
    Fabricate(:user)
    Fabricate(:post).update_column(:cooked, "<p>Updated</p>")
    expect(described_class.variant(helper, "/any-page")).to eq(initial)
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

    it "renders the anonymous page without a preview and frees the render slot" do
      allow(renderer).to receive(:render) do |html:, route:, device:|
        expect(html).to include(post.topic.title)
        expect(html).not_to include("data-discourse-route-preview")
        expect([route, device]).to eq([post.topic.relative_url, "desktop"])
        { "fragment" => "new" }
      end

      described_class.new.execute(args)

      expect(renderer).to have_received(:render)
      data, = @store.read(variant)
      expect(JSON.parse(data)).to eq("fragment" => "new")
      expect(Discourse.redis.get(DiscourseTopicRender::PENDING_KEY)).to be_nil
    end

    it "skips a preview that is already fresh" do
      @store.write(variant, "{}")
      allow(renderer).to receive(:render)
      described_class.new.execute(args)
      expect(renderer).not_to have_received(:render)
    end

    it "backs off a rejected route and frees the render slot" do
      allow(renderer).to receive(:render).and_raise(
        DiscourseTopicRender::Renderer::Rejected,
        "render deadline",
      )

      described_class.new.execute(args)

      expect(Discourse.redis.ttl(DiscourseTopicRender.skip_key(variant))).to be_between(1, 300)
      expect(Discourse.redis.get(DiscourseTopicRender::PENDING_KEY)).to be_nil
    end

    it "raises unexpected errors after backing off" do
      allow(renderer).to receive(:render).and_raise(NoMethodError)
      expect { described_class.new.execute(args) }.to raise_error(NoMethodError)
      expect(Discourse.redis.get(DiscourseTopicRender.skip_key(variant))).to eq("1")
    end
  end
end
