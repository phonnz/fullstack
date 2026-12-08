defmodule Fullstack.Channels.WhatsApp.TranscriptionWorkerTest do
  # Not async: the relay, the conversation and the message buffer run under
  # the application's supervisors and need the shared sandbox and shared
  # Req.Test stubs.
  use Fullstack.DataCase, async: false

  import Ecto.Query
  import ExUnit.CaptureLog

  alias Fullstack.AudioFixtures
  alias Fullstack.Channels
  alias Fullstack.Channels.{Identity, InboundMessage, OutboundMessage, Twilio}
  alias Fullstack.Channels.WhatsApp
  alias Fullstack.Channels.WhatsApp.{InboundWorker, OutboundWorker, TranscriptionWorker}
  alias Fullstack.JidoMarketAgents.{ConversationSupervisor, Conversations}
  alias Fullstack.JidoMarketAgents.MessageBufferSupervisor
  alias Fullstack.Transcription.MimoASR

  @from "whatsapp:+5215512345678"
  @media_url "https://api.twilio.com/2010-04-01/Accounts/ACtest/Messages/MM1/Media/ME1"
  @transcript "I sell coffee in Puebla"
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
    audio = AudioFixtures.ogg_opus(1)

    # Twilio: the media download (GET) and the outbound messages (POST).
    Req.Test.stub(Twilio, fn
      %{method: "GET"} = conn ->
        [auth] = Plug.Conn.get_req_header(conn, "authorization")
        send(test_pid, {:media_request, conn.request_path, auth})
        Plug.Conn.send_resp(conn, 200, Process.get(:media, audio))

      conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        params = URI.decode_query(body)
        send(test_pid, {:sent, params["To"], params["Body"]})
        conn |> Plug.Conn.put_status(201) |> Req.Test.json(%{"sid" => "SMout"})
    end)

    stub_asr(%{"choices" => [%{"message" => %{"content" => @transcript}}]})

    tmp = Path.join(System.tmp_dir!(), "voice-worker-#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    transcription = Application.fetch_env!(:fullstack, Fullstack.Transcription)
    put_transcription(tmp_dir: tmp)

    agents = Application.get_env(:fullstack, Fullstack.JidoMarketAgents, [])

    failing =
      Enum.reduce([:validator, :researcher, :analyzer, :systems, :strategy], agents, fn role,
                                                                                        acc ->
        Keyword.put(acc, :"#{role}_backend", {FailingBackend, model: "fail"})
      end)

    Application.put_env(:fullstack, Fullstack.JidoMarketAgents, failing)
    before = running_children()

    on_exit(fn ->
      Application.put_env(:fullstack, Fullstack.Transcription, transcription)
      Application.put_env(:fullstack, Fullstack.JidoMarketAgents, agents)
      Supervisor.restart_child(Fullstack.Supervisor, @buffers)
      stop_children_started_since(before)
      File.rm_rf(tmp)
    end)

    :noreply =
      WhatsApp.receive_message(%{
        from: @from,
        body: "",
        message_sid: "SMv1",
        media: %{url: @media_url, content_type: "audio/ogg; codecs=opus"}
      })

    [job] = all_enqueued(worker: TranscriptionWorker)
    %{args: job.args, tmp: tmp, audio: audio}
  end

  defp stub_asr(response, status \\ 200) do
    test_pid = self()

    Req.Test.stub(MimoASR, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:asr_request, Jason.decode!(raw), conn.req_headers})
      conn |> Plug.Conn.put_status(status) |> Req.Test.json(response)
    end)
  end

  defp put_transcription(overrides) do
    config = Application.fetch_env!(:fullstack, Fullstack.Transcription)
    Application.put_env(:fullstack, Fullstack.Transcription, Keyword.merge(config, overrides))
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

  defp inbound(sid), do: Repo.get_by!(InboundMessage, channel: "whatsapp", external_id: sid)

  defp notices do
    Repo.all(from o in OutboundMessage, where: o.kind == :notice, order_by: o.seq)
    |> Enum.map(& &1.notice)
  end

  defp user_messages(conversation_id) do
    for message <- Conversations.list_messages(conversation_id),
        to_string(message.role) == "user",
        do: message.content
  end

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

  describe "a valid voice note" do
    test "reaches the conversation exactly once, as the text the sender said", %{args: args} do
      assert :ok = perform_job(TranscriptionWorker, args)

      assert [%{args: forward}] = all_enqueued(worker: InboundWorker)

      assert forward == %{
               "message_sid" => "SMv1",
               "identity_id" => args["identity_id"],
               "conversation_id" => args["conversation_id"],
               "text" => @transcript
             }

      assert inbound("SMv1").transcribed_at
      assert inbound("SMv1").forwarded_at == nil

      assert :ok = perform_job(InboundWorker, forward)
      flush_outbound()
      assert_received {:sent, @from, "Stage failed. Please try again."}
      assert user_messages(args["conversation_id"]) == [@transcript]
      assert inbound("SMv1").forwarded_at
    end

    test "downloads with the Twilio credentials and sends MiMo the documented request",
         %{args: args} do
      assert :ok = perform_job(TranscriptionWorker, args)

      assert_received {:media_request, "/2010-04-01/Accounts/ACtest/Messages/MM1/Media/ME1", auth}
      assert auth == "Basic " <> Base.encode64("ACtest:test_auth_token")

      assert_received {:asr_request, body, headers}
      assert {"api-key", "test-asr-key"} in headers

      assert %{
               "model" => "mimo-v2.5-asr",
               "asr_options" => %{"language" => "auto"},
               "messages" => [
                 %{
                   "role" => "user",
                   "content" => [%{"type" => "input_audio", "input_audio" => %{"data" => data}}]
                 }
               ]
             } = body

      assert "data:audio/mpeg;base64," <> encoded = data
      mp3 = Base.decode64!(encoded)
      assert byte_size(mp3) > 100 and byte_size(mp3) < 100_000
    end

    test "leaves no temporary file behind", %{args: args, tmp: tmp} do
      assert :ok = perform_job(TranscriptionWorker, args)
      assert File.ls!(tmp) == []
    end

    test "keeps credentials and the audio out of the job args", %{args: args} do
      assert Map.keys(args) |> Enum.sort() ==
               ~w(content_type conversation_id identity_id media_url message_sid)

      refute inspect(args) =~ "test_auth_token"
      refute inspect(args) =~ "test-asr-key"
    end

    test "logs carry no transcript, URL or phone number", %{args: args} do
      log =
        capture_log([level: :debug], fn ->
          assert :ok = perform_job(TranscriptionWorker, args)
        end)

      refute log =~ @transcript
      refute log =~ "api.twilio.com"
      refute log =~ "5215512345678"
    end

    test "multiple speakers arrive as the plain text the provider returned", %{args: args} do
      text = "Speaker 1: I sell coffee\nSpeaker 2: where?"
      stub_asr(%{"choices" => [%{"message" => %{"content" => text}}]})

      assert :ok = perform_job(TranscriptionWorker, args)
      assert [%{args: %{"text" => ^text}}] = all_enqueued(worker: InboundWorker)
    end
  end

  describe "retries" do
    test "a MiMo timeout is retried and the transcript is then enqueued exactly once",
         %{args: args, tmp: tmp} do
      Req.Test.stub(MimoASR, fn conn -> Req.Test.transport_error(conn, :timeout) end)

      assert {:error, :unavailable} = perform_job(TranscriptionWorker, args, attempt: 1)
      refute_enqueued(worker: InboundWorker)
      assert inbound("SMv1").transcribed_at == nil
      assert notices() == []
      assert File.ls!(tmp) == []

      stub_asr(%{"choices" => [%{"message" => %{"content" => @transcript}}]})
      assert :ok = perform_job(TranscriptionWorker, args, attempt: 2)
      assert [_one] = all_enqueued(worker: InboundWorker)
    end

    test "a job that runs again after success does nothing", %{args: args} do
      assert :ok = perform_job(TranscriptionWorker, args)
      assert_received {:asr_request, _, _}
      assert_received {:media_request, _, _}

      assert :ok = perform_job(TranscriptionWorker, args)

      refute_received {:asr_request, _, _}
      refute_received {:media_request, _, _}
      assert [_one] = all_enqueued(worker: InboundWorker)
    end

    test "a run that lost the race to another run does not enqueue the transcript again",
         %{args: args} do
      # Another run finishes while this one waits for MiMo.
      Req.Test.stub(MimoASR, fn conn ->
        {:ok, :marked} = Channels.mark_inbound_transcribed("whatsapp", "SMv1")
        Req.Test.json(conn, %{"choices" => [%{"message" => %{"content" => @transcript}}]})
      end)

      assert :ok = perform_job(TranscriptionWorker, args)

      refute_enqueued(worker: InboundWorker)
    end

    test "a failed forward is retried by the inbound job and the text arrives once",
         %{args: args} do
      assert :ok = perform_job(TranscriptionWorker, args)
      [%{args: forward}] = all_enqueued(worker: InboundWorker)

      Supervisor.terminate_child(Fullstack.Supervisor, @buffers)
      assert {:error, :exit} = perform_job(InboundWorker, forward)
      assert user_messages(args["conversation_id"]) == []

      {:ok, _} = Supervisor.restart_child(Fullstack.Supervisor, @buffers)
      assert :ok = perform_job(InboundWorker, forward)
      flush_outbound()
      assert user_messages(args["conversation_id"]) == [@transcript]
    end

    test "Twilio and MiMo rate limits snooze without a notice", %{args: args} do
      stub_asr(%{}, 429)
      assert {:snooze, 30} = perform_job(TranscriptionWorker, args)

      Req.Test.stub(Twilio, fn conn -> Plug.Conn.send_resp(conn, 429, "") end)
      assert {:snooze, 30} = perform_job(TranscriptionWorker, args)

      assert notices() == []
      refute_enqueued(worker: InboundWorker)
    end

    test "a server error from Twilio is retried", %{args: args} do
      Req.Test.stub(Twilio, fn conn -> Plug.Conn.send_resp(conn, 503, "") end)
      assert {:error, :unavailable} = perform_job(TranscriptionWorker, args)
      assert notices() == []
    end

    test "the last failed attempt tells the sender, once", %{args: args} do
      Req.Test.stub(MimoASR, fn conn -> Req.Test.transport_error(conn, :timeout) end)

      assert {:error, :unavailable} =
               perform_job(TranscriptionWorker, args, attempt: 5, max_attempts: 5)

      assert notices() == ["voice_failed"]
      assert_enqueued(worker: OutboundWorker)
    end
  end

  describe "permanent failures" do
    test "an unsupported audio format is cancelled with a notice and never reaches MiMo",
         %{args: args, tmp: tmp} do
      args = %{args | "content_type" => "audio/midi"}

      assert {:cancel, :unsupported_format} = perform_job(TranscriptionWorker, args)

      assert notices() == ["voice_unsupported"]
      refute_received {:asr_request, _, _}
      refute_enqueued(worker: InboundWorker)
      assert File.ls!(tmp) == []
    end

    test "corrupted audio is cancelled with a notice and never reaches MiMo",
         %{args: args, tmp: tmp} do
      Process.put(:media, "these bytes are not audio")

      assert {:cancel, :corrupted} = perform_job(TranscriptionWorker, args)

      assert notices() == ["voice_failed"]
      refute_received {:asr_request, _, _}
      assert File.ls!(tmp) == []
    end

    test "an empty transcription is cancelled with a notice and nothing is forwarded",
         %{args: args} do
      stub_asr(%{"choices" => [%{"message" => %{"content" => "  \n"}}]})

      assert {:cancel, :empty_transcript} = perform_job(TranscriptionWorker, args)

      assert notices() == ["voice_empty"]
      refute_enqueued(worker: InboundWorker)
      assert inbound("SMv1").transcribed_at == nil
    end

    test "a recording over the duration limit is cancelled with a notice", %{args: args, tmp: tmp} do
      put_transcription(max_duration_seconds: 0.5)

      assert {:cancel, :too_long} = perform_job(TranscriptionWorker, args)

      assert notices() == ["voice_too_long"]
      refute_received {:asr_request, _, _}
      assert File.ls!(tmp) == []
    end

    test "a download over the size limit is cancelled with a notice", %{args: args} do
      put_transcription(max_media_bytes: 100)

      assert {:cancel, :too_large} = perform_job(TranscriptionWorker, args)
      assert notices() == ["voice_too_long"]
    end

    test "a transcript over the length limit is cancelled with a notice", %{args: args} do
      put_transcription(max_transcript_chars: 5)

      assert {:cancel, :transcript_too_long} = perform_job(TranscriptionWorker, args)
      assert notices() == ["voice_too_long"]
      refute_enqueued(worker: InboundWorker)
    end

    test "a media URL that is not Twilio's is never requested", %{args: args} do
      args = %{args | "media_url" => "https://evil.example.com/a.ogg"}

      assert {:cancel, :media_url_rejected} = perform_job(TranscriptionWorker, args)

      refute_received {:media_request, _, _}
      assert notices() == ["voice_failed"]
    end

    test "media Twilio no longer has is cancelled with a notice", %{args: args} do
      Req.Test.stub(Twilio, fn conn -> Plug.Conn.send_resp(conn, 404, "") end)

      assert {:cancel, :rejected} = perform_job(TranscriptionWorker, args)
      assert notices() == ["voice_failed"]
    end

    test "an unusable MiMo response is cancelled with a notice", %{args: args} do
      stub_asr(%{"unexpected" => true})

      assert {:cancel, :invalid_response} = perform_job(TranscriptionWorker, args)
      assert notices() == ["voice_failed"]
    end

    test "a message that is gone is cancelled without a notice", %{args: args} do
      Repo.delete_all(InboundMessage)

      assert {:cancel, :inbound_message_not_found} = perform_job(TranscriptionWorker, args)
      assert notices() == []
    end

    test "the notice reaches the sender through the outbound queue", %{args: args} do
      assert {:cancel, :unsupported_format} =
               perform_job(TranscriptionWorker, %{args | "content_type" => "audio/midi"})

      flush_outbound()
      assert_received {:sent, @from, text}
      assert text =~ "audio format"
    end

    test "cancellation logs carry no transcript, URL or phone number", %{args: args} do
      log =
        capture_log(fn ->
          perform_job(TranscriptionWorker, %{args | "content_type" => "audio/midi"})
        end)

      assert log =~ "SMv1"
      refute log =~ "api.twilio.com"
      refute log =~ "5215512345678"
    end
  end

  describe "an unexpected exception" do
    test "is retried and logged by module with arity-only frames", %{args: args} do
      put_transcription(tmp_dir: "/proc/voice-notes-cannot-be-created-here")

      log =
        capture_log(fn ->
          assert {:error, :raised} = perform_job(TranscriptionWorker, args)
        end)

      assert log =~ "raised File.Error"
      assert log =~ "SMv1"
      refute log =~ "api.twilio.com"
      refute log =~ "5215512345678"
      refute log =~ "OggS"
      refute log =~ "Media/ME1"
    end
  end

  describe "intake still works for text" do
    test "a text message enqueues the inbound job and no transcription job" do
      assert :noreply =
               WhatsApp.receive_message(%{from: @from, body: "hello", message_sid: "SMt1"})

      assert [%{args: %{"text" => "hello"}}] = all_enqueued(worker: InboundWorker)
      assert Repo.aggregate(Identity, :count) == 1
    end
  end
end
