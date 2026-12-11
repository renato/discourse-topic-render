# frozen_string_literal: true

module DiscourseTopicRender
  class PublicDocument
    PRELOAD = %r{(<script\b[^>]*\bid="data-preloaded"[^>]*>)([^<]*)(</script>)}i

    def self.for_renderer(html)
      html.sub(PRELOAD) do |original|
        opening, json, closing = Regexp.last_match.captures
        next original unless json.include?("whos_online_state")

        data = JSON.parse(json)
        site = JSON.parse(data.fetch("site"))
        next original unless site.is_a?(Hash) && site.key?("whos_online_state")
        site.delete("whos_online_state")

        # A cached page can outlive an online user’s presence.
        data["site"] = site.to_json
        opening + ERB::Util.json_escape(data.to_json) + closing
      end
    rescue JSON::ParserError, KeyError, TypeError
      nil
    end

    def self.with_current_preload(rendered, current)
      preload = current[PRELOAD]
      return rendered unless preload
      rendered.sub(PRELOAD) { preload }
    end
  end
end
