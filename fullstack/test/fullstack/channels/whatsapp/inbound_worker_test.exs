defmodule Fullstack.Channels.WhatsApp.InboundWorkerTest do
  # Not async: the relay, the conversation and the message buffer run under
  # the application's supervisors and need the shared sandbox and a shared
  # Req.Test stub.
  use Fullstack.DataCase, async: false

  import Ecto.Query
  import ExUnit.CaptureLog

  alias Fullstack.Channels.{Identity, InboundMessage, OutboundMessage, Twilio}
  alias Fullstack.Channels.WhatsApp
  alias Fullstack.Channels.WhatsApp.{InboundWorker, OutboundWorker}

  alias Fullstack.JidoMarketAgents.{
    ConversationSupervisor,
    Conversations,
    MessageBufferSupervisor
  }

  @from "whatsapp:+5215512345678"
  @text "I sell coffee in Puebla"
  @failure_text "Something went wrong on our side. Please send your message again."
  @buffers Fullstack.JidoMarketAgents.MessageBufferSupervisor

  # Every LLM role fails, so the pipeline answers with its error message
  # without any network call.
  defmodule FailingBackend do
    @behaviour Fullstack.JidoMarketAgents.LLM.Backend
    def capabilities(_), do: [:json_object]
    def validate_config(_), do: :ok
    def chat_completion(_messages, _opts), do: {:error, :unavailable}
  end

  setup do
    test_pid = self()
    Req.Test.set_req_test_to_shared()

    Req.Test.stub(Twilio, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      params = URI.decode_query(body)
      send(test_pid, {:sent, params["To"], params["Body"]})
      conn |> Plug.Conn.put_status(201) |> Req.Test.json(%{"sid" => "SMout"})
    end)

    agents = Application.get_env(:fullstack, Fullstack.JidoMarketAgents, [])

    failing =
      Enum.reduce([:validator, :researcher, :analyzer, :systems, :strategy], agents, fn role,
                                                                                        acc ->
        Keyword.put(acc, :"#{role}_backend", {FailingBackend, model: "fail"})
      end)

    Application.put_env(:fullstack, Fullstack.JidoMarketAgents, failing)
    before = running_children()

    on_exit(fn ->
      Application.put_env(:fullstack, Fullstack.JidoMarketAgents, agents)
      Supervisor.restart_child(Fullstack.Supervisor, @buffers)
      stop_children_started_since(before)
    end)

    {:noreply, job} = receive_message("SM1", @text)
    %{job: job, args: job.args}
  end

  defp running_children do
    for sup <- [ConversationSupervisor, MessageBufferSupervisor],
        {_, pid, _, _} <- DynamicSupervisor.which_children(sup),
        into: MapSet.new(),
        do: {sup, pid}
  end

  defp stop_children_started_since(before) do
    running_children()
    |> MapSet.difference(before)
    |> Enum.each(fn {sup, pid} -> DynamicSupervisor.terminate_child(sup, pid) end)
  end

  # Runs the synchronous phase and returns the job it committed.
  defp receive_message(sid, body) do
    :noreply = WhatsApp.receive_message(%{from: @from, body: body, message_sid: sid})
    [job] = all_enqueued(worker: InboundWorker)
    {:noreply, job}
  end

  # The relay records the reply in the ledger and enqueues the flush job
  # asynchronously: wait for the job, then run it like the queue would.
  defp flush_outbound do
    job = await_job(OutboundWorker, 40)
    assert :ok = perform_job(OutboundWorker, job.args)
  end

  defp await_job(worker, 0), do: flunk("no #{inspect(worker)} job was enqueued")

  defp await_job(worker, tries) do
    case all_enqueued(worker: worker) do
      [job | _] ->
        job

      [] ->
        Process.sleep(50)
        await_job(worker, tries - 1)
    end
  end

  defp inbound(sid), do: Repo.get_by!(InboundMessage, channel: "whatsapp", external_id: sid)

  defp user_messages(conversation_id) do
    for message <- Conversations.list_messages(conversation_id),
        to_string(message.role) == "user",
        do: message.content
  end

  defp buffers_down, do: Supervisor.terminate_child(Fullstack.Supervisor, @buffers)
  defp buffers_up, do: Supervisor.restart_child(Fullstack.Supervisor, @buffers)

  test "the job carries ids and the text, nothing else", %{args: args} do
    identity = Repo.get_by!(Identity, external_id: @from)

    assert args == %{
             "message_sid" => "SM1",
             "identity_id" => identity.id,
             "conversation_id" => identity.active_conversation_id,
             "text" => @text
           }

    assert inbound("SM1").forwarded_at == nil
  end

  test "forwards the text once and marks the message forwarded", %{args: args} do
    assert :ok = perform_job(InboundWorker, args)

    # The reply is queued, not sent by the relay.
    flush_outbound()
    assert_received {:sent, @from, "Stage failed. Please try again."}
    assert user_messages(args["conversation_id"]) == [@text]
    assert inbound("SM1").forwarded_at
  end

  test "a forward failure is retried and the text then arrives exactly once", %{args: args} do
    buffers_down()

    # The relay is already listening when the enqueue step fails.
    assert {:error, :exit} = perform_job(InboundWorker, args)
    assert [{_, _}] = relay_lookup(args["conversation_id"])
    assert inbound("SM1").forwarded_at == nil
    assert user_messages(args["conversation_id"]) == []

    {:ok, _} = buffers_up()
    assert :ok = perform_job(InboundWorker, args)

    flush_outbound()
    assert_received {:sent, @from, "Stage failed. Please try again."}
    refute_receive {:sent, _, _}, 300
    assert user_messages(args["conversation_id"]) == [@text]
  end

  test "a retried job after a successful forward does not forward again", %{args: args} do
    assert :ok = perform_job(InboundWorker, args)
    flush_outbound()
    assert_received {:sent, @from, "Stage failed. Please try again."}

    assert :ok = perform_job(InboundWorker, args)

    refute_receive {:sent, _, _}, 300
    assert user_messages(args["conversation_id"]) == [@text]
  end

  describe "permanent errors" do
    test "a missing inbound row cancels", %{args: args} do
      args = %{args | "message_sid" => "SM-unknown"}
      assert {:cancel, :inbound_message_not_found} = perform_job(InboundWorker, args)
    end

    test "a missing identity cancels", %{args: args} do
      args = %{args | "identity_id" => Ecto.UUID.generate()}
      assert {:cancel, :identity_not_found} = perform_job(InboundWorker, args)
    end

    test "a missing user cancels", %{args: args} do
      identity = Repo.get!(Identity, args["identity_id"])
      Repo.delete_all(from u in Fullstack.Accounts.User, where: u.id == ^identity.user_id)

      assert {:cancel, :identity_not_found} = perform_job(InboundWorker, args)
    end

    test "a conversation the user does not own cancels", %{args: args} do
      args = %{args | "conversation_id" => Ecto.UUID.generate()}
      assert {:cancel, :not_found} = perform_job(InboundWorker, args)
      assert inbound("SM1").forwarded_at == nil
    end
  end

  test "a raise is logged without frame arguments, so the text never reaches the log",
       %{args: args} do
    # No "conversation_id": the forward step raises FunctionClauseError, whose
    # stacktrace frame holds the arguments, text included.
    malformed = Map.delete(args, "conversation_id")

    log =
      capture_log(fn ->
        assert {:error, :raised} = perform_job(InboundWorker, malformed)
      end)

    assert log =~ "FunctionClauseError"
    assert log =~ "SM1"
    refute log =~ @text
  end

  describe "final failure" do
    test "tells the sender to resend, without logging the message", %{args: args} do
      buffers_down()

      log =
        capture_log(fn ->
          assert {:error, :exit} = perform_job(InboundWorker, args, attempt: 5, max_attempts: 5)
        end)

      # The notice is queued through the ledger, not sent by the job.
      refute_received {:sent, _, _}

      assert [%{kind: :notice, notice: "resend", status: :pending}] =
               Repo.all(from o in OutboundMessage, where: o.notice == "resend")

      assert_enqueued(
        worker: OutboundWorker,
        args: %{
          "identity_id" => args["identity_id"],
          "conversation_id" => args["conversation_id"]
        }
      )

      assert :ok = perform_job(OutboundWorker, hd(all_enqueued(worker: OutboundWorker)).args)
      assert_received {:sent, @from, @failure_text}
      assert log =~ "SM1"
      refute log =~ @text
    end

    test "does not notify the sender before the last attempt", %{args: args} do
      buffers_down()

      assert {:error, :exit} = perform_job(InboundWorker, args, attempt: 1, max_attempts: 5)
      refute_receive {:sent, _, _}, 200
    end
  end

  describe "login URL builder" do
    defmodule StubLogin do
      def login_url(user, conversation_id), do: "https://stub.test/#{user.id}/#{conversation_id}"
    end

    setup do
      original = Application.fetch_env!(:fullstack, WhatsApp)
      on_exit(fn -> Application.put_env(:fullstack, WhatsApp, original) end)
    end

    test "uses the configured {module, function}", %{args: args} do
      Application.put_env(:fullstack, WhatsApp, login_url: {StubLogin, :login_url})
      identity = Repo.get!(Identity, args["identity_id"])

      url = WhatsApp.login_url_fun(identity.user_id).(args["conversation_id"])

      assert url == "https://stub.test/#{identity.user_id}/#{args["conversation_id"]}"
    end

    test "raises a clear error when it is not configured" do
      Application.put_env(:fullstack, WhatsApp, [])

      assert_raise ArgumentError, ~r/login_url: \{module, function\}/, fn ->
        WhatsApp.login_url_fun(Ecto.UUID.generate())
      end
    end
  end

  test "the worker declares its queue, attempts, backoff and timeout" do
    assert InboundWorker.__opts__()[:queue] == :whatsapp_inbound
    assert InboundWorker.__opts__()[:max_attempts] > 1

    job = %Oban.Job{attempt: 1, max_attempts: 5}
    assert InboundWorker.backoff(job) < InboundWorker.backoff(%{job | attempt: 4})
    assert is_integer(InboundWorker.timeout(job))
  end

  defp relay_lookup(conversation_id) do
    Registry.lookup(
      Fullstack.JidoMarketAgents.ConversationRegistry,
      {:whatsapp_relay, conversation_id}
    )
  end
end
