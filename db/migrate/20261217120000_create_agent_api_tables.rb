class CreateAgentApiTables < ActiveRecord::Migration[8.1]
  def change
    create_table :agent_api_tokens do |t|
      t.string :name, null: false
      t.string :token_digest, null: false
      t.jsonb :scopes, null: false, default: []
      t.datetime :expires_at
      t.datetime :revoked_at
      t.datetime :last_used_at
      t.timestamps
    end
    add_index :agent_api_tokens, :name, unique: true
    add_index :agent_api_tokens, :token_digest, unique: true

    create_table :agent_api_audit_logs do |t|
      t.references :agent_api_token, null: true, foreign_key: true
      t.string :token_name, null: false
      t.string :action, null: false
      t.string :resource_type
      t.bigint :resource_id
      t.string :request_id
      t.jsonb :metadata, null: false, default: {}
      t.timestamps
    end
    add_index :agent_api_audit_logs, [ :agent_api_token_id, :created_at ]
    add_index :agent_api_audit_logs, [ :resource_type, :resource_id ]

    create_table :agent_api_idempotency_keys do |t|
      t.references :agent_api_token, null: false, foreign_key: true
      t.string :key, null: false
      t.string :request_hash, null: false
      t.integer :response_status
      t.jsonb :response_body, null: false, default: {}
      t.bigint :resource_id
      t.timestamps
    end
    add_index :agent_api_idempotency_keys, [ :agent_api_token_id, :key ], unique: true
  end
end
