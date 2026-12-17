# frozen_string_literal: true

RSpec.describe "Topic render previews", type: :request do
  fab!(:member, :user)
  fab!(:post)

  let(:headers) do
    {
      "HTTP_USER_AGENT" =>
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/135.0.0.0 Safari/537.36",
      "ACCEPT" => "text/html",
    }
  end
  let(:variant) { "a" * 64 }
  let(:entry) do
    {
      "fragment" => "<p>Saved C:\\0 ação</p>",
      "html_classes" => ["has-sidebar-page"],
      "body_classes" => %w[archetype-regular tag-"><b>],
      "sprite" => %(<svg><symbol id="far-heart"></symbol></svg>),
      "critical_css" => %(.saved { content: "</style><b>"; }),
    }
  end
  let(:store) { DiscourseTopicRender::FileStore.new(@dir, ttl: 60, budget: 1.megabyte) }

  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      example.run
    end
  end

  before do
    SiteSetting.topic_render_enabled = true
    allow(DiscourseTopicRender).to receive(:release).and_return("test")
    allow(DiscourseTopicRender).to receive(:store).and_return(store)
  end

  def page
    Nokogiri.HTML5(response.body)
  end

  context "with a saved preview" do
    before do
      allow(DiscourseTopicRender).to receive(:variant).and_return(variant)
      store.write(variant, entry.to_json)
    end

    it "shows it with its own styles before the stylesheets of an anonymous page" do
      get post.topic.relative_url, headers: headers

      expect(response.headers["X-Topic-Render"]).to eq("hit")
      preview = page.at_css("section[data-discourse-route-preview][inert]")
      expect(page.at_css("[data-discourse-route-preview] ~ discourse-assets")).to be_present
      expect(page.at_css("[data-discourse-route-preview] ~ section#main")).to be_present
      expect(preview.at_css("style").text).to include(%(.saved { content: "<\\/style><b>"; }))
      expect(page.at_css("head link[rel=preload][as=style]")).to be_present
      expect(preview.at_css("p").text).to eq("Saved C:\\0 ação")
      expect(preview.at_css("div[hidden] symbol#far-heart")).to be_present
      expect(page.at_css("html")["class"].split).to include("has-sidebar-page")
      expect(page.at_css("body")["class"].split).to include("archetype-regular", 'tag-"><b>')
      expect(preview["data-html-classes"]).to eq("has-sidebar-page")
      expect(preview["data-body-classes"]).to eq('archetype-regular tag-"><b>')
      expect(page.at_css("body b")).to be_nil
    end

    it "serves the page without a preview when the saved entry is malformed" do
      store.write(variant, entry.except("sprite").to_json)
      get post.topic.relative_url, headers: headers
      expect(response.status).to eq(200)
      expect(page.at_css("[data-discourse-route-preview]")).to be_nil
    end

    it "skips the splash screen" do
      request =
        ActionDispatch::Request.new(
          DiscourseTopicRender::Preview::ENV_KEY => DiscourseTopicRender::Preview.new(entry),
        )
      controller = instance_double(ApplicationController, request: request)
      expect(
        DiscoursePluginRegistry.apply_modifier(:include_splash_screen, true, controller),
      ).to eq(false)
    end

    it "shows the member their own page around the anonymous preview" do
      member.user_option.update!(homepage_id: 5)
      sign_in(member)

      get post.topic.relative_url, headers: headers

      expect(page.at_css("[data-discourse-route-preview] p")).to be_present
      expect(page.at_css('meta[name="discourse_current_homepage"]')["content"]).to eq("top")
      data = JSON.parse(page.at_css("#data-preloaded").text)
      expect(JSON.parse(data.fetch("currentUser")).fetch("id")).to eq(member.id)
    end

    it "leaves error pages, query strings and JSON alone" do
      post.topic.change_category_to_id(Fabricate(:private_category, group: Fabricate(:group)).id)
      sign_in(member)
      get post.topic.relative_url, headers: headers
      expect(response.status).to eq(404)
      expect(response.body).not_to include("data-discourse-route-preview")

      get "/latest?order=created", headers: headers
      expect(response.body).not_to include("data-discourse-route-preview")

      get "/latest.json"
      expect(response.body).not_to include("data-discourse-route-preview")
    end

    it "refreshes a stale preview while showing it" do
      File.utime(Time.now - 45, Time.now - 45, File.join(@dir, "#{variant}.render"))
      expect_enqueued_with(job: :build_topic_render, args: { variant: variant }) do
        get post.topic.relative_url, headers: headers
      end
      expect(response.headers["X-Topic-Render"]).to eq("hit")
    end
  end

  it "schedules a render for an anonymous page without a preview" do
    expect_enqueued_with(job: :build_topic_render, args: { route: post.topic.relative_url }) do
      get post.topic.relative_url, headers: headers
    end
    expect(response.headers["X-Topic-Render"]).to eq("scheduled")
    expect(page.at_css("[data-discourse-route-preview]")).to be_nil
  end

  it "schedules one render per page of posts, whatever form the URL takes" do
    post.topic.update_columns(highest_post_number: 50)
    url = post.topic.relative_url
    {
      "#{url}/37" => "#{url}/21",
      "#{url}/999" => "#{url}/41",
      "#{url}/0007/" => url,
      "/latest/" => "/latest",
    }.each do |path, route|
      Discourse.redis.del(DiscourseTopicRender::PENDING_KEY)
      expect_enqueued_with(job: :build_topic_render, args: { route: route }) do
        get path, headers: headers
      end
    end
  end

  it "only schedules renders for pages whose data the page preloads" do
    expect_not_enqueued_with(job: :build_topic_render) do
      get "/u/#{member.username}", headers: headers
    end
    expect(response.headers["X-Topic-Render"]).to be_nil

    expect_enqueued_with(job: :build_topic_render, args: { route: "/categories" }) do
      get "/categories", headers: headers
    end
  end

  it "does not schedule renders for members" do
    sign_in(member)
    expect_not_enqueued_with(job: :build_topic_render) do
      get post.topic.relative_url, headers: headers
    end
  end
end
