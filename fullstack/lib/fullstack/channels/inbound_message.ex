defmodule Fullstack.Channels.InboundMessage do
  @moduledoc """
  A provider message id that has already been processed, kept so that a
  retried webhook delivery is acknowledged without being processed again.

  `forwarded_at` is set once the message text was handed to its conversation
  (see `Fullstack.Channels.WhatsApp.InboundWorker`); it stays `nil` for
  messages that need no forward (system replies) or not yet.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "channel_inbound_messages" do
    field :channel, :string
    field :external_id, :string
    field :forwarded_at, :utc_datetime

    timestamps(updated_at: false)
  end
end
