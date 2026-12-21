defmodule Fullstack.Channels.WhatsApp.Outbound do
  @moduledoc """
  The durable outbound side of the WhatsApp channel: what is owed to a
  sender, recorded in the `Fullstack.Channels.OutboundMessage` ledger.

  Nothing here talks to Twilio. `enqueue_pending/2` and `enqueue_notice/3`
  record rows and a flush job in one transaction;
  `Fullstack.Channels.WhatsApp.OutboundWorker` sends the rows.

  ## Which replies are owed

  Intake creates every WhatsApp conversation, so every assistant message of
  such a conversation is a reply for its sender (the web UI mirrors the same
  conversation). `enqueue_pending/2` reads the persisted messages through
  `Conversations.list_messages/1`, which owns their order, and records every
  assistant message that has no ledger row for the recipient yet:

    * plain text: one row per chunk of at most 1600 characters;
    * a stage result (stored as JSON for the web UI): one `stage_notice` row,
      whose text and one-time login link are built when it is sent;
    * an empty message: a `skipped` row, so it is not looked at again;
    * a message older than 24 hours (WhatsApp's free-form window): an
      `expired` row.

  The ledger, not a broadcast, decides what is new, so a reply committed
  while no relay runs is picked up by the next call (the relay's catch-up
  or the sweep) and calling twice records nothing twice.

  Calls for one conversation are serialized by a transaction-scoped advisory
  lock, the same pattern as `Fullstack.Channels.resolve_identity/3`, so two
  callers cannot both record the same message.

  ## System notices

  `enqueue_notice/3` records a `notice` row by key (`:rate_limited`,
  `:resend` and the voice note keys `:voice_failed`, `:voice_unsupported`,
  `:voice_too_long` and `:voice_empty`). The text is built from the key when it is sent, and notices go
  out in the same order and through the same flush as replies.
  """
  import Ecto.Query

  alias Fullstack.Channels.{Identity, OutboundMessage}
  alias Fullstack.Channels.WhatsApp.OutboundWorker
  alias Fullstack.Channels.WhatsApp
  alias Fullstack.JidoMarketAgents.Conversations
  alias Fullstack.JidoMarketAgents.Conversations.Message
  alias Fullstack.Repo

  @max_chunk 1600
  @window_seconds 24 * 3600

  @stage_results %{
    "market_research" => "market research",
    "business_analysis" => "business analysis",
    "systems_strategy" => "systems strategy",
    "tech_strategy" => "technology strategy"
  }

  @rate_limited_text "You are sending messages faster than I can process them. " <>
                       "I will answer as soon as possible."

  @voice_notices %{
    voice_failed:
      "I could not process your voice note. Please send it again, or send your answer as text.",
    voice_unsupported:
      "I could not read that audio format. Please send a voice note recorded in WhatsApp, " <>
        "or send your answer as text.",
    voice_too_long:
      "That voice note is too long for me. Please send a shorter one, or send your answer as text.",
    voice_empty:
      "I could not hear any words in that voice note. Please try again, or send your answer as text."
  }
  @notice_keys [:rate_limited, :resend | Map.keys(@voice_notices)]

  @type notice ::
          :rate_limited
          | :resend
          | :voice_failed
          | :voice_unsupported
          | :voice_too_long
          | :voice_empty

  @doc "The free-form window, in seconds, after which a pending row expires."
  @spec window_seconds() :: pos_integer()
  def window_seconds, do: @window_seconds

  @doc """
  Records every assistant message of `conversation_id` that has no ledger row
  for `identity_id`, and makes sure a flush job exists when anything is
  pending (also when this call added nothing, so a lost job is replaced). Returns the number of rows that are now pending because of this
  call.
  """
  @spec enqueue_pending(Ecto.UUID.t(), Ecto.UUID.t()) ::
          {:ok, non_neg_integer()} | {:error, term()}
  def enqueue_pending(identity_id, conversation_id) do
    transact(conversation_id, fn ->
      rows = new_rows(identity_id, conversation_id)
      {_count, _} = Repo.insert_all(OutboundMessage, rows, on_conflict: :nothing)

      with :ok <- ensure_flush_job_if_pending(identity_id, conversation_id),
           do: count_pending(rows)
    end)
  end

  @doc """
  Records the system notice `key` for `identity_id` and makes sure a flush
  job exists.
  """
  @spec enqueue_notice(Ecto.UUID.t(), Ecto.UUID.t(), notice()) :: :ok | {:error, term()}
  def enqueue_notice(identity_id, conversation_id, key) when key in @notice_keys do
    result =
      transact(conversation_id, fn ->
        row = row(identity_id, conversation_id, %{kind: :notice, notice: Atom.to_string(key)})
        {1, _} = Repo.insert_all(OutboundMessage, [row])
        ensure_flush_job(identity_id, conversation_id)
      end)

    with {:ok, :ok} <- result, do: :ok
  end

  @doc """
  Inserts the flush job of one recipient and conversation unless one is
  already waiting. A job that is executing does not count: it may already
  have read its last row, so a new one is queued behind it.
  """
  @spec ensure_flush_job(Ecto.UUID.t(), Ecto.UUID.t()) :: :ok | {:error, term()}
  def ensure_flush_job(identity_id, conversation_id) do
    case Oban.insert(OutboundWorker.build(identity_id, conversation_id)) do
      {:ok, _job} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @sweep_limit 500
  @live_states ~w(available scheduled executing retryable)

  @doc """
  Marks pending rows older than the 24 hour free-form window as `expired`,
  so they are never retried. Returns the number of rows expired.
  """
  @spec expire_stale() :: non_neg_integer()
  def expire_stale do
    cutoff = NaiveDateTime.add(NaiveDateTime.utc_now(), -@window_seconds, :second)

    {count, _} =
      Repo.update_all(
        from(o in OutboundMessage, where: o.status == :pending and o.inserted_at < ^cutoff),
        set: [status: :expired, updated_at: NaiveDateTime.utc_now(:second)]
      )

    count
  end

  @doc """
  The `{identity_id, conversation_id}` pairs that need `enqueue_pending/2`:
  WhatsApp identities whose active conversation has an assistant message
  from the last 24 hours with no ledger row, and recipients with pending rows
  and no live flush job. Both are single queries (an anti-join on the ledger's
  unique index, and the partial index of pending rows), so no message list is
  loaded for a sender that has nothing to do.
  """
  @spec sweep_candidates() :: [{Ecto.UUID.t(), Ecto.UUID.t()}]
  def sweep_candidates do
    Enum.uniq(unrecorded_replies() ++ stranded_rows())
  end

  defp unrecorded_replies do
    cutoff = NaiveDateTime.add(NaiveDateTime.utc_now(), -@window_seconds, :second)

    Repo.all(
      from i in Identity,
        join: m in Message,
        on: m.conversation_id == i.active_conversation_id,
        left_join: o in OutboundMessage,
        on: o.identity_id == i.id and o.source_message_id == m.id,
        where: i.channel == "whatsapp" and m.role == "assistant" and m.inserted_at > ^cutoff,
        where: is_nil(o.id),
        distinct: true,
        select: {i.id, i.active_conversation_id},
        limit: @sweep_limit
    )
  end

  defp stranded_rows do
    worker = Oban.Worker.to_string(OutboundWorker)

    live_job =
      from j in Oban.Job,
        where: j.worker == ^worker and j.state in @live_states,
        where:
          fragment("?->>'identity_id'", j.args) == type(parent_as(:row).identity_id, :string),
        where:
          fragment("?->>'conversation_id'", j.args) ==
            type(parent_as(:row).conversation_id, :string)

    Repo.all(
      from o in OutboundMessage,
        as: :row,
        where: o.status == :pending and not exists(live_job),
        distinct: true,
        select: {o.identity_id, o.conversation_id},
        limit: @sweep_limit
    )
  end

  @doc "The oldest pending row of one recipient and conversation, or `nil`."
  @spec next_pending(Ecto.UUID.t(), Ecto.UUID.t()) :: OutboundMessage.t() | nil
  def next_pending(identity_id, conversation_id) do
    Repo.one(
      from o in OutboundMessage,
        where: o.identity_id == ^identity_id and o.conversation_id == ^conversation_id,
        where: o.status == :pending,
        order_by: [asc: o.seq],
        limit: 1
    )
  end

  @doc """
  Moves a pending row to `status` (`:sent`, `:failed` or `:skipped`) with the
  given `:provider_message_id` or `:error` label. A row that is no longer
  pending is left alone.
  """
  @spec mark(OutboundMessage.t(), :sent | :failed | :skipped, keyword()) :: :ok
  def mark(%OutboundMessage{id: id}, status, attrs \\ []) do
    sent_at = if status == :sent, do: DateTime.utc_now(:second)
    changes = [status: status, sent_at: sent_at, updated_at: NaiveDateTime.utc_now(:second)]

    Repo.update_all(
      from(o in OutboundMessage, where: o.id == ^id and o.status == :pending),
      set: Keyword.merge(changes, attrs)
    )

    :ok
  end

  @doc """
  Builds the text of a row at send time. A stage notice carries a fresh
  one-time login link for the recipient's user, which is why no link is ever
  stored. `:skip` means there is nothing to send, and `{:error, label}` that
  the row can never be built.
  """
  @spec text_for(OutboundMessage.t(), Fullstack.Channels.Identity.t()) ::
          {:ok, String.t()} | :skip | {:error, atom()}
  def text_for(%OutboundMessage{kind: :text} = row, _identity) do
    with %Message{content: content} <- Repo.get(Message, row.source_message_id),
         chunk when chunk not in [nil, ""] <-
           content |> text() |> chunk() |> Enum.at(row.chunk_index) do
      {:ok, chunk}
    else
      _missing -> :skip
    end
  end

  def text_for(%OutboundMessage{kind: :stage_notice} = row, identity) do
    url = WhatsApp.login_url_fun(identity.user_id).(row.conversation_id)

    case stage_notice_text(row.notice, url) do
      nil -> {:error, :unknown_notice}
      text -> {:ok, text}
    end
  end

  def text_for(%OutboundMessage{kind: :notice, notice: key}, _identity) do
    case notice_text(key) do
      nil -> {:error, :unknown_notice}
      text -> {:ok, text}
    end
  end

  defp ensure_flush_job_if_pending(identity_id, conversation_id) do
    pending? =
      Repo.exists?(
        from o in OutboundMessage,
          where: o.identity_id == ^identity_id and o.conversation_id == ^conversation_id,
          where: o.status == :pending
      )

    if pending?, do: ensure_flush_job(identity_id, conversation_id), else: :ok
  end

  defp transact(conversation_id, fun) do
    Repo.transaction(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
        "channel_outbound:#{conversation_id}"
      ])

      case fun.() do
        {:error, reason} -> Repo.rollback(reason)
        result -> result
      end
    end)
  end

  defp count_pending(rows), do: Enum.count(rows, &(&1.status == :pending))

  defp new_rows(identity_id, conversation_id) do
    known =
      Repo.all(
        from o in OutboundMessage,
          where: o.identity_id == ^identity_id and o.conversation_id == ^conversation_id,
          where: not is_nil(o.source_message_id),
          select: o.source_message_id
      )
      |> MapSet.new()

    cutoff = NaiveDateTime.add(NaiveDateTime.utc_now(), -@window_seconds, :second)

    conversation_id
    |> Conversations.list_messages()
    |> Enum.filter(&(&1.role == "assistant" and not MapSet.member?(known, &1.id)))
    |> Enum.flat_map(&message_rows(&1, identity_id, conversation_id, cutoff))
  end

  defp message_rows(message, identity_id, conversation_id, cutoff) do
    base = %{source_message_id: message.id}

    cond do
      NaiveDateTime.compare(message.inserted_at, cutoff) == :lt ->
        [row(identity_id, conversation_id, Map.merge(base, %{kind: :text, status: :expired}))]

      type = stage_type(message) ->
        [row(identity_id, conversation_id, Map.merge(base, %{kind: :stage_notice, notice: type}))]

      true ->
        case chunk(text(message.content)) do
          [""] ->
            [row(identity_id, conversation_id, Map.merge(base, %{kind: :text, status: :skipped}))]

          chunks ->
            for {_chunk, index} <- Enum.with_index(chunks) do
              row(
                identity_id,
                conversation_id,
                Map.merge(base, %{kind: :text, chunk_index: index})
              )
            end
        end
    end
  end

  defp row(identity_id, conversation_id, attrs) do
    now = NaiveDateTime.utc_now(:second)

    Map.merge(
      %{
        id: Ecto.UUID.generate(),
        identity_id: identity_id,
        conversation_id: conversation_id,
        source_message_id: nil,
        kind: :text,
        chunk_index: 0,
        notice: nil,
        status: :pending,
        inserted_at: now,
        updated_at: now
      },
      attrs
    )
  end

  defp stage_type(message) do
    type = message.metadata |> field(:type) |> to_string_or_nil()
    if Map.has_key?(@stage_results, type), do: type
  end

  defp field(map, key) when is_map(map), do: Map.get(map, key, Map.get(map, to_string(key)))
  defp field(_other, _key), do: nil

  defp to_string_or_nil(nil), do: nil
  defp to_string_or_nil(value), do: to_string(value)

  defp text(content) when is_binary(content), do: content
  defp text(_content), do: ""

  @doc """
  The text of the stage notice for result `type` (a key of the stage results,
  for example `"business_analysis"`); `url` is the one-time login link, or
  `nil` when none could be built.
  """
  @spec stage_notice_text(String.t(), String.t() | nil) :: String.t() | nil
  def stage_notice_text(type, url) do
    case Map.fetch(@stage_results, type) do
      {:ok, label} -> stage_notice(label, url)
      :error -> nil
    end
  end

  defp stage_notice(label, url) when is_binary(url),
    do: "Your #{label} is ready. Open it here (single-use link, valid 15 minutes): #{url}"

  defp stage_notice(label, nil),
    do: "Your #{label} is ready. Sign in on the web to see it."

  @doc "The text of a system notice, or `nil` for an unknown key."
  @spec notice_text(String.t()) :: String.t() | nil
  def notice_text("rate_limited"), do: @rate_limited_text
  def notice_text("resend"), do: WhatsApp.failure_text()

  for {key, text} <- @voice_notices do
    def notice_text(unquote(Atom.to_string(key))), do: unquote(text)
  end

  def notice_text(_key), do: nil

  @doc """
  Splits `text` into chunks of at most #{@max_chunk} characters (Twilio's
  WhatsApp limit), at the last whitespace inside each window so words stay
  whole; a window without whitespace is cut at the limit.
  """
  @spec chunk(String.t()) :: [String.t()]
  def chunk(text) do
    text = String.trim(text)

    if String.length(text) <= @max_chunk do
      [text]
    else
      head = String.slice(text, 0, @max_chunk)

      cut =
        case :binary.matches(head, [" ", "\n", "\t"]) do
          [] -> byte_size(head)
          matches -> matches |> List.last() |> elem(0)
        end

      cut = if cut == 0, do: byte_size(head), else: cut
      <<first::binary-size(cut), rest::binary>> = text
      [String.trim(first) | chunk(rest)]
    end
  end
end
