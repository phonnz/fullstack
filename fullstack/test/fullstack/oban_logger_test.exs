defmodule Fullstack.ObanLoggerTest do
  # Not async: it changes the global Logger level and drains the shared
  # `default` queue.
  use Fullstack.DataCase, async: false

  import ExUnit.CaptureLog

  alias Fullstack.ObanLogger

  @secret "SECRET customer text +5215512345678"

  defmodule Worker do
    use Oban.Worker, queue: :default, max_attempts: 1

    @impl Oban.Worker
    def perform(%Oban.Job{args: %{"mode" => "ok"}}), do: :ok
    def perform(%Oban.Job{args: %{"mode" => "error_text", "text" => text}}), do: {:error, text}
    def perform(%Oban.Job{args: %{"mode" => "error_atom"}}), do: {:error, :twilio_unavailable}
    def perform(%Oban.Job{args: %{"mode" => "cancel", "text" => text}}), do: {:cancel, text}
    def perform(%Oban.Job{args: %{"mode" => "raise", "text" => text}}), do: raise(text)
  end

  setup do
    level = Logger.level()
    Logger.configure(level: :debug)
    on_exit(fn -> Logger.configure(level: level) end)
  end

  defp run(args) do
    capture_log([level: :debug], fn ->
      {:ok, job} = Oban.insert(Worker.new(args))
      Oban.drain_queue(queue: :default)
      send(self(), {:job, job})
    end)
    |> then(fn log ->
      assert_received {:job, job}
      {job, log}
    end)
  end

  describe "attachment" do
    test "the logger is attached at boot and Oban's default logger is not" do
      ids =
        for event <- [[:oban, :job, :start], [:oban, :job, :stop], [:oban, :job, :exception]],
            %{id: id} <- :telemetry.list_handlers(event),
            do: id

      assert "fullstack-oban-logger" in ids
      refute :oban_default_logger in ids
      refute Enum.any?(ids, &(&1 |> inspect() |> String.contains?("oban_default_logger")))
    end

    test "attach/0 is idempotent" do
      assert :ok = ObanLogger.attach()
      assert :ok = ObanLogger.attach()
    end
  end

  describe "job logs" do
    test "a successful job logs worker, queue, id, attempt, state and duration" do
      {job, log} = run(%{"mode" => "ok", "text" => @secret})

      assert log =~
               "[oban] job.start worker=#{inspect(Worker)} queue=default id=#{job.id} attempt=1"

      assert log =~
               "[oban] job.stop worker=#{inspect(Worker)} queue=default id=#{job.id} attempt=1"

      assert log =~ "state=success"
      assert log =~ ~r/duration_ms=\d+/
    end

    test "never logs the job arguments" do
      {_job, log} = run(%{"mode" => "ok", "text" => @secret})

      refute log =~ "SECRET"
      refute log =~ "5215512345678"
      refute log =~ "args"
    end

    test "an error return logs a label for an atom reason and redacts text reasons" do
      {job, log} = run(%{"mode" => "error_atom", "text" => @secret})
      assert log =~ "[oban] job.exception worker=#{inspect(Worker)} queue=default id=#{job.id}"
      # max_attempts is 1, so the failed attempt is the last one.
      assert log =~ "state=discard"
      assert log =~ "error=twilio_unavailable"
      refute log =~ "SECRET"

      {_job, log} = run(%{"mode" => "error_text", "text" => @secret})
      assert log =~ "error=redacted"
      refute log =~ "SECRET"
      refute log =~ "5215512345678"
    end

    test "a raise logs the exception module, never its message" do
      {_job, log} = run(%{"mode" => "raise", "text" => @secret})

      assert log =~ "job.exception"
      assert log =~ "error=RuntimeError"
      refute log =~ "SECRET"
      refute log =~ "5215512345678"
    end

    test "a cancelled job logs its state without the cancel reason" do
      {_job, log} = run(%{"mode" => "cancel", "text" => @secret})

      assert log =~ "state=cancelled"
      refute log =~ "SECRET"
    end
  end
end
