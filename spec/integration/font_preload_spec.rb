# frozen_string_literal: true

RSpec.describe "Body font preload", type: :request do
  before { SiteSetting.topic_render_enabled = true }

  it "includes one matching Inter hint in documents from different controllers" do
    SiteSetting.base_font = "inter"
    href =
      UrlHelper.absolute(
        "#{Discourse.base_path}/fonts/InterVariable-latin.woff2?v=#{DiscourseFonts::VERSION}",
      )

    %w[/latest /about].each do |path|
      get path, headers: { "ACCEPT" => "text/html" }
      expect(response).to have_http_status(:ok)
      hints = Nokogiri.HTML5(response.body).css('head link[rel="preload"][as="font"]')
      expect(
        hints.select { |link| link["href"] == href && link["crossorigin"] == "anonymous" }.size,
      ).to eq(1)
    end
  end

  it "omits the Inter preload when the body uses a system font" do
    SiteSetting.base_font = "system"
    get "/latest", headers: { "ACCEPT" => "text/html" }
    expect(response).to have_http_status(:ok)
    expect(Nokogiri.HTML5(response.body).css('link[as="font"][href*="InterVariable"]')).to be_empty
  end
end
