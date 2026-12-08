defmodule Fullstack.Channels.WhatsApp do
  @moduledoc """
  Inbound WhatsApp messages into JidoMarketAgents conversations.

  For each new provider message, in one database transaction: record the
  provider message id, resolve (or create) the sender's identity, apply the
  `/start`, `/nuevo` and `/new` commands, make sure the sender has an active
  conversation, and insert a `Fullstack.Channels.WhatsApp.InboundWorker` job
  that forwards the text. The worker starts the conversation's `Relay` (which
  queues the replies for `Fullstack.Channels.WhatsApp.OutboundWorker`) and enqueues the text through
  `Conversations.start_or_resume/3`, the same entry point the web UI uses.

  ## Voice notes

  A message with no text and an `audio/*` attachment (`:media`) follows the
  same transaction, but the job it inserts is a
  `Fullstack.Channels.WhatsApp.TranscriptionWorker`, which downloads and
  transcribes the audio and later enqueues the transcript as an
  `InboundWorker` job. Text always wins: a command or a message with text is
  handled as before even when media comes with it. Media that is not audio,
  with no text, gets the immediate reply.

  Because the dedupe row, the identity, the conversation and the job commit
  together, any error or exception in the synchronous phase leaves nothing
  behind and Twilio's retry of the same `MessageSid` is processed as new. A
  duplicate `MessageSid` returns `:noreply` and has no side effect.

  Returns `{:reply, text}` when the sender should get an immediate system
  reply (sent by the webhook as TwiML): the new-sender cap, the
  text-and-voice-notes-only notice (for messages with neither text nor audio), bare-command acknowledgement, and the failure text when the
  synchronous phase returned an error (its work is rolled back). Returns
  `:noreply` when the answer will come from the agents through the relay.
  Exceptions roll the transaction back and propagate, so the webhook
  answers 500.

  Two first messages of the same new sender are serialized by an advisory
  lock taken in `Fullstack.Channels.resolve_identity/3`: the second waits for
  the first to commit and then finds its identity.
  """
  require Logger

  alias Fullstack.Accounts.User
  alias Fullstack.Channels
  alias Fullstack.Channels.Identity
  alias Fullstack.Channels.WhatsApp.{InboundWorker, TranscriptionWorker}
  alias Fullstack.JidoMarketAgents.Conversations
  alias Fullstack.Repo

  @channel "whatsapp"

  @new_conversation_text "Started a new conversation. Tell me about your business idea."
  @text_only_text "For now I can only read text messages and voice notes. " <>
                    "Please send your answer as text or as a voice note."
  @cap_text "We are receiving many new conversations right now. Please try again in an hour."
  @failure_text "Something went wrong on our side. Please send your message again."

  @type media :: %{url: String.t(), content_type: String.t()}
  @type inbound :: %{
          required(:from) => String.t(),
          required(:body) => String.t() | nil,
          required(:message_sid) => String.t(),
          optional(:media) => media() | nil
        }

  @doc "The text asking the sender to resend a message that could not be processed."
  @spec failure_text() :: String.t()
  def failure_text, do: @failure_text

  @doc "Handles one inbound message."
  @spec receive_message(inbound()) :: {:reply, String.t()} | :noreply
  def receive_message(%{from: from, message_sid: sid} = inbound) do
    case Repo.transaction(fn -> intake(from, sid, inbound[:body] || "", inbound[:media]) end) do
      {:ok, reply} ->
        reply

      {:error, {:failed, step, reason}} ->
        Logger.error(
          "WhatsApp inbound message failed at #{step}: #{inspect(error_label(reason))}"
        )

        {:reply, @failure_text}
    end
  end

  defp intake(from, sid, body, media) do
    case Channels.record_inbound(@channel, sid) do
      :duplicate -> :noreply
      :new -> handle_new(from, sid, body, media)
    end
  end

  defp handle_new(from, sid, body, media) do
    case Channels.resolve_identity(@channel, from) do
      {:ok, identity} ->
        handle_command(identity, sid, Channels.parse_command(body), media)

      {:error, :new_user_cap_reached} ->
        {:reply, @cap_text}

      {:error, reason} ->
        abort(:resolve_identity, reason)
    end
  end

  defp handle_command(identity, _sid, {:new_conversation, ""}, _media) do
    case Channels.set_active_conversation(identity, nil) do
      {:ok, _identity} -> {:reply, @new_conversation_text}
      {:error, reason} -> abort(:new_conversation, reason)
    end
  end

  defp handle_command(identity, sid, {:new_conversation, text}, _media) do
    case Channels.set_active_conversation(identity, nil) do
      {:ok, identity} -> enqueue_forward(identity, sid, text)
      {:error, reason} -> abort(:new_conversation, reason)
    end
  end

  defp handle_command(identity, sid, {:message, ""}, %{content_type: type, url: url} = media)
       when is_binary(type) and is_binary(url) do
    if audio?(media),
      do: enqueue_transcription(identity, sid, media),
      else: {:reply, @text_only_text}
  end

  defp handle_command(_identity, _sid, {:message, ""}, _media), do: {:reply, @text_only_text}

  defp handle_command(identity, sid, {:message, text}, _media),
    do: enqueue_forward(identity, sid, text)

  defp audio?(%{content_type: type}), do: String.starts_with?(String.downcase(type), "audio/")

  defp enqueue_transcription(identity, sid, %{url: url, content_type: type}) do
    with {:ok, conversation_id} <- active_conversation(identity),
         {:ok, _job} <-
           %{
             message_sid: sid,
             identity_id: identity.id,
             conversation_id: conversation_id,
             media_url: url,
             content_type: type
           }
           |> TranscriptionWorker.build()
           |> Oban.insert() do
      :noreply
    else
      {:error, reason} -> abort(:transcription, reason)
    end
  end

  defp enqueue_forward(identity, sid, text) do
    with {:ok, conversation_id} <- active_conversation(identity),
         {:ok, _job} <-
           %{
             message_sid: sid,
             identity_id: identity.id,
             conversation_id: conversation_id,
             text: text
           }
           |> InboundWorker.build()
           |> Oban.insert() do
      :noreply
    else
      {:error, reason} -> abort(:forward, reason)
    end
  end

  defp active_conversation(%Identity{active_conversation_id: nil} = identity) do
    with {:ok, record} <- Conversations.create(identity.user_id),
         {:ok, _identity} <- Channels.set_active_conversation(identity, record.id) do
      {:ok, record.id}
    end
  end

  defp active_conversation(%Identity{active_conversation_id: id}), do: {:ok, id}

  defp abort(step, reason), do: Repo.rollback({:failed, step, reason})

  @doc """
  Reduces an error reason to a value that is safe to log and to store in a
  job: reasons can embed changesets or structs that hold the message text or
  credentials, so only atoms and changeset field names are kept.
  """
  @spec error_label(term()) :: atom() | {atom(), [atom()]}
  def error_label(%Ecto.Changeset{errors: errors}), do: {:invalid, Keyword.keys(errors)}
  def error_label(reason) when is_atom(reason), do: reason
  def error_label({reason, _detail}) when is_atom(reason), do: reason
  def error_label(_reason), do: :error

  @doc """
  The function the outbound worker uses to build a stage-result link. It loads the
  user when the link is built, so the token is bound to the user's current
  email. A deleted user gets no link (the notice is then sent without one)
  instead of failing the send. The URL builder comes from
  `config :fullstack, Fullstack.Channels.WhatsApp, login_url: {module, function}`
  and raises `ArgumentError` when it is missing.
  """
  @spec login_url_fun(Ecto.UUID.t()) :: (Ecto.UUID.t() -> String.t() | nil)
  def login_url_fun(user_id) do
    {module, function} = login_url_builder!()

    fn conversation_id ->
      case Repo.get(User, user_id) do
        %User{} = user -> apply(module, function, [user, conversation_id])
        nil -> nil
      end
    end
  end

  # The web layer owns login URLs; it is injected as an `{module, function}`
  # (arity 2: user, conversation id) so this context does not depend on it.
  defp login_url_builder! do
    :fullstack
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:login_url) ||
      raise ArgumentError,
            "missing config :fullstack, #{inspect(__MODULE__)}, login_url: {module, function}"
  end
end
