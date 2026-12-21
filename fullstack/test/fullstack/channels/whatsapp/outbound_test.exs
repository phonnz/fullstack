defmodule Fullstack.Channels.WhatsApp.OutboundTest do
  # Not async: enqueue_pending/2 takes a per-conversation advisory lock.
  use Fullstack.DataCase, async: false

  alias Fullstack.Channels
  alias Fullstack.Channels.OutboundMessage
  alias Fullstack.Channels.WhatsApp.{Outbound, OutboundWorker}
  alias Fullstack.JidoMarketAgents.Conversations
  alias Fullstack.JidoMarketAgents.Conversations.Message

  @from "whatsapp:+5215512345678"

  setup do
    {:ok, identity} = Channels.resolve_identity("whatsapp", @from)
    {:ok, record} = Conversations.create(identity.user_id)
    {:ok, identity} = Channels.set_active_conversation(identity, record.id)
    %{identity: identity, conversation_id: record.id}
  end

  defp append(conversation_id, role, content, metadata \\ %{}) do
    {:ok, message} =
      Conversations.append_message(conversation_id, %{
        role: role,
        content: content,
        metadata: metadata
      })

    message
  end

  defp rows(identity_id) do
    Repo.all(from o in OutboundMessage, where: o.identity_id == ^identity_id, order_by: o.seq)
  end

  test "enqueues one pending row per assistant message, in order, and a flush job",
       %{identity: identity, conversation_id: id} do
    append(id, "user", "I sell coffee")
    first = append(id, "assistant", "Which country?")
    second = append(id, "assistant", "What is your budget?")

    assert {:ok, 2} = Outbound.enqueue_pending(identity.id, id)

    assert [a, b] = rows(identity.id)

    assert {a.source_message_id, a.kind, a.chunk_index, a.status} ==
             {first.id, :text, 0, :pending}

    assert {b.source_message_id, b.kind, b.chunk_index, b.status} == dbl(second)

    assert_enqueued(
      worker: OutboundWorker,
      args: %{"identity_id" => identity.id, "conversation_id" => id}
    )

    assert [%{args: args}] = all_enqueued(worker: OutboundWorker)
    assert args == %{"identity_id" => identity.id, "conversation_id" => id}
  end

  defp dbl(message), do: {message.id, :text, 0, :pending}

  test "a second call for the same messages adds no row and no job",
       %{identity: identity, conversation_id: id} do
    append(id, "assistant", "Hello")

    assert {:ok, 1} = Outbound.enqueue_pending(identity.id, id)
    assert {:ok, 0} = Outbound.enqueue_pending(identity.id, id)

    assert [_one] = rows(identity.id)
    assert [_one_job] = all_enqueued(worker: OutboundWorker)
  end

  test "enqueues only the new replies", %{identity: identity, conversation_id: id} do
    append(id, "assistant", "One")
    assert {:ok, 1} = Outbound.enqueue_pending(identity.id, id)

    two = append(id, "assistant", "Two")
    assert {:ok, 1} = Outbound.enqueue_pending(identity.id, id)

    assert [_, %{source_message_id: source}] = rows(identity.id)
    assert source == two.id
  end

  test "splits long text into ordered chunk rows", %{identity: identity, conversation_id: id} do
    message = append(id, "assistant", String.duplicate("word ", 700))

    assert {:ok, 3} = Outbound.enqueue_pending(identity.id, id)

    assert [{0, :pending}, {1, :pending}, {2, :pending}] =
             identity.id |> rows() |> Enum.map(&{&1.chunk_index, &1.status})

    assert Enum.all?(rows(identity.id), &(&1.source_message_id == message.id))
  end

  test "a stage result becomes a notice row that stores its type, not the content",
       %{identity: identity, conversation_id: id} do
    json = Jason.encode!(%{"summary" => "secret analysis"})
    message = append(id, "assistant", json, %{"type" => "business_analysis"})

    assert {:ok, 1} = Outbound.enqueue_pending(identity.id, id)

    assert [row] = rows(identity.id)
    assert row.kind == :stage_notice
    assert row.notice == "business_analysis"
    assert row.source_message_id == message.id
    refute inspect(row) =~ "secret analysis"
  end

  test "an empty reply is recorded as skipped and enqueues no job",
       %{identity: identity, conversation_id: id} do
    Repo.insert!(%Message{conversation_id: id, role: "assistant", content: ""})

    assert {:ok, 0} = Outbound.enqueue_pending(identity.id, id)

    assert [%{status: :skipped}] = rows(identity.id)
    refute_enqueued(worker: OutboundWorker)
  end

  test "a reply older than the 24 hour window is recorded as expired, not sent",
       %{identity: identity, conversation_id: id} do
    old = append(id, "assistant", "Old")
    stale = NaiveDateTime.add(NaiveDateTime.utc_now(), -25 * 3600, :second)
    Repo.update_all(from(m in Message, where: m.id == ^old.id), set: [inserted_at: stale])

    assert {:ok, 0} = Outbound.enqueue_pending(identity.id, id)

    assert [%{status: :expired}] = rows(identity.id)
    refute_enqueued(worker: OutboundWorker)
  end

  test "history from before the queue is skipped by the migration backfill",
       %{identity: identity, conversation_id: id} do
    old = append(id, "assistant", "Written before the queue")
    append(id, "user", "A user message")

    path =
      Path.expand(
        "../../../../priv/repo/migrations/20261203120000_create_channel_outbound_messages.exs",
        __DIR__
      )

    [{migration, _}] = Code.require_file(path)
    Repo.query!(migration.backfill_sql())

    assert [%{source_message_id: source, status: :skipped}] = rows(identity.id)
    assert source == old.id

    assert {:ok, 0} = Outbound.enqueue_pending(identity.id, id)
    refute_enqueued(worker: OutboundWorker)
  end

  describe "enqueue_notice/3" do
    test "records a notice row by key and enqueues the flush job",
         %{identity: identity, conversation_id: id} do
      assert :ok = Outbound.enqueue_notice(identity.id, id, :rate_limited)

      assert [row] = rows(identity.id)

      assert {row.kind, row.notice, row.status, row.source_message_id} ==
               {:notice, "rate_limited", :pending, nil}

      assert_enqueued(worker: OutboundWorker, args: %{"identity_id" => identity.id})
    end

    test "the same notice can be recorded again (each event is its own delivery)",
         %{identity: identity, conversation_id: id} do
      assert :ok = Outbound.enqueue_notice(identity.id, id, :resend)
      assert :ok = Outbound.enqueue_notice(identity.id, id, :resend)

      assert [_, _] = rows(identity.id)
      assert [_one_job] = all_enqueued(worker: OutboundWorker)
    end
  end

  describe "voice note notices" do
    @voice_keys [:voice_failed, :voice_unsupported, :voice_too_long, :voice_empty]

    test "each key is recorded as a notice row with its own text",
         %{identity: identity, conversation_id: id} do
      for key <- @voice_keys, do: assert(:ok = Outbound.enqueue_notice(identity.id, id, key))

      rows = rows(identity.id)
      assert Enum.map(rows, & &1.notice) == Enum.map(@voice_keys, &Atom.to_string/1)
      assert Enum.all?(rows, &(&1.kind == :notice and &1.status == :pending))

      texts =
        for row <- rows do
          assert {:ok, text} = Outbound.text_for(row, identity)
          text
        end

      assert length(Enum.uniq(texts)) == length(@voice_keys)
      assert Enum.all?(texts, &String.contains?(&1, "text"))
    end

    test "the existing notices keep their text" do
      assert Outbound.notice_text("resend") ==
               "Something went wrong on our side. Please send your message again."

      assert Outbound.notice_text("rate_limited") ==
               "You are sending messages faster than I can process them. " <>
                 "I will answer as soon as possible."

      assert Outbound.notice_text("nope") == nil
    end

    test "an unknown key is refused", %{identity: identity, conversation_id: id} do
      assert_raise FunctionClauseError, fn -> Outbound.enqueue_notice(identity.id, id, :nope) end
      assert rows(identity.id) == []
    end
  end

  describe "chunk/1" do
    test "returns short text whole, trimmed" do
      assert Outbound.chunk("  hello  ") == ["hello"]
    end

    test "cuts at the last whitespace inside 1600 characters" do
      chunks = Outbound.chunk(String.duplicate("word ", 700))
      assert length(chunks) == 3
      assert Enum.all?(chunks, &(String.length(&1) <= 1600))
    end

    test "cuts a window without whitespace at the limit" do
      assert [first, rest] = Outbound.chunk(String.duplicate("a", 1601))
      assert String.length(first) == 1600
      assert rest == "a"
    end
  end
end
