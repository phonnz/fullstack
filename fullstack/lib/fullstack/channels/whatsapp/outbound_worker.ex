defmodule Fullstack.Channels.WhatsApp.OutboundWorker do
  @moduledoc """
  Sends the pending `Fullstack.Channels.OutboundMessage` rows of one
  recipient and conversation to WhatsApp, in the order they were enqueued.

  Args are ids only: `"identity_id"` and `"conversation_id"`. The text of each
  row is built when it is sent (see `Outbound.text_for/2`), so neither the
  args nor the ledger hold message text, phone numbers or login links.

  The queue (`:whatsapp_outbound`) runs one job at a time, so rows go out in
  order. The job sends one row, marks it `sent` with the Twilio sid, and
  loops until none is pending. Jobs are unique per recipient and
  conversation while available, scheduled or retryable, but not while
  executing: a row enqueued after the running job read its last row gets a
  job of its own, so an extra job is harmless (it finds nothing pending).

  ## Results

  | Twilio result | Effect |
  |---|---|
  | 2xx | row `sent`, next row |
  | 429 | `{:snooze, 30}`; the row stays pending |
  | 5xx, transport error | `{:error, label}`, retried with backoff; rows already `sent` are never sent again |
  | other 4xx, not configured | row `failed` with a label (`twilio_<code>`, `http_<status>` or `not_configured`), next row |
  | identity gone | `{:cancel, :identity_not_found}` |

  A job sends at most 20 rows and then queues a follow-up job, so one
  job stays well inside `timeout/1`.

  ## Delivery guarantee

  At-least-once, with one window. The row is marked `sent` after Twilio
  accepts it; if the node dies, or the update fails, between the two, the
  retry sends that one row again. Twilio's Messages API takes no idempotency
  key, so the window cannot be closed from this side. Every row that was
  marked `sent` is never sent again.

  Ordering holds on one node (queue concurrency 1). Several nodes would need
  a per-conversation lock around the flush.

  A job that exhausts its attempts is discarded, but its rows stay pending:
  `OutboundSweepWorker` finds pending rows without a live job and queues a
  new one, until the rows expire after WhatsApp's 24 hour window.

  Logs and stored errors carry ids, HTTP statuses and Twilio error codes,
  never message text, phone numbers or provider response bodies.
  """
  use Oban.Worker,
    queue: :whatsapp_outbound,
    max_attempts: 5,
    unique: [
      period: :infinity,
      keys: [:identity_id, :conversation_id],
      states: [:available, :scheduled, :retryable]
    ]

  require Logger

  alias Fullstack.Channels
  alias Fullstack.Channels.{Identity, OutboundMessage, Twilio}
  alias Fullstack.Channels.WhatsApp.Outbound

  @max_rows_per_job 20
  @timeout_ms :timer.minutes(10)
  @snooze_seconds 30
  @max_backoff_seconds 300

  @doc "Builds the flush job of one recipient and conversation."
  @spec build(Ecto.UUID.t(), Ecto.UUID.t()) :: Oban.Job.changeset()
  def build(identity_id, conversation_id),
    do: new(%{"identity_id" => identity_id, "conversation_id" => conversation_id})

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}),
    do: min(@max_backoff_seconds, 5 * Integer.pow(2, attempt))

  @impl Oban.Worker
  def timeout(_job), do: @timeout_ms

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"identity_id" => identity_id, "conversation_id" => id}}) do
    case Channels.get_identity_by_id(identity_id) do
      %Identity{} = identity -> flush(identity, id, @max_rows_per_job)
      nil -> {:cancel, :identity_not_found}
    end
  rescue
    exception ->
      Logger.error(
        "WhatsApp outbound job raised #{inspect(exception.__struct__)}\n" <>
          format_frames(__STACKTRACE__)
      )

      {:error, :raised}
  catch
    :exit, _reason -> {:error, :exit}
  end

  defp flush(identity, conversation_id, 0) do
    # Rows are left: continue in a job of their own instead of running long.
    with %OutboundMessage{} <- Outbound.next_pending(identity.id, conversation_id),
         do: Outbound.ensure_flush_job(identity.id, conversation_id)

    :ok
  end

  defp flush(identity, conversation_id, budget) do
    case Outbound.next_pending(identity.id, conversation_id) do
      nil -> :ok
      row -> deliver(row, identity, conversation_id, budget)
    end
  end

  defp deliver(row, identity, conversation_id, budget) do
    case Outbound.text_for(row, identity) do
      {:ok, text} ->
        row |> send_text(identity, text) |> continue(identity, conversation_id, budget)

      :skip ->
        Outbound.mark(row, :skipped)
        flush(identity, conversation_id, budget - 1)

      {:error, label} ->
        fail(row, Atom.to_string(label))
        flush(identity, conversation_id, budget - 1)
    end
  end

  defp send_text(row, identity, text) do
    case Twilio.send_whatsapp(identity.external_id, text) do
      {:ok, sid} ->
        Outbound.mark(row, :sent, provider_message_id: sid)
        :continue

      {:error, {:http, 429, _body}} ->
        log_retry(row, "http_429")
        {:halt, {:snooze, @snooze_seconds}}

      {:error, {:http, status, _body}} when status >= 500 ->
        log_retry(row, "http_#{status}")
        {:halt, {:error, :twilio_unavailable}}

      {:error, {:http, status, body}} ->
        fail(row, http_label(status, body))
        :continue

      {:error, :not_configured} ->
        fail(row, "not_configured")
        :continue

      {:error, _transport} ->
        log_retry(row, "transport")
        {:halt, {:error, :twilio_unreachable}}
    end
  end

  defp continue(:continue, identity, conversation_id, budget),
    do: flush(identity, conversation_id, budget - 1)

  defp continue({:halt, result}, _identity, _conversation_id, _budget), do: result

  defp fail(row, label) do
    Logger.error(
      "WhatsApp outbound row #{row.id} (conversation #{row.conversation_id}) failed: #{label}"
    )

    Outbound.mark(row, :failed, error: label)
  end

  defp log_retry(row, label) do
    Logger.warning(
      "WhatsApp outbound row #{row.id} (conversation #{row.conversation_id}) " <>
        "will be retried: #{label}"
    )
  end

  # Only an integer Twilio error code is kept from the response body, which
  # may hold the recipient's number.
  defp http_label(_status, %{"code" => code}) when is_integer(code), do: "twilio_#{code}"
  defp http_label(status, _body), do: "http_#{status}"

  # Frames keep module, function, arity and location; argument values (which
  # can hold message text) are dropped.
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
end
