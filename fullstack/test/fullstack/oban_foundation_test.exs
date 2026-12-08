defmodule Fullstack.ObanFoundationTest do
  use Fullstack.DataCase, async: true

  alias Ecto.Multi
  alias Fullstack.Waitlist.Signup

  defmodule ProbeWorker do
    @moduledoc false
    use Oban.Worker, queue: :default

    @impl Oban.Worker
    def perform(%Oban.Job{args: %{"result" => "ok"}}), do: :ok
    def perform(%Oban.Job{args: %{"result" => "error"}}), do: {:error, :boom}
    def perform(%Oban.Job{args: %{"result" => "cancel"}}), do: {:cancel, :not_needed}
  end

  describe "supervised instance" do
    # In :manual testing mode Oban strips queues and plugins from the running
    # config, so those are asserted on the application environment that
    # production boots from.
    test "runs under the app repo in manual testing mode" do
      config = Oban.config()

      assert config.testing == :manual
      assert config.repo == Fullstack.Repo
    end

    test "configures the default queue with concurrency 5" do
      assert Application.fetch_env!(:fullstack, Oban)[:queues][:default] == 5
    end

    test "prunes after 7 days and rescues stuck jobs after 30 minutes" do
      plugins = Application.fetch_env!(:fullstack, Oban)[:plugins]

      assert {Oban.Plugins.Pruner, pruner_opts} = List.keyfind(plugins, Oban.Plugins.Pruner, 0)
      assert pruner_opts[:max_age] == 7 * 24 * 60 * 60

      assert {Oban.Plugins.Lifeline, lifeline_opts} =
               List.keyfind(plugins, Oban.Plugins.Lifeline, 0)

      assert lifeline_opts[:rescue_after] == :timer.minutes(30)
    end
  end

  describe "transactional enqueue" do
    test "the job is enqueued with the row once the transaction commits" do
      assert {:ok, %{signup: signup, job: job}} =
               Multi.new()
               |> Multi.insert(:signup, Signup.changeset(%Signup{}, %{email: "a@example.com"}))
               |> Oban.insert(:job, fn %{signup: s} ->
                 ProbeWorker.new(%{"result" => "ok", "signup_id" => s.id})
               end)
               |> Repo.transaction()

      assert Repo.get(Signup, signup.id)
      assert job.state == "available"
      assert_enqueued(worker: ProbeWorker, args: %{"result" => "ok", "signup_id" => signup.id})
    end

    test "neither the row nor the job exists when the transaction rolls back" do
      assert {:error, :abort, :rolled_back, _} =
               Multi.new()
               |> Multi.insert(:signup, Signup.changeset(%Signup{}, %{email: "b@example.com"}))
               |> Oban.insert(:job, ProbeWorker.new(%{"result" => "ok"}))
               |> Multi.run(:abort, fn _repo, _changes -> {:error, :rolled_back} end)
               |> Repo.transaction()

      refute Repo.get_by(Signup, email: "b@example.com")
      refute_enqueued(worker: ProbeWorker)
    end
  end

  describe "perform_job/2" do
    test "returns what the worker returns" do
      assert :ok = perform_job(ProbeWorker, %{"result" => "ok"})
      assert {:error, :boom} = perform_job(ProbeWorker, %{"result" => "error"})
      assert {:cancel, :not_needed} = perform_job(ProbeWorker, %{"result" => "cancel"})
    end
  end
end
