defmodule Fullstack.Channels.WhatsAppTest do
  use Fullstack.DataCase, async: true

  alias Fullstack.Channels.WhatsApp
  alias Fullstack.Channels.WhatsApp.InboundWorker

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
