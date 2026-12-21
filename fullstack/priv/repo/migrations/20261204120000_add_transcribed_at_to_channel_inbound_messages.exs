defmodule Fullstack.Repo.Migrations.AddTranscribedAtToChannelInboundMessages do
  use Ecto.Migration

  def change do
    # Set in the same transaction that enqueues the transcript for its
    # conversation, so a retried transcription job never enqueues it twice.
    alter table(:channel_inbound_messages) do
      add :transcribed_at, :utc_datetime
    end
  end
end
