defmodule Fullstack.Channels.WhatsApp.OutboundSweepWorkerTest do
  use Fullstack.DataCase, async: false

  alias Fullstack.Channels
  alias Fullstack.Channels.{OutboundMessage, Twilio}
  alias Fullstack.Channels.WhatsApp.{Outbound, OutboundSweepWorker, OutboundWorker}
  alias Fullstack.JidoMarketAgents.Conversations
  alias Fullstack.JidoMarketAgents.Conversations.Message

  @from "whatsapp:+5215512345678"

  setup do
    test_pid = self()

    Req.Test.stub(Twilio, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:sent, URI.decode_query(body)["Body"]})
      conn |> Plug.Conn.put_status(201) |> Req.Test.json(%{"sid" => "SM1"})
    end)

    {:ok, identity} = Channels.resolve_identity("whatsapp", @from)
    {:ok, record} = Conversations.create(identity.user_id)
    {:ok, identity} = Channels.set_active_conversation(identity, record.id)
    %{identity: identity, id: record.id}
  end

  defp reply(id, content) do
    {:ok, message} = Conversations.append_message(id, %{role: "assistant", content: content})
    message
  end

  defp rows(identity_id) do
    Repo.all(from o in OutboundMessage, where: o.identity_id == ^identity_id, order_by: o.seq)
  end

  defp age(query, hours) do
    stale = NaiveDateTime.add(NaiveDateTime.utc_now(), -hours * 3600, :second)
    Repo.update_all(query, set: [inserted_at: stale])
  end

  test "a reply committed while no relay ran is recorded and a flush job is queued",
       %{identity: identity, id: id} do
    reply(id, "Missed by every relay")

    assert :ok = perform_job(OutboundSweepWorker, %{})

    assert [%{status: :pending}] = rows(identity.id)

    assert_enqueued(
      worker: OutboundWorker,
      args: %{"identity_id" => identity.id, "conversation_id" => id}
    )

    [job] = all_enqueued(worker: OutboundWorker)
    assert :ok = perform_job(OutboundWorker, job.args)
    assert_received {:sent, "Missed by every relay"}
  end

  test "replies that are already in the ledger are left alone",
       %{identity: identity, id: id} do
    reply(id, "Known")
    {:ok, 1} = Outbound.enqueue_pending(identity.id, id)
    [job] = all_enqueued(worker: OutboundWorker)
    perform_job(OutboundWorker, job.args)
    Repo.delete_all(Oban.Job)

    assert :ok = perform_job(OutboundSweepWorker, %{})

    assert [%{status: :sent}] = rows(identity.id)
    refute_enqueued(worker: OutboundWorker)
  end

  test "a reply older than the 24 hour window is not picked up", %{identity: identity, id: id} do
    old = reply(id, "Too old")
    age(from(m in Message, where: m.id == ^old.id), 25)

    assert :ok = perform_job(OutboundSweepWorker, %{})

    assert [] = rows(identity.id)
    refute_enqueued(worker: OutboundWorker)
  end

  test "pending rows with no live flush job get a new job",
       %{identity: identity, id: id} do
    reply(id, "Stranded")
    {:ok, 1} = Outbound.enqueue_pending(identity.id, id)
    # The job was discarded after its last attempt.
    Repo.update_all(from(j in Oban.Job), set: [state: "discarded"])

    assert :ok = perform_job(OutboundSweepWorker, %{})

    assert [_discarded, %{state: "available"}] =
             Repo.all(from j in Oban.Job, order_by: j.id) |> Enum.map(&Map.take(&1, [:state]))
  end

  test "pending rows that already have a live flush job get no second one",
       %{identity: identity, id: id} do
    reply(id, "Waiting")
    {:ok, 1} = Outbound.enqueue_pending(identity.id, id)

    assert :ok = perform_job(OutboundSweepWorker, %{})

    assert [_one_job] = all_enqueued(worker: OutboundWorker)
  end

  test "pending rows older than 24 hours expire and are never sent",
       %{identity: identity, id: id} do
    reply(id, "Stale pending")
    reply(id, "Fresh pending")
    {:ok, 2} = Outbound.enqueue_pending(identity.id, id)
    first = hd(rows(identity.id))
    age(from(o in OutboundMessage, where: o.id == ^first.id), 25)

    assert :ok = perform_job(OutboundSweepWorker, %{})

    assert [:expired, :pending] = Enum.map(rows(identity.id), & &1.status)

    [job | _] = all_enqueued(worker: OutboundWorker)
    assert :ok = perform_job(OutboundWorker, job.args)
    assert_received {:sent, "Fresh pending"}
    refute_received {:sent, "Stale pending"}
  end

  test "the sweep finds candidates without loading messages for idle senders",
       %{identity: identity, id: id} do
    reply(id, "Already handled")
    settle(identity.id, id)
    for n <- 1..5, do: idle_sender(n)
    Repo.delete_all(Oban.Job)
    Repo.delete_all(Oban.Job)
    test_pid = self()

    :telemetry.attach(
      "sweep-queries",
      [:fullstack, :repo, :query],
      fn _event, _measurements, metadata, _config -> send(test_pid, {:query, metadata.query}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach("sweep-queries") end)

    assert :ok = perform_job(OutboundSweepWorker, %{})

    # One query finds the candidates; nothing is loaded per sender.
    queries = drain_queries()
    assert [_one] = Enum.filter(queries, &(&1 =~ "jido_conversation_messages"))
    refute_enqueued(worker: OutboundWorker, args: %{"conversation_id" => id})
  end

  defp idle_sender(n) do
    {:ok, identity} = Channels.resolve_identity("whatsapp", "whatsapp:+52155000000#{n}")
    {:ok, record} = Conversations.create(identity.user_id)
    {:ok, _} = Channels.set_active_conversation(identity, record.id)
    reply(record.id, "Handled #{n}")
    settle(identity.id, record.id)
  end

  # Records the reply and sends it, so nothing is left for the sweep.
  defp settle(identity_id, conversation_id) do
    {:ok, 1} = Outbound.enqueue_pending(identity_id, conversation_id)
    args = %{"identity_id" => identity_id, "conversation_id" => conversation_id}
    :ok = perform_job(OutboundWorker, args)
  end

  defp drain_queries do
    receive do
      {:query, query} -> [query | drain_queries()]
    after
      0 -> []
    end
  end

  test "it runs every minute on the default queue" do
    assert OutboundSweepWorker.__opts__()[:queue] == :default

    plugins = Application.fetch_env!(:fullstack, Oban)[:plugins]
    assert {Oban.Plugins.Cron, opts} = List.keyfind(plugins, Oban.Plugins.Cron, 0)
    assert {"* * * * *", OutboundSweepWorker} in opts[:crontab]
  end
end
