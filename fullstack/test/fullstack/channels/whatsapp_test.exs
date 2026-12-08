defmodule Fullstack.Channels.WhatsAppTest do
  use Fullstack.DataCase, async: true

  alias Fullstack.Channels.WhatsApp
  alias Fullstack.Channels.{Identity, InboundMessage}
  alias Fullstack.Channels.WhatsApp.{InboundWorker, TranscriptionWorker}
  alias Fullstack.JidoMarketAgents.Conversations.Record

  @from "whatsapp:+5215512345678"

  describe "receive_message/1" do
    test "a new message commits its identity, conversation and one job together" do
      assert :noreply =
               WhatsApp.receive_message(%{from: @from, body: "hello", message_sid: "SM1"})

      assert [%{args: %{"message_sid" => "SM1", "text" => "hello"}}] =
               all_enqueued(worker: InboundWorker)
    end

    test "a duplicate message id is a no-op" do
      inbound = %{from: @from, body: "hello", message_sid: "SM1"}
      assert :noreply = WhatsApp.receive_message(inbound)
      assert :noreply = WhatsApp.receive_message(%{inbound | body: "changed"})

      assert [%{args: %{"text" => "hello"}}] = all_enqueued(worker: InboundWorker)
    end
  end

  describe "receive_message/1 with media" do
    @media_url "https://api.twilio.com/2010-04-01/Accounts/AC1/Messages/MM1/Media/ME1"
    @voice %{url: @media_url, content_type: "audio/ogg; codecs=opus"}
    @text_only "For now I can only read text messages and voice notes. " <>
                 "Please send your answer as text or as a voice note."

    defp voice_note(sid, media \\ @voice),
      do: %{from: @from, body: "", message_sid: sid, media: media}

    test "a voice note records the message and enqueues a transcription job in one transaction" do
      assert :noreply = WhatsApp.receive_message(voice_note("SMv1"))

      identity = Repo.get_by!(Identity, external_id: @from)
      assert identity.active_conversation_id

      assert [job] = all_enqueued(worker: TranscriptionWorker)

      assert job.args == %{
               "message_sid" => "SMv1",
               "identity_id" => identity.id,
               "conversation_id" => identity.active_conversation_id,
               "media_url" => @media_url,
               "content_type" => "audio/ogg; codecs=opus"
             }

      assert %InboundMessage{forwarded_at: nil, transcribed_at: nil} =
               Repo.get_by!(InboundMessage, external_id: "SMv1")

      refute_enqueued(worker: InboundWorker)
    end

    test "a duplicate voice note is a no-op" do
      assert :noreply = WhatsApp.receive_message(voice_note("SMv1"))
      assert :noreply = WhatsApp.receive_message(voice_note("SMv1"))

      assert [_one] = all_enqueued(worker: TranscriptionWorker)
      assert Repo.aggregate(InboundMessage, :count) == 1
    end

    test "a voice note reuses the active conversation of the sender" do
      assert :noreply = WhatsApp.receive_message(%{from: @from, body: "hi", message_sid: "SM1"})
      assert :noreply = WhatsApp.receive_message(voice_note("SMv1"))

      assert Repo.aggregate(Record, :count) == 1
      assert [%{args: %{"conversation_id" => id}}] = all_enqueued(worker: TranscriptionWorker)
      assert id == Repo.get_by!(Identity, external_id: @from).active_conversation_id
    end

    test "media that is not audio gets the immediate text-only reply and nothing is queued" do
      image = %{url: @media_url, content_type: "image/jpeg"}

      assert {:reply, @text_only} = WhatsApp.receive_message(voice_note("SMi1", image))

      assert Repo.aggregate(InboundMessage, :count) == 1
      refute_enqueued(worker: TranscriptionWorker)
      refute_enqueued(worker: InboundWorker)
    end

    test "a message with neither text nor media gets the same reply" do
      assert {:reply, @text_only} =
               WhatsApp.receive_message(%{from: @from, body: "", message_sid: "SMe", media: nil})
    end

    test "text that comes with media is forwarded as text, as before" do
      inbound = %{voice_note("SMc1") | body: "I sell coffee"}

      assert :noreply = WhatsApp.receive_message(inbound)

      assert [%{args: %{"text" => "I sell coffee"}}] = all_enqueued(worker: InboundWorker)
      refute_enqueued(worker: TranscriptionWorker)
    end

    test "a failing job insert rolls back the voice note completely" do
      bad = %{@voice | url: @media_url <> <<0>>}

      assert_raise Postgrex.Error, fn -> WhatsApp.receive_message(voice_note("SMv2", bad)) end

      assert Repo.aggregate(InboundMessage, :count) == 0
      assert Repo.aggregate(Identity, :count) == 0
      assert Repo.aggregate(Record, :count) == 0
      refute_enqueued(worker: TranscriptionWorker)

      assert :noreply = WhatsApp.receive_message(voice_note("SMv2"))
      assert [_job] = all_enqueued(worker: TranscriptionWorker)
    end
  end

  test "a failing job insert rolls back the inbound row, identity and conversation" do
    # jsonb rejects a NUL byte, so inserting the job raises.
    inbound = %{from: @from, body: "a\u0000b", message_sid: "SMNUL"}

    assert_raise Postgrex.Error, fn -> WhatsApp.receive_message(inbound) end

    assert Repo.aggregate(Fullstack.Channels.InboundMessage, :count) == 0
    assert Repo.aggregate(Fullstack.Channels.Identity, :count) == 0
    assert Repo.aggregate(Fullstack.JidoMarketAgents.Conversations.Record, :count) == 0
    refute_enqueued(worker: InboundWorker)

    # The same MessageSid is processed as new once the text is valid.
    assert :noreply = WhatsApp.receive_message(%{inbound | body: "ab"})
    assert [_job] = all_enqueued(worker: InboundWorker)
  end

  describe "error_label/1" do
    test "keeps atoms and changeset field names, drops everything else" do
      changeset =
        {%{}, %{email: :string}}
        |> Ecto.Changeset.change(email: "secret@example.com")
        |> Ecto.Changeset.add_error(:email, "is invalid")

      assert WhatsApp.error_label(changeset) == {:invalid, [:email]}
      assert WhatsApp.error_label(:not_found) == :not_found

      assert WhatsApp.error_label({:conversation_start_failed, {:noproc, "secret text"}}) ==
               :conversation_start_failed

      assert WhatsApp.error_label("secret text") == :error
    end
  end
end
