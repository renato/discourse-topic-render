# frozen_string_literal: true

module DiscourseTopicRender
  class MemberPreview
    def self.document(controller)
      return unless SiteSetting.topic_render_enabled && SiteSetting.topic_render_member_preview
      user = controller.current_user
      return if user.staff?
      request = controller.request
      return if request.cookies.key?("authentication_data")
      helper = ::Middleware::AnonymousCache::Helper.new(request.env)
      route = helper.render_route(request.env)
      return unless route
      html = helper.read_render(route, DiscourseTopicRender.variant(helper, route))
      return unless html

      view = controller.view_context
      return if view.theme_preview_status || view.customization_disabled?
      # Resolve only the placeholders minted at public-cache admission, before inserting member data.
      [view.csp_nonce_placeholder, view.track_view_session_id_placeholder].zip(DiscourseTopicRender::TOKENS).each do |value, header|
        html.gsub!(Digest::SHA256.hexdigest(Rails.application.secret_key_base + header)) { value }
      end
      doc = Nokogiri::HTML5(html, max_tree_depth: 1024)
      preview = doc.at_css("section#main[hidden] + section[data-discourse-route-preview][inert]")
      return unless preview && preview.css("script").all? { |node| node.attribute_nodes.map(&:name) == ["glmr"] && node.text.empty? }
      return if doc.at_css("#data-authentication")
      return unless doc.at_css('meta[name="discourse_theme_id"]')&.[]("content") == view.theme_id.to_s &&
        doc.at_css("html")["lang"] == view.html_lang

      setup = doc.at_css("#data-discourse-setup")
      live_setup = view.tag.meta(id: "data-discourse-setup", data: view.client_side_setup_data)
      current = Nokogiri::HTML5.fragment(live_setup).at_css("meta")
      return unless %w[data-asset-version data-svg-sprite-path data-user-color-scheme-id data-user-dark-scheme-id].all? { |key| setup[key] == current[key] }
      return if MutedUser.exists?(user_id: user.id) || IgnoredUser.exists?(user_id: user.id)

      setup.replace(current)
      doc.at_css("#data-preloaded").content = ERB::Util.json_escape(view.preloaded_json)
      head = doc.at_css("head")
      csrf = view.discourse_csrf_tags
      head.add_child(csrf) if csrf.present?
      if (key = view.shared_session_key)
        head.add_child(view.tag.meta(name: "shared_session_key", content: key))
      end
      doc.at_css("#hidden-login-form")&.remove
      %w[html body].zip([view.html_classes, view.body_classes]).each do |tag, classes|
        node = doc.at_css(tag)
        live = classes.to_s.split
        borrowed = node["data-rendered-layout-classes"].to_s.split - live
        node["class"] = (live + borrowed).join(" ")
        node["data-rendered-layout-classes"] = borrowed.join(" ")
      end
      controller.response.set_header("X-Topic-Render", "member-preview")
      controller.response.set_header("X-Discourse-Render-Path", "authorized-route")
      doc.to_html
    rescue StandardError => error
      Rails.logger.warn("Member preview unavailable: #{error.class}")
      nil
    end
  end
end
