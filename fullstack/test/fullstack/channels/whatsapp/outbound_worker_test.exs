defmodule Fullstack.Channels.WhatsApp.OutboundWorkerTest do
  use Fullstack.DataCase, async: false

  import ExUnit.CaptureLog

  alias Fullstack.Channels
  alias Fullstack.Channels.{OutboundMessage, Twilio}
  alias Fullstack.Channels.WhatsApp.{Outbound, OutboundWorker}
  alias Fullstack.JidoMarketAgents.Conversations

  @from "whatsapp:+5215512345678"

  setup do
    test_pid = self()
    {:ok, script} = Agent.start_link(fn -> [] end)

    # Each request takes the next scripted response; the default is a 201.
    Req.Test.stub(Twilio, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      params = URI.decode_query(body)
      send(test_pid, {:sent, params["To"], params["Body"]})

      case Agent.get_and_update(script, fn
             [next | rest] -> {next, rest}
             [] -> {:ok, []}
           end) do
        :ok ->
          conn |> Plug.Conn.put_status(201) |> Req.Test.json(%{"sid" => "SMout"})

        {status, payload} ->
          conn |> Plug.Conn.put_status(status) |> Req.Test.json(payload)

        :transport_error ->
          Req.Test.transport_error(conn, :econnrefused)
      end
    end)

    {:ok, identity} = Channels.resolve_identity("whatsapp", @from)
    {:ok, record} = Conversations.create(identity.user_id)
    {:ok, identity} = Channels.set_active_conversation(identity, record.id)

    %{
      identity: identity,
      id: record.id,
      script: script,
      args: %{"identity_id" => identity.id, "conversation_id" => record.id}
    }
  end

  defp script(script, responses), do: Agent.update(script, fn _ -> responses end)

  defp reply(id, content, metadata \\ %{}) do
    {:ok, message} =
      Conversations.append_message(id, %{role: "assistant", content: content, metadata: metadata})

    message
  end

  defp rows(identity_id) do
    Repo.all(from o in OutboundMessage, where: o.identity_id == ^identity_id, order_by: o.seq)
  end

  defp statuses(identity_id), do: identity_id |> rows() |> Enum.map(& &1.status)

  defp sent_bodies do
    receive do
      {:sent, _to, body} -> [body | sent_bodies()]
    after
      0 -> []
    end
  end

  test "sends the pending rows in order and marks each one sent with its Twilio sid",
       %{identity: identity, id: id, args: args} do
    reply(id, "First")
    reply(id, "Second")
    {:ok, 2} = Outbound.enqueue_pending(identity.id, id)

    assert :ok = perform_job(OutboundWorker, args)

    assert_received {:sent, @from, "First"}
    assert_received {:sent, @from, "Second"}
    refute_received {:sent, _, _}

    assert [a, b] = rows(identity.id)

    assert {a.status, a.provider_message_id, b.status} == {:sent, "SMout", :sent}
    assert %DateTime{} = a.sent_at
  end

  test "sends the chunks of one long reply in order", %{identity: identity, id: id, args: args} do
    long = Enum.map_join(1..700, " ", &"w#{String.pad_leading("#{&1}", 3, "0")}")
    reply(id, long)
    {:ok, 3} = Outbound.enqueue_pending(identity.id, id)

    assert :ok = perform_job(OutboundWorker, args)

    bodies = sent_bodies()
    assert length(bodies) == 3
    assert Enum.join(bodies, " ") == long
  end

  test "a 5xx is retried, and the retry sends only the rows not yet sent",
       %{identity: identity, id: id, args: args, script: script} do
    reply(id, "One")
    reply(id, "Two")
    reply(id, "Three")
    {:ok, 3} = Outbound.enqueue_pending(identity.id, id)
    script(script, [:ok, {503, %{"message" => "to #{@from} unavailable"}}])

    log =
      capture_log(fn ->
        assert {:error, :twilio_unavailable} = perform_job(OutboundWorker, args)
      end)

    assert statuses(identity.id) == [:sent, :pending, :pending]
    assert sent_bodies() == ["One", "Two"]
    refute log =~ "5215512345678"
    refute log =~ "Two"

    assert :ok = perform_job(OutboundWorker, args, attempt: 2)

    assert sent_bodies() == ["Two", "Three"]
    assert statuses(identity.id) == [:sent, :sent, :sent]
  end

  test "a transport error is retried and leaves the row pending",
       %{identity: identity, id: id, args: args, script: script} do
    reply(id, "One")
    {:ok, 1} = Outbound.enqueue_pending(identity.id, id)
    script(script, [:transport_error])

    capture_log(fn ->
      assert {:error, :twilio_unreachable} = perform_job(OutboundWorker, args)
    end)

    assert statuses(identity.id) == [:pending]
  end

  test "a 429 snoozes the job and leaves the row pending",
       %{identity: identity, id: id, args: args, script: script} do
    reply(id, "One")
    {:ok, 1} = Outbound.enqueue_pending(identity.id, id)
    script(script, [{429, %{"code" => 20429}}])

    assert {:snooze, seconds} = perform_job(OutboundWorker, args)

    assert is_integer(seconds) and seconds > 0
    assert statuses(identity.id) == [:pending]
  end

  test "a permanent 4xx marks the row failed with the Twilio code and sends the next row",
       %{identity: identity, id: id, args: args, script: script} do
    reply(id, "Rejected")
    reply(id, "Next")
    {:ok, 2} = Outbound.enqueue_pending(identity.id, id)
    script(script, [{400, %{"code" => 21211, "message" => "Invalid 'To' #{@from}"}}])

    log = capture_log(fn -> assert :ok = perform_job(OutboundWorker, args) end)

    assert [failed, sent] = rows(identity.id)
    assert {failed.status, failed.error, sent.status} == {:failed, "twilio_21211", :sent}
    assert sent_bodies() == ["Rejected", "Next"]
    refute log =~ "5215512345678"
    refute log =~ "Rejected"
    assert log =~ failed.id
  end

  test "a 4xx without a Twilio code is labelled with its status",
       %{identity: identity, id: id, args: args, script: script} do
    reply(id, "One")
    {:ok, 1} = Outbound.enqueue_pending(identity.id, id)
    script(script, [{403, %{"message" => "forbidden"}}])

    capture_log(fn -> assert :ok = perform_job(OutboundWorker, args) end)

    assert [%{status: :failed, error: "http_403"}] = rows(identity.id)
  end

  test "missing Twilio configuration marks the row failed and moves on",
       %{identity: identity, id: id, args: args} do
    original = Application.fetch_env!(:fullstack, Twilio)
    Application.put_env(:fullstack, Twilio, Keyword.delete(original, :account_sid))
    on_exit(fn -> Application.put_env(:fullstack, Twilio, original) end)

    reply(id, "One")
    reply(id, "Two")
    {:ok, 2} = Outbound.enqueue_pending(identity.id, id)

    capture_log(fn -> assert :ok = perform_job(OutboundWorker, args) end)

    assert [%{error: "not_configured"}, %{error: "not_configured"}] = rows(identity.id)
    assert statuses(identity.id) == [:failed, :failed]
  end

  test "a stage notice gets its login link when it is sent, never stored",
       %{identity: identity, id: id, args: args} do
    json = Jason.encode!(%{"summary" => "secret analysis"})
    reply(id, json, %{"type" => "business_analysis"})
    {:ok, 1} = Outbound.enqueue_pending(identity.id, id)

    refute inspect(rows(identity.id)) =~ "/whatsapp/login/"
    refute inspect(all_enqueued(worker: OutboundWorker)) =~ "/whatsapp/login/"

    assert :ok = perform_job(OutboundWorker, args)

    assert_received {:sent, @from, notice}

    assert notice =~
             "Your business analysis is ready. Open it here (single-use link, valid 15 minutes): "

    assert notice =~ "/whatsapp/login/"
    assert notice =~ "conversation_id=#{id}"
    refute notice =~ "secret analysis"
    refute inspect(rows(identity.id)) =~ "/whatsapp/login/"
  end

  test "a stage notice without a link says to sign in on the web",
       %{identity: identity, id: id, args: args} do
    original = Application.fetch_env!(:fullstack, Fullstack.Channels.WhatsApp)

    defmodule NoLink do
      def login_url(_user, _conversation_id), do: nil
    end

    Application.put_env(:fullstack, Fullstack.Channels.WhatsApp, login_url: {NoLink, :login_url})
    on_exit(fn -> Application.put_env(:fullstack, Fullstack.Channels.WhatsApp, original) end)

    reply(id, "{}", %{"type" => "tech_strategy"})
    {:ok, 1} = Outbound.enqueue_pending(identity.id, id)

    assert :ok = perform_job(OutboundWorker, args)

    assert_received {:sent, @from,
                     "Your technology strategy is ready. Sign in on the web to see it."}
  end

  test "notices are sent from their key, in order with the replies",
       %{identity: identity, id: id, args: args} do
    reply(id, "A reply")
    {:ok, 1} = Outbound.enqueue_pending(identity.id, id)
    :ok = Outbound.enqueue_notice(identity.id, id, :rate_limited)
    :ok = Outbound.enqueue_notice(identity.id, id, :resend)

    assert :ok = perform_job(OutboundWorker, args)

    assert sent_bodies() == [
             "A reply",
             "You are sending messages faster than I can process them. I will answer as soon as possible.",
             "Something went wrong on our side. Please send your message again."
           ]
  end

  test "an identity that is gone cancels the job", %{id: id} do
    args = %{"identity_id" => Ecto.UUID.generate(), "conversation_id" => id}

    assert {:cancel, :identity_not_found} = perform_job(OutboundWorker, args)
  end

  test "rows of another recipient are not touched", %{identity: identity, id: id, args: args} do
    {:ok, other} = Channels.resolve_identity("whatsapp", "whatsapp:+5215599999999")
    reply(id, "Mine")
    {:ok, 1} = Outbound.enqueue_pending(identity.id, id)
    {:ok, 1} = Outbound.enqueue_pending(other.id, id)

    assert :ok = perform_job(OutboundWorker, args)

    assert statuses(identity.id) == [:sent]
    assert statuses(other.id) == [:pending]
  end

  test "one job sends a bounded number of rows and queues a follow-up",
       %{identity: identity, id: id, args: args} do
    for n <- 1..25, do: reply(id, "m#{n}")
    {:ok, 25} = Outbound.enqueue_pending(identity.id, id)
    Repo.delete_all(Oban.Job)

    assert :ok = perform_job(OutboundWorker, args)

    assert Enum.count(statuses(identity.id), &(&1 == :sent)) == 20
    assert_enqueued(worker: OutboundWorker, args: args)

    assert :ok = perform_job(OutboundWorker, args)
    assert Enum.all?(statuses(identity.id), &(&1 == :sent))
  end

  test "a raise is logged with frame arity only, without the text",
       %{identity: identity, id: id, args: args} do
    reply(id, "private text")
    {:ok, 1} = Outbound.enqueue_pending(identity.id, id)

    original = Application.fetch_env!(:fullstack, Fullstack.Channels.WhatsApp)
    Application.put_env(:fullstack, Fullstack.Channels.WhatsApp, [])
    on_exit(fn -> Application.put_env(:fullstack, Fullstack.Channels.WhatsApp, original) end)

    # A stage notice needs the login builder, so this reply is a stage result.
    Repo.update_all(from(o in OutboundMessage),
      set: [kind: :stage_notice, notice: "market_research"]
    )

    log = capture_log(fn -> assert {:error, :raised} = perform_job(OutboundWorker, args) end)

    assert log =~ "ArgumentError"
    refute log =~ "private text"
    assert statuses(identity.id) == [:pending]
  end

  test "the worker declares its queue, attempts, backoff, timeout and uniqueness" do
    assert OutboundWorker.__opts__()[:queue] == :whatsapp_outbound
    assert OutboundWorker.__opts__()[:max_attempts] > 1

    job = %Oban.Job{attempt: 1, max_attempts: 5}
    assert OutboundWorker.backoff(job) < OutboundWorker.backoff(%{job | attempt: 4})
    assert OutboundWorker.timeout(job) < :timer.minutes(30)
    assert OutboundWorker.__opts__()[:unique][:states] == [:available, :scheduled, :retryable]
  end
end
