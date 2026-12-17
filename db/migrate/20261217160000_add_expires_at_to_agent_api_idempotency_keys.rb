class AddExpiresAtToAgentApiIdempotencyKeys < ActiveRecord::Migration[8.1]
  def up
    add_column :agent_api_idempotency_keys, :expires_at, :datetime
    add_index :agent_api_idempotency_keys, :expires_at

    execute <<~SQL
      UPDATE agent_api_idempotency_keys
      SET expires_at = created_at + INTERVAL '7 days'
      WHERE expires_at IS NULL
    SQL

    change_column_null :agent_api_idempotency_keys, :expires_at, false
  end

  def down
    remove_index :agent_api_idempotency_keys, :expires_at
    remove_column :agent_api_idempotency_keys, :expires_at
  end
end
