defmodule Fullstack.Channels.WhatsApp.InboundWorker do
  @moduledoc """
  Forwards one inbound WhatsApp text to its conversation.

  `Fullstack.Channels.WhatsApp.receive_message/1` inserts this job in the
  same transaction that records the provider message id and takes every
  database decision (identity, commands, active conversation), so either all
  of it is committed or none of it, and Twilio's retry of a failed webhook is
  processed as new.

  The job runs, in this order:

    1. `Relay.ensure_started/2`, so the relay is subscribed before any reply
       can be broadcast;
    2. `Conversations.start_or_resume/3`, which enqueues the text;
    3. `Channels.mark_inbound_forwarded/2`.

  Args carry ids and the text only: `"message_sid"`, `"identity_id"`,
  `"conversation_id"` and `"text"`. Neither the args nor the text are ever
  logged, and errors returned to Oban are reduced to atoms so the stored job
  error does not carry message content either.

  ## Retries and idempotency

  Transient errors retry with exponential backoff, up to `max_attempts`.
  Permanent ones (the message, identity or conversation is gone, or the text
  is invalid) return `{:cancel, reason}`. A retry first checks the
  `forwarded_at` marker of the inbound row and does nothing when it is set,
  so a job retried after a completed forward never enqueues the text twice.

  The marker is set after `start_or_resume/3` returns, and the two steps are
  not atomic. If the node dies, or the marker update fails, between them, the
  retry enqueues the text a second time (at-least-once). Closing that window
  would need an idempotency key inside `Fullstack.JidoMarketAgents`, which
  this channel does not touch; the `MessageBuffer` joins texts that arrive
  within its debounce window, so the effect is a repeated sentence.

  Jobs for the same sender can also run out of order (the queue runs several
  at once); the buffer concatenates them in arrival order.

  ## Final failure

  The attempt that returns an error or raises with `attempt == max_attempts`
  logs the failure (ids, no content) and records the `:resend` notice in the
  outbound ledger (`Outbound.enqueue_notice/3`), so the sender is told to
  resend through the same durable queue as every other WhatsApp message. A
  job killed by `timeout/1` on its last attempt, or whose node dies, is
  discarded without that notice.
  """
  use Oban.Worker, queue: :whatsapp_inbound, max_attempts: 5

  require Logger

  alias Fullstack.Channels
  alias Fullstack.Channels.Identity
  alias Fullstack.Channels.WhatsApp
  alias Fullstack.Channels.WhatsApp.{Outbound, Relay}
  alias Fullstack.JidoMarketAgents.Conversations

  @channel "whatsapp"
  @permanent_errors [
    :inbound_message_not_found,
    :identity_not_found,
    :not_found,
    :invalid_message,
    :invalid_user_id,
    :invalid_conversation_id
  ]
  @forward_timeout_ms :timer.seconds(30)
  @max_backoff_seconds 300

  @type args :: %{required(String.t()) => String.t()}

  @doc """
  Builds the job that forwards `text` of the inbound message `:message_sid`
  from `:identity_id` to `:conversation_id`.
  """
  @spec build(%{
          message_sid: String.t(),
          identity_id: Ecto.UUID.t(),
          conversation_id: Ecto.UUID.t(),
          text: String.t()
        }) :: Oban.Job.changeset()
  def build(%{message_sid: sid, identity_id: identity_id, conversation_id: id, text: text}) do
    new(%{
      "message_sid" => sid,
      "identity_id" => identity_id,
      "conversation_id" => id,
      "text" => text
    })
  end

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}) do
    min(@max_backoff_seconds, 5 * Integer.pow(2, attempt))
  end

  @impl Oban.Worker
  def timeout(_job), do: @forward_timeout_ms

  @impl Oban.Worker
  def perform(%Oban.Job{args: args} = job) do
    result = forward(args)
    if final_failure?(result, job), do: notify_final_failure(args)
    result
  end

  defp final_failure?({:error, _reason}, %Oban.Job{attempt: attempt, max_attempts: max}),
    do: attempt >= max

  defp final_failure?(_result, _job), do: false

  defp forward(%{"message_sid" => sid, "identity_id" => identity_id} = args) do
    with {:ok, false} <- forwarded_state(sid),
         {:ok, identity} <- fetch_identity(identity_id),
         :ok <- enqueue_text(identity, args),
         :ok <- Channels.mark_inbound_forwarded(@channel, sid) do
      :ok
    else
      {:ok, true} -> :ok
      {:error, reason} when reason in @permanent_errors -> {:cancel, reason}
      {:error, reason} -> {:error, reason}
    end
  rescue
    exception ->
      Logger.error(
        "WhatsApp inbound job raised #{inspect(exception.__struct__)} " <>
          "(message #{sid_of(args)})\n" <> format_frames(__STACKTRACE__)
      )

      {:error, :raised}
  catch
    :exit, _reason -> {:error, :exit}
  end

  # Frames keep module, function, arity and location; the argument values
  # (which hold the job args and the message text) are dropped.
  defp format_frames(stacktrace) do
    stacktrace
    |> Enum.map(fn
      {module, function, args, location} when is_list(args) ->
        {module, function, length(args), location}

      frame ->
        frame
    end)
    |> Exception.format_stacktrace()
  end

  defp forwarded_state(sid) do
    case Channels.inbound_forwarded?(@channel, sid) do
      {:error, :not_found} -> {:error, :inbound_message_not_found}
      other -> other
    end
  end

  defp fetch_identity(identity_id) do
    case Channels.get_identity_by_id(identity_id) do
      %Identity{} = identity -> {:ok, identity}
      nil -> {:error, :identity_not_found}
    end
  end

  # The relay subscribes before start_or_resume/3 enqueues the text, so no
  # reply can be broadcast before it listens.
  defp enqueue_text(identity, %{"conversation_id" => conversation_id, "text" => text}) do
    with {:ok, _relay} <-
           Relay.ensure_started(conversation_id, identity_id: identity.id),
         {:ok, _record} <- Conversations.start_or_resume(identity.user_id, text, conversation_id) do
      :ok
    else
      {:error, reason} -> {:error, WhatsApp.error_label(reason)}
    end
  end

  defp notify_final_failure(args) do
    Logger.error(
      "WhatsApp inbound message #{sid_of(args)} could not be forwarded " <>
        "after all attempts; asking the sender to resend"
    )

    with %{"identity_id" => identity_id, "conversation_id" => conversation_id} <- args,
         {:error, reason} <- Outbound.enqueue_notice(identity_id, conversation_id, :resend) do
      Logger.error(
        "WhatsApp resend notice for #{sid_of(args)} could not be queued: " <>
          inspect(WhatsApp.error_label(reason))
      )
    end

    :ok
  rescue
    exception ->
      Logger.error(
        "WhatsApp resend notice for #{sid_of(args)} could not be queued: " <>
          inspect(exception.__struct__)
      )

      :ok
  end

  defp sid_of(%{"message_sid" => sid}), do: sid
  defp sid_of(_args), do: "unknown"
end
