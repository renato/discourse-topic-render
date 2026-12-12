# frozen_string_literal: true

class RenameTopicRenderRevalidateSetting < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL
      UPDATE site_settings
      SET name = 'topic_render_revalidate_seconds'
      WHERE name = 'public_preview_revalidate_seconds'
    SQL
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
