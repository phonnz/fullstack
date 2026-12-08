defmodule Fullstack.Repo.Migrations.CreateChannelOutboundMessages do
  use Ecto.Migration

  # Marks the assistant messages that already exist in each WhatsApp
  # identity's active conversation as skipped, so history from before the
  # durable outbound queue is never sent. It only inserts into the new table.
  @backfill """
  INSERT INTO channel_outbound_messages
    (id, identity_id, conversation_id, source_message_id, kind, chunk_index,
     status, inserted_at, updated_at)
  SELECT gen_random_uuid(), i.id, i.active_conversation_id, m.id, 'text', 0,
         'skipped', now() AT TIME ZONE 'utc', now() AT TIME ZONE 'utc'
  FROM channel_identities i
  JOIN jido_conversation_messages m ON m.conversation_id = i.active_conversation_id
  WHERE i.channel = 'whatsapp' AND m.role = 'assistant'
  ON CONFLICT DO NOTHING
  """

  @doc false
  def backfill_sql, do: @backfill

  def up do
    # One row per message chunk (or notice) to deliver to one recipient.
    # `seq` is the order in which rows were enqueued; the flush job sends in
    # that order. `notice` holds a key, never message text.
    create table(:channel_outbound_messages, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :identity_id, references(:channel_identities, type: :binary_id, on_delete: :delete_all),
        null: false

      add :conversation_id,
          references(:jido_conversations, type: :binary_id, on_delete: :delete_all),
          null: false

      add :source_message_id,
          references(:jido_conversation_messages, type: :binary_id, on_delete: :delete_all)

      add :kind, :string, null: false
      add :chunk_index, :integer, null: false, default: 0
      add :notice, :string
      add :status, :string, null: false, default: "pending"
      add :provider_message_id, :string
      add :sent_at, :utc_datetime
      add :error, :string
      add :seq, :bigserial, null: false

      timestamps()
    end

    # At most one row per recipient, message and chunk. Notices have no source
    # message (NULLs never collide), so each notice is its own row.
    create unique_index(:channel_outbound_messages, [
             :identity_id,
             :source_message_id,
             :chunk_index
           ])

    create index(:channel_outbound_messages, [:identity_id, :conversation_id, :seq],
             where: "status = 'pending'",
             name: :channel_outbound_messages_pending_index
           )

    create index(:channel_outbound_messages, [:conversation_id])
    create index(:channel_outbound_messages, [:source_message_id])

    execute(@backfill)
  end

  def down do
    drop table(:channel_outbound_messages)
  end
end
