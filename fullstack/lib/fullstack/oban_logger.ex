defmodule Fullstack.ObanLogger do
  @moduledoc """
  Logs Oban job lifecycle events without ever logging job content.

  Oban's built-in logger prints the job's `args` and the full error banner.
  Here the args can hold ids only by convention, and an error reason can
  carry user or model text, so that logger is deliberately never attached
  and this one replaces it. A line holds the worker, queue, job id,
  attempt, state and duration, plus, for a failure, a label for the error:
  the exception module or the atom the worker returned. Anything else is
  logged as `redacted`.

      [oban] job.stop worker=Fullstack.Channels.WhatsApp.InboundWorker queue=whatsapp_inbound id=7 attempt=1 state=success duration_ms=12
      [oban] job.exception worker=... queue=... id=7 attempt=2 state=failure duration_ms=3 error=twilio_unavailable

  Attach it once at boot with `attach/0`.
  """

  require Logger

  @handler_id "fullstack-oban-logger"
  @events [[:oban, :job, :start], [:oban, :job, :stop], [:oban, :job, :exception]]

  @doc """
  Attaches the handler to the job events. Idempotent: attaching when
  already attached is a no-op.
  """
  @spec attach() :: :ok
  def attach do
    case :telemetry.attach_many(@handler_id, @events, &__MODULE__.handle_event/4, nil) do
      :ok -> :ok
      {:error, :already_exists} -> :ok
    end
  end

  @doc "Detaches the handler. Safe to call when not attached."
  @spec detach() :: :ok
  def detach do
    _ = :telemetry.detach(@handler_id)
    :ok
  end

  @doc false
  # Runs inside the process that executes the job, so a formatting bug must
  # not be able to fail the job.
  def handle_event([:oban, :job, :start], _measurements, %{job: job}, _config) do
    Logger.debug(["[oban] job.start ", identity(job)])
  rescue
    _error -> :ok
  end

  def handle_event([:oban, :job, :stop], measurements, %{job: job} = metadata, _config) do
    Logger.info(["[oban] job.stop ", identity(job), state(metadata), duration(measurements)])
  rescue
    _error -> :ok
  end

  def handle_event([:oban, :job, :exception], measurements, %{job: job} = metadata, _config) do
    Logger.warning([
      "[oban] job.exception ",
      identity(job),
      state(metadata),
      duration(measurements),
      " error=",
      error_label(metadata[:reason])
    ])
  rescue
    _error -> :ok
  end

  defp identity(job) do
    "worker=#{job.worker} queue=#{job.queue} id=#{job.id} attempt=#{job.attempt}"
  end

  defp state(%{state: state}), do: [" state=", to_string(state)]
  defp state(_metadata), do: []

  defp duration(%{duration: duration}) do
    [
      " duration_ms=",
      Integer.to_string(System.convert_time_unit(duration, :native, :millisecond))
    ]
  end

  defp duration(_measurements), do: []

  # A worker's `{:error, reason}` arrives wrapped in `Oban.PerformError`,
  # whose message embeds the reason. The wrapped value is labelled instead.
  defp error_label(%Oban.PerformError{reason: {_tag, value}}), do: label(value)
  defp error_label(reason), do: label(reason)

  defp label(reason) when is_atom(reason), do: Atom.to_string(reason) |> strip_elixir_prefix()
  defp label(%{__exception__: true, __struct__: module}), do: label(module)

  defp label(reason) when is_tuple(reason) and tuple_size(reason) > 0,
    do: reason |> elem(0) |> label()

  defp label(_reason), do: "redacted"

  defp strip_elixir_prefix("Elixir." <> name), do: name
  defp strip_elixir_prefix(name), do: name
end
