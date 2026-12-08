defmodule Fullstack.Channels.WhatsApp.OutboundSweepWorker do
  @moduledoc """
  Runs every minute (`Oban.Plugins.Cron`) and closes the gaps the relay
  cannot: replies committed while no relay ran, and pending rows whose flush
  job was discarded after its last attempt.

  Each run:

    1. expires pending rows older than 24 hours, WhatsApp's free-form
       window, so nothing is retried forever;
    2. asks `Outbound.sweep_candidates/0` for the recipients that need work
       (one indexed query, not a message list per conversation);
    3. calls `Outbound.enqueue_pending/2` for each, which records the missing
       rows and makes sure a flush job exists.

  A failure for one recipient is logged with ids only and does not stop the
  others; the next run tries again.
  """
  use Oban.Worker, queue: :default, max_attempts: 1

  require Logger

  alias Fullstack.Channels.WhatsApp
  alias Fullstack.Channels.WhatsApp.Outbound

  @impl Oban.Worker
  def perform(_job) do
    Outbound.expire_stale()

    for {identity_id, conversation_id} <- Outbound.sweep_candidates() do
      case enqueue(identity_id, conversation_id) do
        {:ok, _count} -> :ok
        {:error, label} -> log_failure(identity_id, conversation_id, label)
      end
    end

    :ok
  end

  defp enqueue(identity_id, conversation_id) do
    case Outbound.enqueue_pending(identity_id, conversation_id) do
      {:error, reason} -> {:error, WhatsApp.error_label(reason)}
      ok -> ok
    end
  rescue
    exception -> {:error, exception.__struct__}
  end

  defp log_failure(identity_id, conversation_id, label) do
    Logger.error(
      "WhatsApp outbound sweep could not enqueue conversation #{conversation_id} " <>
        "(identity #{identity_id}): #{inspect(label)}"
    )
  end
end
