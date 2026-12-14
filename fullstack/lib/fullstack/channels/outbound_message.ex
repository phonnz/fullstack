defmodule Fullstack.Channels.OutboundMessage do
  @moduledoc """
  One WhatsApp delivery owed to one recipient: a chunk of an assistant reply,
  a stage-result notice, or a system notice.

  The ledger is the source of truth for what was sent. The unique index on
  `(identity_id, source_message_id, chunk_index)` keeps one row per
  recipient, message and chunk, so enqueueing the same reply twice adds
  nothing, and a row marked `sent` is never sent again.

  Rows never hold message text, phone numbers or login links: text chunks
  point at their source message, a stage notice stores the result type in
  `notice`, and a system notice stores its key (`"rate_limited"`,
  `"resend"`). The text is built when the row is sent. `error` is a short
  label (an HTTP status or a Twilio error code), never a provider body.

  Statuses: `pending`, `sent`, `failed` (permanent provider error),
  `skipped` (nothing to send, or history from before the queue) and
  `expired` (still pending after WhatsApp's 24 hour free-form window).
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @kinds [:text, :stage_notice, :notice]
  @statuses [:pending, :sent, :failed, :skipped, :expired]

  schema "channel_outbound_messages" do
    field :kind, Ecto.Enum, values: @kinds
    field :chunk_index, :integer, default: 0
    field :notice, :string
    field :status, Ecto.Enum, values: @statuses, default: :pending
    field :provider_message_id, :string
    field :sent_at, :utc_datetime
    field :error, :string
    field :seq, :integer, read_after_writes: true

    belongs_to :identity, Fullstack.Channels.Identity
    belongs_to :conversation, Fullstack.JidoMarketAgents.Conversations.Record
    belongs_to :source_message, Fullstack.JidoMarketAgents.Conversations.Message

    timestamps()
  end
end
