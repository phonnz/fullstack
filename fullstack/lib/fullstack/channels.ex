defmodule Fullstack.Channels do
  @moduledoc """
  External messaging channels (for example WhatsApp through Twilio) that feed
  the same JidoMarketAgents conversations as the web UI.

  This context owns who an external sender is (`Identity`), which
  conversation the sender is currently using, which provider message ids
  were already processed and which of them were already forwarded to their
  conversation. It never writes conversation messages: those go
  through `Fullstack.JidoMarketAgents.Conversations.start_or_resume/3`.
  """
  import Ecto.Query

  alias Fullstack.Accounts
  alias Fullstack.Channels.{Identity, InboundMessage}
  alias Fullstack.Repo

  @new_conversation_commands ~w(/start /nuevo /new)
  @default_max_new_per_hour 50

  @doc """
  Records a provider message id. Returns `:new` the first time the id is seen
  on `channel`, `:duplicate` afterwards.
  """
  @spec record_inbound(String.t(), String.t()) :: :new | :duplicate
  def record_inbound(channel, external_id) do
    {count, _} =
      Repo.insert_all(
        InboundMessage,
        [
          %{
            id: Ecto.UUID.generate(),
            channel: channel,
            external_id: external_id,
            inserted_at: NaiveDateTime.utc_now(:second)
          }
        ],
        on_conflict: :nothing,
        conflict_target: [:channel, :external_id]
      )

    if count == 1, do: :new, else: :duplicate
  end

  @doc """
  Whether the text of the inbound message was already handed to its
  conversation. `{:error, :not_found}` when the message was never recorded.
  """
  @spec inbound_forwarded?(String.t(), String.t()) :: {:ok, boolean()} | {:error, :not_found}
  def inbound_forwarded?(channel, external_id) do
    case Repo.get_by(InboundMessage, channel: channel, external_id: external_id) do
      %InboundMessage{forwarded_at: forwarded_at} -> {:ok, forwarded_at != nil}
      nil -> {:error, :not_found}
    end
  end

  @doc """
  Marks the inbound message as forwarded. Idempotent: the first timestamp is
  kept.
  """
  @spec mark_inbound_forwarded(String.t(), String.t()) :: :ok | {:error, :not_found}
  def mark_inbound_forwarded(channel, external_id) do
    query =
      from m in InboundMessage,
        where: m.channel == ^channel and m.external_id == ^external_id and is_nil(m.forwarded_at)

    case Repo.update_all(query, set: [forwarded_at: DateTime.utc_now(:second)]) do
      {1, _} -> :ok
      {0, _} -> with {:ok, _forwarded?} <- inbound_forwarded?(channel, external_id), do: :ok
    end
  end

  @doc """
  Whether the transcript of the voice note was already enqueued for its
  conversation. `{:error, :not_found}` when the message was never recorded.
  """
  @spec inbound_transcribed?(String.t(), String.t()) :: {:ok, boolean()} | {:error, :not_found}
  def inbound_transcribed?(channel, external_id) do
    case Repo.get_by(InboundMessage, channel: channel, external_id: external_id) do
      %InboundMessage{transcribed_at: transcribed_at} -> {:ok, transcribed_at != nil}
      nil -> {:error, :not_found}
    end
  end

  @doc """
  Marks the voice note as transcribed. Returns `{:ok, :marked}` for the call
  that set the marker and `{:ok, :already}` for every later one, so exactly
  one caller goes on to enqueue the transcript. Call it in the transaction
  that enqueues it.
  """
  @spec mark_inbound_transcribed(String.t(), String.t()) ::
          {:ok, :marked | :already} | {:error, :not_found}
  def mark_inbound_transcribed(channel, external_id) do
    query =
      from m in InboundMessage,
        where:
          m.channel == ^channel and m.external_id == ^external_id and is_nil(m.transcribed_at)

    case Repo.update_all(query, set: [transcribed_at: DateTime.utc_now(:second)]) do
      {1, _} ->
        {:ok, :marked}

      {0, _} ->
        with {:ok, _transcribed?} <- inbound_transcribed?(channel, external_id),
             do: {:ok, :already}
    end
  end

  @doc """
  Returns the identity of `external_id` on `channel`, creating it and its
  user when the sender is unknown.

  The user gets a placeholder email (`wa-<digits>@whatsapp.invalid`, a
  reserved domain that can never receive mail) and a random password nobody
  knows, so the account can only be entered through a one-time login link.

  New senders are capped per hour (`:max_new_per_hour`, read from the
  `Fullstack.Channels` config when not given) because each one gets its own
  rate limit and therefore its own LLM budget. Over the cap it returns
  `{:error, :new_user_cap_reached}` and creates nothing; known senders are
  never refused.
  """
  @spec resolve_identity(String.t(), String.t(), keyword()) ::
          {:ok, Identity.t()} | {:error, :new_user_cap_reached | Ecto.Changeset.t()}
  def resolve_identity(channel, external_id, opts \\ []) do
    with_sender_lock(channel, external_id, fn ->
      case get_identity(channel, external_id) do
        %Identity{} = identity -> {:ok, identity}
        nil -> create_identity(channel, external_id, max_new_per_hour(opts))
      end
    end)
  end

  # Two first messages of the same new sender are serialized on a
  # transaction-scoped advisory lock, so the second one waits for the first
  # to commit and then reads its identity. Recovering from the unique
  # violation instead is impossible inside the caller's transaction, because
  # Postgres aborts it. The lock is released when the (outer) transaction
  # ends.
  defp with_sender_lock(channel, external_id, fun) do
    if Repo.in_transaction?() do
      lock_sender(channel, external_id)
      fun.()
    else
      {:ok, result} =
        Repo.transaction(fn ->
          lock_sender(channel, external_id)
          fun.()
        end)

      result
    end
  end

  defp lock_sender(channel, external_id) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
      "channel_identity:#{channel}:#{external_id}"
    ])
  end

  defp get_identity(channel, external_id) do
    Repo.get_by(Identity, channel: channel, external_id: external_id)
  end

  defp create_identity(channel, external_id, max_new_per_hour) do
    if new_identities_last_hour() >= max_new_per_hour do
      {:error, :new_user_cap_reached}
    else
      insert_identity(channel, external_id)
    end
  end

  defp new_identities_last_hour do
    since = NaiveDateTime.add(NaiveDateTime.utc_now(), -3600, :second)
    Repo.aggregate(from(i in Identity, where: i.inserted_at > ^since), :count)
  end

  defp insert_identity(channel, external_id) do
    Repo.transaction(fn ->
      with {:ok, user} <- Accounts.register_channel_user(channel_user_attrs(channel, external_id)),
           {:ok, identity} <-
             %Identity{}
             |> Identity.create_changeset(%{
               channel: channel,
               external_id: external_id,
               user_id: user.id
             })
             |> Repo.insert() do
        identity
      else
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  defp channel_user_attrs(channel, external_id) do
    digits = String.replace(external_id, ~r/\D/, "")
    prefix = if channel == "whatsapp", do: "wa", else: channel

    %{
      email: "#{prefix}-#{digits}@#{channel}.invalid",
      password: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    }
  end

  defp max_new_per_hour(opts) do
    Keyword.get_lazy(opts, :max_new_per_hour, fn ->
      :fullstack
      |> Application.get_env(__MODULE__, [])
      |> Keyword.get(:max_new_per_hour, @default_max_new_per_hour)
    end)
  end

  @doc "Returns the identity with `id`, or `nil`."
  @spec get_identity_by_id(Ecto.UUID.t()) :: Identity.t() | nil
  def get_identity_by_id(id), do: Repo.get(Identity, id)

  @doc """
  Points `identity` at the conversation it is currently using, or clears the
  pointer with `nil` so the next message starts a new conversation.
  """
  @spec set_active_conversation(Identity.t(), Ecto.UUID.t() | nil) ::
          {:ok, Identity.t()} | {:error, Ecto.Changeset.t()}
  def set_active_conversation(%Identity{} = identity, conversation_id) do
    identity
    |> Identity.active_conversation_changeset(conversation_id)
    |> Repo.update()
  end

  @doc """
  Splits an inbound text into a command and its text.

  `/start`, `/nuevo` and `/new` (any case, as the first word) start a new
  conversation; the rest of the text, possibly empty, is its first message.
  Anything else is a regular message.
  """
  @spec parse_command(String.t()) :: {:new_conversation, String.t()} | {:message, String.t()}
  def parse_command(body) when is_binary(body) do
    trimmed = String.trim(body)

    case String.split(trimmed, ~r/\s+/, parts: 2) do
      [command | rest] ->
        if String.downcase(command) in @new_conversation_commands do
          {:new_conversation, rest |> List.first("") |> String.trim()}
        else
          {:message, trimmed}
        end
    end
  end
end
