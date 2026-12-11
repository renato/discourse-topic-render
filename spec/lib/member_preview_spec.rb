# frozen_string_literal: true

RSpec.describe "Authorized member previews", type: :request do
  fab!(:member) { Fabricate(:user) }
  fab!(:post)

  let(:browser_headers) do
    { "HOST" => Discourse.current_hostname_with_port, "HTTP_USER_AGENT" => "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/135.0.0.0 Safari/537.36", "ACCEPT" => "text/html" }
  end

  before do
    SiteSetting.topic_render_enabled = true
    SiteSetting.topic_render_member_preview = true
    allow(DiscourseTopicRender).to receive(:release).and_return("test")
  end

  it "returns the regular denied response without reading the public file" do
    group = Fabricate(:group)
    post.topic.change_category_to_id(Fabricate(:private_category, group: group).id)
    post.topic.save!
    sign_in(member)
    expect(DiscourseTopicRender).not_to receive(:store)
    get post.topic.relative_url, headers: browser_headers
    expect(response.status).to eq(404)
    expect(response.headers["X-Topic-Render"]).to be_nil
  end

  it "boots with fresh member data when the disk file contains a stale public preview" do
    get post.topic.relative_url, headers: browser_headers
    expect(response.status).to eq(200)
    saved = Nokogiri::HTML5(response.body)
    root = saved.at_css("section#main")
    root["hidden"] = ""
    root.add_next_sibling('<section data-discourse-route-preview="" inert>Saved public text</section>')
    store = instance_double(DiscourseTopicRender::FileStore)
    allow(DiscourseTopicRender).to receive(:store).and_return(store)
    allow(store).to receive(:read).and_return(saved.to_html)
    sign_in(member)
    get post.topic.relative_url, headers: browser_headers
    expect(response.headers["X-Discourse-Render-Path"]).to eq("authorized-route")
    expect(response.headers["Cache-Control"]).to include("no-store")
    html = Nokogiri::HTML5(response.body)
    expect(html.at_css("[data-discourse-route-preview]").text).to eq("Saved public text")
    data = JSON.parse(html.at_css("#data-preloaded").text)
    expect(JSON.parse(data.fetch("currentUser")).fetch("id")).to eq(member.id)
  end
end
