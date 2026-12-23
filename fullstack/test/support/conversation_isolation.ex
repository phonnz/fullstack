defmodule Fullstack.ConversationIsolation do
  @moduledoc """
  Keeps conversations from leaking between sync tests.

  Conversations (and WhatsApp relays) run under the application's
  `Fullstack.JidoMarketAgents.ConversationSupervisor`, which every sync
  test shares. Its children are `:permanent`. A conversation left behind
  outlives the test that started it: once that test's sandbox owner is
  gone, it crashes on its next database call and is restarted in a loop.
  Under load the loop exceeds the supervisor's restart intensity, and the
  supervisor dies, taking down every conversation of the test running at
  that moment.

  `setup_isolation/1` makes each sync test start with no conversations and
  stop its own when it ends. A process still running when a test starts was
  leaked by a test that does not use this module: it is stopped and reported
  with a warning, rather than failing the unrelated test that found it.

      setup {Fullstack.ConversationIsolation, :setup_isolation}

  `Fullstack.DataCase` (and so `FullstackWeb.ConnCase`) applies it to every
  sync test. Register it after the sandbox owner's `on_exit`, so that it
  runs first: `on_exit` callbacks run in reverse order of registration.
  """

  import ExUnit.Callbacks, only: [on_exit: 1]

  @supervisor Fullstack.JidoMarketAgents.ConversationSupervisor
  @stop_timeout 1_000

  @doc "Stops leftovers from an earlier test, then stops the test's own on exit."
  def setup_isolation(_context \\ %{}) do
    stop_leftovers()
    on_exit(&stop_all/0)
    :ok
  end

  @doc "Stops processes an earlier test left running, warning about each one."
  def stop_leftovers do
    case running() do
      [] ->
        :ok

      pids ->
        IO.warn(
          "#{length(pids)} process(es) from an earlier test were still running under " <>
            "#{inspect(@supervisor)} and were stopped: #{Enum.map_join(pids, ", ", &describe/1)}",
          []
        )

        stop_all()
    end
  end

  defp describe(pid) do
    keys = Registry.keys(Fullstack.JidoMarketAgents.ConversationRegistry, pid)

    module =
      case Process.info(pid, :dictionary) do
        {:dictionary, dictionary} -> dictionary[:"$initial_call"]
        nil -> :exited
      end

    "#{inspect(pid)} #{inspect(module)} #{inspect(keys)}"
  end

  @doc "Stops every child of the conversation supervisor and waits for each to exit."
  def stop_all do
    for pid <- running() do
      monitor = Process.monitor(pid)
      DynamicSupervisor.terminate_child(@supervisor, pid)

      receive do
        {:DOWN, ^monitor, :process, ^pid, _reason} -> :ok
      after
        @stop_timeout -> raise "#{inspect(pid)} did not stop within #{@stop_timeout} ms"
      end
    end

    :ok
  end

  @doc "The children currently running under the conversation supervisor."
  def running do
    case Process.whereis(@supervisor) do
      nil -> []
      sup -> for {_, pid, _, _} <- DynamicSupervisor.which_children(sup), is_pid(pid), do: pid
    end
  end
end
