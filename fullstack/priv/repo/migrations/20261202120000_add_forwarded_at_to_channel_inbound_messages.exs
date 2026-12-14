defmodule Fullstack.Repo.Migrations.AddForwardedAtToChannelInboundMessages do
  use Ecto.Migration

  def change do
    # Set once the inbound text was handed to its conversation, so a retried
    # forward job does not enqueue the same text twice.
    alter table(:channel_inbound_messages) do
      add :forwarded_at, :utc_datetime
    end
  end
end
