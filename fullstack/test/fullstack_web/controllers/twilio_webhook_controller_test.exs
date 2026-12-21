defmodule FullstackWeb.TwilioWebhookControllerTest do
  # Not async: the relay and the conversation run under the application's
  # supervisors and need the shared sandbox and a shared Req.Test stub.
  use FullstackWeb.ConnCase, async: false

  alias Fullstack.Accounts.User
  alias Fullstack.Repo
  alias Fullstack.Channels.{Identity, InboundMessage, Twilio}
  alias Fullstack.Channels.WhatsApp.{InboundWorker, TranscriptionWorker}
  alias Fullstack.JidoMarketAgents.{ConversationSupervisor, MessageBufferSupervisor}
  alias Fullstack.JidoMarketAgents.Conversations.Record

  @path "/webhooks/twilio/whatsapp"
  @from "whatsapp:+5215512345678"
  @registry Fullstack.JidoMarketAgents.ConversationRegistry
  @failure_text "Something went wrong on our side. Please send your message again."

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
      Application.delete_env(:fullstack, Fullstack.Channels)
      stop_children_started_since(before)
    end)

    :ok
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

  defp params(body, sid) do
    %{"From" => @from, "To" => "whatsapp:+14155238886", "Body" => body, "MessageSid" => sid}
  end

  defp signed_post(conn, params) do
    signature = Twilio.signature(FullstackWeb.Endpoint.url() <> @path, params, "test_auth_token")

    conn
    |> put_req_header("x-twilio-signature", signature)
    |> post(@path, params)
  end

  defp identity, do: Repo.get_by!(Identity, external_id: @from)

  describe "signature" do
    test "rejects a request with an invalid signature and changes nothing", %{conn: conn} do
      users = Repo.aggregate(User, :count)

      conn =
        conn
        |> put_req_header("x-twilio-signature", "forged")
        |> post(@path, params("hello", "SM1"))

      assert response(conn, 403) == ""
      assert Repo.aggregate(User, :count) == users
      assert Repo.aggregate(Identity, :count) == 0
      assert Repo.aggregate(InboundMessage, :count) == 0
    end

    test "rejects a request without a signature", %{conn: conn} do
      assert conn |> post(@path, params("hello", "SM1")) |> response(403) == ""
      assert Repo.aggregate(InboundMessage, :count) == 0
    end

    test "rejects a request signed for different parameters", %{conn: conn} do
      signature =
        Twilio.signature(
          FullstackWeb.Endpoint.url() <> @path,
          params("hello", "SM1"),
          "test_auth_token"
        )

      conn =
        conn
        |> put_req_header("x-twilio-signature", signature)
        |> post(@path, params("tampered", "SM1"))

      assert response(conn, 403) == ""
    end
  end

  describe "inbound messages" do
    test "a first message creates the sender, starts a conversation and gets the agent reply",
         %{conn: conn} do
      conn = signed_post(conn, params("I sell coffee in Puebla", "SM1"))

      assert response(conn, 200) ==
               ~s(<?xml version="1.0" encoding="UTF-8"?><Response></Response>)

      assert response_content_type(conn, :xml)

      identity = identity()
      conversation_id = identity.active_conversation_id

      # The forward is a durable job: nothing runs until the worker does.
      assert_enqueued(
        worker: InboundWorker,
        queue: "whatsapp_inbound",
        args: %{
          "message_sid" => "SM1",
          "identity_id" => identity.id,
          "conversation_id" => conversation_id,
          "text" => "I sell coffee in Puebla"
        }
      )

      assert Registry.lookup(@registry, {:whatsapp_relay, conversation_id}) == []
      assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :whatsapp_inbound)

      assert Repo.get!(User, identity.user_id).email == "wa-5215512345678@whatsapp.invalid"
      assert %Record{user_id: user_id} = Repo.get!(Record, identity.active_conversation_id)
      assert user_id == identity.user_id

      assert [{_, _}] =
               Registry.lookup(@registry, {:whatsapp_relay, identity.active_conversation_id})

      # The agent's answer (here the pipeline's error message) reaches WhatsApp.
      flush_outbound()
      assert_received {:sent, @from, "Stage failed. Please try again."}
    end

    test "a later message continues the active conversation", %{conn: conn} do
      signed_post(conn, params("first", "SM1"))
      first = identity().active_conversation_id

      signed_post(build_conn(), params("second", "SM2"))

      assert identity().active_conversation_id == first
      assert Repo.aggregate(Record, :count) == 1
    end

    test "a repeated MessageSid is acknowledged and not processed again", %{conn: conn} do
      signed_post(conn, params("first", "SM1"))
      active = identity().active_conversation_id

      conn = signed_post(build_conn(), params("/new", "SM1"))

      assert response(conn, 200) =~ "<Response></Response>"
      assert identity().active_conversation_id == active
      assert Repo.aggregate(InboundMessage, :count) == 1
    end

    test "a duplicate webhook produces one job and one forward (S11 case 6)", %{conn: conn} do
      signed_post(conn, params("I sell coffee", "SM1"))
      duplicate = signed_post(build_conn(), params("I sell coffee", "SM1"))

      assert response(duplicate, 200) ==
               ~s(<?xml version="1.0" encoding="UTF-8"?><Response></Response>)

      assert [_one_job] = all_enqueued(worker: InboundWorker)
      assert %{success: 1} = Oban.drain_queue(queue: :whatsapp_inbound)
      flush_outbound()
      assert_received {:sent, @from, "Stage failed. Please try again."}

      assert user_messages(identity().active_conversation_id) == ["I sell coffee"]
    end

    test "a bare /start, /nuevo or /new clears the active conversation and acknowledges it",
         %{conn: conn} do
      signed_post(conn, params("first", "SM1"))

      for {command, sid} <- [{"/start", "SM2"}, {"/nuevo", "SM3"}, {"/NEW", "SM4"}] do
        conn = signed_post(build_conn(), params(command, sid))

        assert response(conn, 200) =~ "<Message>Started a new conversation."
        assert identity().active_conversation_id == nil
      end

      assert [_only_the_first] = all_enqueued(worker: InboundWorker)

      assert Repo.aggregate(Record, :count) == 1
    end

    test "a command with text starts a new conversation with that text", %{conn: conn} do
      signed_post(conn, params("first", "SM1"))
      first = identity().active_conversation_id

      conn = signed_post(build_conn(), params("/nuevo Vendo café en Puebla", "SM2"))

      assert response(conn, 200) =~ "<Response></Response>"
      second = identity().active_conversation_id
      assert second && second != first
      assert Repo.aggregate(Record, :count) == 2
    end

    test "a message without text gets a text-only notice", %{conn: conn} do
      conn = signed_post(conn, params("", "SM1"))

      assert response(conn, 200) =~
               "<Message>For now I can only read text messages and voice notes."

      assert identity().active_conversation_id == nil
      assert Repo.aggregate(InboundMessage, :count) == 1
      refute_enqueued(worker: InboundWorker)
    end

    test "a new sender over the hourly cap is told to retry and nothing is created",
         %{conn: conn} do
      Application.put_env(:fullstack, Fullstack.Channels, max_new_per_hour: 0)
      users = Repo.aggregate(User, :count)

      conn = signed_post(conn, params("hello", "SM1"))

      assert response(conn, 200) =~ "<Message>We are receiving many new conversations"
      assert Repo.aggregate(User, :count) == users
      assert Repo.aggregate(Identity, :count) == 0
      refute_enqueued(worker: InboundWorker)
    end

    test "a signed request without From or MessageSid is rejected", %{conn: conn} do
      conn = signed_post(conn, Map.delete(params("hello", "SM1"), "MessageSid"))

      assert response(conn, 400) == ""
      assert Repo.aggregate(InboundMessage, :count) == 0
    end
  end

  describe "atomic synchronous phase" do
    # DDL is transactional in Postgres, so these triggers disappear with the
    # test's sandbox transaction.
    defp fail_on(table, event, error) do
      name = "fail_#{table}_#{event}"

      Repo.query!("""
      CREATE FUNCTION #{name}() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN #{error}; END $$
      """)

      Repo.query!(
        "CREATE TRIGGER #{name} BEFORE #{event} ON #{table} FOR EACH ROW EXECUTE FUNCTION #{name}()"
      )

      name
    end

    defp heal(table, name), do: Repo.query!("DROP TRIGGER #{name} ON #{table}")

    test "a crash in the synchronous phase leaves nothing behind and the retry is processed",
         %{conn: conn} do
      users = Repo.aggregate(User, :count)
      trigger = fail_on("jido_conversations", "INSERT", "RAISE EXCEPTION 'boom'")

      assert_error_sent 500, fn -> signed_post(conn, params("I sell coffee", "SM1")) end

      assert Repo.aggregate(InboundMessage, :count) == 0
      assert Repo.aggregate(Identity, :count) == 0
      assert Repo.aggregate(User, :count) == users
      assert Repo.aggregate(Record, :count) == 0
      refute_enqueued(worker: InboundWorker)

      heal("jido_conversations", trigger)
      retry = signed_post(build_conn(), params("I sell coffee", "SM1"))

      assert response(retry, 200) =~ "<Response></Response>"
      assert Repo.aggregate(InboundMessage, :count) == 1
      assert [_job] = all_enqueued(worker: InboundWorker)
    end

    test "an error tuple in the synchronous phase rolls back and replies with the failure text",
         %{conn: conn} do
      users = Repo.aggregate(User, :count)

      trigger =
        fail_on(
          "channel_identities",
          "UPDATE",
          "RAISE foreign_key_violation USING CONSTRAINT = 'channel_identities_active_conversation_id_fkey'"
        )

      conn = signed_post(conn, params("I sell coffee", "SM1"))

      assert response(conn, 200) =~ "<Message>#{@failure_text}</Message>"
      assert Repo.aggregate(InboundMessage, :count) == 0
      assert Repo.aggregate(Identity, :count) == 0
      assert Repo.aggregate(User, :count) == users
      assert Repo.aggregate(Record, :count) == 0
      refute_enqueued(worker: InboundWorker)

      heal("channel_identities", trigger)
      retry = signed_post(build_conn(), params("I sell coffee", "SM1"))

      assert response(retry, 200) =~ "<Response></Response>"
      assert [_job] = all_enqueued(worker: InboundWorker)
    end
  end

  describe "media" do
    @media_url "https://api.twilio.com/2010-04-01/Accounts/AC1/Messages/MM1/Media/ME1"

    defp media_params(sid, type, extra \\ %{}) do
      ""
      |> params(sid)
      |> Map.merge(%{"NumMedia" => "1", "MediaUrl0" => @media_url, "MediaContentType0" => type})
      |> Map.merge(extra)
    end

    test "a signed voice note is acknowledged and queued for transcription", %{conn: conn} do
      conn = signed_post(conn, media_params("SMv1", "audio/ogg"))

      assert response(conn, 200) =~ "<Response></Response>"
      identity = identity()

      assert [%{args: args}] = all_enqueued(worker: TranscriptionWorker)

      assert args == %{
               "message_sid" => "SMv1",
               "identity_id" => identity.id,
               "conversation_id" => identity.active_conversation_id,
               "media_url" => @media_url,
               "content_type" => "audio/ogg"
             }

      assert Repo.aggregate(InboundMessage, :count) == 1
      refute_enqueued(worker: InboundWorker)
    end

    test "a duplicate delivery of the voice note is acknowledged without a second job",
         %{conn: conn} do
      signed_post(conn, media_params("SMv1", "audio/ogg"))
      conn = signed_post(build_conn(), media_params("SMv1", "audio/ogg"))

      assert response(conn, 200) =~ "<Response></Response>"
      assert [_one] = all_enqueued(worker: TranscriptionWorker)
      assert Repo.aggregate(InboundMessage, :count) == 1
    end

    test "an unsigned voice note changes nothing", %{conn: conn} do
      conn = post(conn, @path, media_params("SMv1", "audio/ogg"))

      assert response(conn, 403) == ""
      assert Repo.aggregate(InboundMessage, :count) == 0
      refute_enqueued(worker: TranscriptionWorker)
    end

    test "media that is not audio gets an immediate reply and nothing is queued", %{conn: conn} do
      conn = signed_post(conn, media_params("SMi1", "image/jpeg"))

      assert response(conn, 200) =~
               "<Message>For now I can only read text messages and voice notes."

      refute_enqueued(worker: TranscriptionWorker)
      refute_enqueued(worker: InboundWorker)
    end

    test "a message that says it has no media is not treated as a voice note", %{conn: conn} do
      conn = signed_post(conn, media_params("SMn1", "audio/ogg", %{"NumMedia" => "0"}))

      assert response(conn, 200) =~ "<Message>For now I can only read text messages"
      refute_enqueued(worker: TranscriptionWorker)
    end

    test "a text message is queued as text, as before", %{conn: conn} do
      conn = signed_post(conn, params("I sell coffee", "SMt1"))

      assert response(conn, 200) =~ "<Response></Response>"
      assert [%{args: %{"text" => "I sell coffee"}}] = all_enqueued(worker: InboundWorker)
      refute_enqueued(worker: TranscriptionWorker)
    end
  end

  describe "request logging" do
    import ExUnit.CaptureLog

    # Phoenix logs request parameters at :debug; the suite runs at :warning.
    setup do
      level = Logger.level()
      Logger.configure(level: :debug)
      on_exit(fn -> Logger.configure(level: level) end)
    end

    test "the webhook's PII parameters are filtered in Phoenix's request log", %{conn: conn} do
      params =
        "I sell artisan coffee in Puebla"
        |> params("SMlog1")
        |> Map.merge(%{
          "WaId" => "5215512345678",
          "ProfileName" => "Maria Lopez Hernandez",
          "NumMedia" => "1",
          "MediaUrl0" => "https://api.twilio.com/2010-04-01/Accounts/AC1/Messages/MM1/Media/ME1",
          "MediaContentType0" => "audio/ogg"
        })

      log = capture_log([level: :debug], fn -> signed_post(conn, params) end)
      parameters = parameters_line(log)

      for key <- ~w(Body From To WaId ProfileName MediaUrl0) do
        assert parameters =~ ~s("#{key}" => "[FILTERED]")
      end

      refute parameters =~ "artisan coffee"
      refute parameters =~ "5215512345678"
      refute parameters =~ "14155238886"
      refute parameters =~ "Maria Lopez"
      refute parameters =~ "api.twilio.com/2010"
      # Non-sensitive ids stay readable for tracing.
      assert parameters =~ ~s("MessageSid" => "SMlog1")
    end

    test "the WhatsApp login token path parameter is filtered", %{conn: conn} do
      log = capture_log([level: :debug], fn -> get(conn, "/whatsapp/login/TOKEN-ABC-123") end)

      assert parameters_line(log) =~ ~s("token" => "[FILTERED]")
      refute parameters_line(log) =~ "TOKEN-ABC-123"
    end

    test "passwords stay filtered", %{conn: conn} do
      params = %{"user" => %{"email" => "a@example.com", "password" => "hunter2-secret"}}
      log = capture_log([level: :debug], fn -> post(conn, ~p"/users/log_in", params) end)

      assert parameters_line(log) =~ ~s("password" => "[FILTERED]")
      refute parameters_line(log) =~ "hunter2-secret"
    end

    # Phoenix's "Parameters:" line, the one `filter_parameters` governs. The
    # rest of a :debug log (Ecto query bindings, the endpoint's request
    # path) is outside that setting.
    defp parameters_line(log) do
      log |> String.split("\n") |> Enum.find("", &String.contains?(&1, "Parameters:"))
    end
  end

  # The relay queues the reply in the ledger asynchronously; wait for its
  # flush job, then run the outbound queue like Oban would.
  defp flush_outbound(tries \\ 40) do
    if all_enqueued(worker: Fullstack.Channels.WhatsApp.OutboundWorker) == [] and tries > 0 do
      Process.sleep(50)
      flush_outbound(tries - 1)
    else
      assert %{success: 1} = Oban.drain_queue(queue: :whatsapp_outbound)
    end
  end

  defp user_messages(conversation_id) do
    for message <- Fullstack.JidoMarketAgents.Conversations.list_messages(conversation_id),
        to_string(message.role) == "user",
        do: message.content
  end
end
