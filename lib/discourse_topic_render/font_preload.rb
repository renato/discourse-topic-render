# frozen_string_literal: true

module DiscourseTopicRender
  module FontPreload
    def self.href
      # Upstream this into the layout using the same font URL as Stylesheet::Importer#font_css.
      return unless SiteSetting.base_font == "inter"
      font = DiscourseFonts.fonts.find { |entry| entry[:key] == "inter" }
      variant = font&.fetch(:variants, [])&.find { |v| v[:filename].to_s.end_with?("-latin.woff2") && !v[:src] }
      return unless variant

      dir = UrlHelper.absolute("#{Discourse.base_path}/fonts")
      "#{dir}/#{variant.fetch(:filename)}?v=#{DiscourseFonts::VERSION}"
    end
  end
end
