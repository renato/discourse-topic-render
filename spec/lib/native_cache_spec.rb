# frozen_string_literal: true

require_relative "../../lib/discourse_topic_render/integration"

RSpec.describe DiscourseTopicRender::Integration do
  let(:native_helper) do
    Class.new do
      attr_writer :response

      def cache_duration
        30
      end

      def cached(_env)
        @response
      end

      def cache(response, _env)
        status, headers, body = response
        @response = [status, headers.reject { |key| key == "Set-Cookie" }, body]
        response
      end
    end.prepend(described_class).new
  end

  before do
    allow(native_helper).to receive(:render_route).and_return("/a-page")
  end

  it "preserves native hits that the renderer did not admit" do
    response = [200, { "Content-Type" => "text/html", "Set-Cookie" => "native=value" }, ["native body"]]
    env = {}
    expect(native_helper.cached(env)).to be_nil
    native_helper.cache(response, env)
    cached = native_helper.cached({})
    expect(cached.last).to eq(["native body"])
    expect(cached[1]).not_to have_key("Set-Cookie")
  end

  context "when the native admission threshold skips storage" do
    let(:html) { '<script id="data-preloaded">public route</script>' }
    let(:headers) do
      {
        "Content-Type" => "text/html",
        "X-Discourse-Cached" => "skip",
        "Discourse-CSP-Nonce-Placeholder" => "nonce-placeholder",
        "Discourse-Track-View-Session-Id-Placeholder" => "view-placeholder",
      }
    end
    let(:variant) { "a" * 64 }

    around do |example|
      Dir.mktmpdir do |dir|
        @cache_directory = dir
        example.run
      end
    end

    before do
      store = DiscourseTopicRender::FileStore.new(@cache_directory, ttl: 60, budget: 1.megabyte)
      allow(DiscourseTopicRender).to receive(:store).and_return(store)
      allow(DiscourseTopicRender).to receive(:variant).with(native_helper, "/a-page").and_return(variant)
      expect(native_helper).not_to receive(:schedule_render)
    end

    it "reuses a saved render of the authorized document" do
      DiscourseTopicRender.store.publish(variant: variant, html: "saved preview")
      response = native_helper.cache([200, headers, [html]], {})
      expect(response[1]["X-Discourse-Render-Path"]).to eq("after-controller")
      expect(response[2]).to eq(["saved preview"])
    end

    it "reuses the public preview after the live document changes" do
      DiscourseTopicRender.store.publish(variant: variant, html: "old preview")
      response = native_helper.cache([200, headers, [html]], {})
      expect(response[1]["X-Topic-Render"]).to eq("plugin-hit")
      expect(response[2]).to eq(["old preview"])
    end
  end

  it "passes through previously cached documents without an admission marker" do
    native_helper.response = [200, {}, ["unmarked"]]
    allow(native_helper).to receive(:usable_document?).and_return(true)
    expect(native_helper.cached({}).last).to eq(["unmarked"])
  end
end
