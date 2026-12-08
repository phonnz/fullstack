defmodule Fullstack.Channels.WhatsApp.RelayTest do
  # Not async: the relay runs under the application's supervisor and reads
  # persisted messages, so it needs the shared sandbox.
  use Fullstack.DataCase, async: false

  import ExUnit.CaptureLog

  alias Fullstack.Channels
  alias Fullstack.Channels.{OutboundMessage, Twilio}
  alias Fullstack.Channels.WhatsApp.{OutboundWorker, Relay}
  alias Fullstack.JidoMarketAgents.{Conversation, Conversations}

  @from "whatsapp:+5215512345678"

  setup do
    test_pid = self()

    Req.Test.stub(Twilio, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      params = URI.decode_query(body)
      send(test_pid, {:sent, params["To"], params["Body"]})
      conn |> Plug.Conn.put_status(201) |> Req.Test.json(%{"sid" => "SM1"})
    end)

    {:ok, identity} = Channels.resolve_identity("whatsapp", @from)
    {:ok, record} = Conversations.create(identity.user_id)
    {:ok, identity} = Channels.set_active_conversation(identity, record.id)

    %{identity: identity, id: record.id}
  end

  defp start_relay(id, identity, opts \\ []) do
    {:ok, pid} = Relay.ensure_started(id, Keyword.merge([identity_id: identity.id], opts))

    # Wait for the catch-up, and stop the relay before the sandbox owner exits.
    :sys.get_state(pid)

    on_exit(fn ->
      DynamicSupervisor.terminate_child(Fullstack.JidoMarketAgents.ConversationSupervisor, pid)
    end)

    pid
  end

  # The broadcast reaches the relay's mailbox before it returns, so a
  # synchronous call afterwards waits until the relay has handled it.
  defp broadcast(pid, id, event, payload) do
    Phoenix.PubSub.broadcast(Fullstack.PubSub, Conversation.topic(id), {event, payload})
    :sys.get_state(pid)
    :ok
  end

  defp reply(id, content, metadata \\ %{}) do
    {:ok, message} =
      Conversations.append_message(id, %{role: "assistant", content: content, metadata: metadata})

    message
  end

  defp rows(identity_id) do
    Repo.all(from o in OutboundMessage, where: o.identity_id == ^identity_id, order_by: o.seq)
  end

  test "a broadcast records the new replies in the ledger and sends nothing itself",
       %{identity: identity, id: id} do
    pid = start_relay(id, identity)
    {:ok, _} = Conversations.append_message(id, %{role: "user", content: "I sell coffee"})
    first = reply(id, "Which country?")

    broadcast(pid, id, :extraction_complete, %{messages: []})

    assert [row] = rows(identity.id)
    assert {row.source_message_id, row.status} == {first.id, :pending}
    assert_enqueued(worker: OutboundWorker, args: %{"identity_id" => identity.id})
    refute_received {:sent, _, _}
  end

  test "the same messages broadcast again add nothing", %{identity: identity, id: id} do
    pid = start_relay(id, identity)
    reply(id, "One")

    broadcast(pid, id, :extraction_complete, %{messages: []})
    broadcast(pid, id, :message_received, %{messages: []})

    assert [_one] = rows(identity.id)
    assert [_one_job] = all_enqueued(worker: OutboundWorker)
  end

  test "replies arrive in conversation order across broadcasts", %{identity: identity, id: id} do
    pid = start_relay(id, identity)
    reply(id, "A")
    broadcast(pid, id, :extraction_complete, %{messages: []})
    reply(id, "B")
    reply(id, "C")
    broadcast(pid, id, :extraction_complete, %{messages: []})

    assert :ok =
             perform_job(OutboundWorker, %{"identity_id" => identity.id, "conversation_id" => id})

    assert_received {:sent, @from, "A"}
    assert_received {:sent, @from, "B"}
    assert_received {:sent, @from, "C"}
  end

  test "a reply committed while no relay runs is recorded when the relay starts",
       %{identity: identity, id: id} do
    reply(id, "Committed with no relay")

    pid = start_relay(id, identity)
    :sys.get_state(pid)

    assert [%{status: :pending}] = rows(identity.id)
    assert_enqueued(worker: OutboundWorker, args: %{"conversation_id" => id})
  end

  test "history already in the ledger as skipped is not sent when the relay starts",
       %{identity: identity, id: id} do
    old = reply(id, "Old reply")
    now = NaiveDateTime.utc_now(:second)

    Repo.insert_all(OutboundMessage, [
      %{
        id: Ecto.UUID.generate(),
        identity_id: identity.id,
        conversation_id: id,
        source_message_id: old.id,
        kind: :text,
        chunk_index: 0,
        status: :skipped,
        inserted_at: now,
        updated_at: now
      }
    ])

    pid = start_relay(id, identity)
    reply(id, "New reply")
    broadcast(pid, id, :message_received, %{messages: []})

    assert [%{status: :skipped}, %{status: :pending} = pending] = rows(identity.id)
    assert pending.source_message_id != old.id
    assert [_one_job] = all_enqueued(worker: OutboundWorker)
  end

  test "a stage result is recorded as a notice row", %{identity: identity, id: id} do
    pid = start_relay(id, identity)
    reply(id, Jason.encode!(%{"summary" => "secret analysis"}), %{"type" => "business_analysis"})

    broadcast(pid, id, :research_complete, %{messages: []})

    assert [%{kind: :stage_notice, notice: "business_analysis"}] = rows(identity.id)
  end

  test "a rate limit broadcast records the rate limited notice", %{identity: identity, id: id} do
    pid = start_relay(id, identity)

    broadcast(pid, id, :rate_limited, %{conversation_id: id})

    assert [%{kind: :notice, notice: "rate_limited", status: :pending}] = rows(identity.id)
    assert_enqueued(worker: OutboundWorker, args: %{"identity_id" => identity.id})
  end

  test "an enqueue error is logged with ids only and the relay keeps running", %{id: id} do
    ghost = %{id: Ecto.UUID.generate()}
    reply(id, "private reply text")

    log =
      capture_log(fn ->
        pid = start_relay(id, ghost)
        broadcast(pid, id, :message_received, %{messages: []})
        assert Process.alive?(pid)
      end)

    assert log =~ id
    assert log =~ ghost.id
    refute log =~ "private reply text"
  end

  test "ensure_started/2 reuses a running relay", %{identity: identity, id: id} do
    pid = start_relay(id, identity)
    assert {:ok, ^pid} = Relay.ensure_started(id, identity_id: identity.id)
  end

  test "stops after the idle timeout", %{identity: identity, id: id} do
    pid = start_relay(id, identity, idle_timeout_ms: 50)
    ref = Process.monitor(pid)

    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 500
  end

  test "the relay is subscribed before ensure_started/2 returns", %{identity: identity, id: id} do
    pid = start_relay(id, identity)

    subscribers =
      Fullstack.PubSub |> Registry.lookup(Conversation.topic(id)) |> Enum.map(&elem(&1, 0))

    assert pid in subscribers
  end
end
