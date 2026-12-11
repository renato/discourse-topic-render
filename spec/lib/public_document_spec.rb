# frozen_string_literal: true

require_relative "../../lib/discourse_topic_render/public_document"

RSpec.describe DiscourseTopicRender::PublicDocument do
  def document(post:, online:)
    site = { whos_online_state: { users: [online] }, title: "Forum" }
    data = { site: site.to_json, topic: { text: post }.to_json }
    %(<script type="application/json" id="data-preloaded">#{ERB::Util.json_escape(data.to_json)}</script>)
  end

  it "declines a malformed presence preload" do
    expect(described_class.for_renderer('<script id="data-preloaded">{"whos_online_state":</script>')).to be_nil
  end

  it "keeps live presence out of the preview and restores the current client payload" do
    first = document(post: "visible post", online: "previous visitor")
    current = document(post: "visible post", online: "current visitor")
    input = described_class.for_renderer(first)
    expect(input).to eq(described_class.for_renderer(current))
    expect(input).not_to include("previous visitor")
    expect(described_class.with_current_preload(input, current)).to eq(current)
    expect(described_class.for_renderer(document(post: "removed", online: "current visitor"))).not_to eq(input)
  end
end
