defmodule Fullstack.Channels.WhatsApp.Relay do
  @moduledoc """
  Wakes the durable outbound queue for one conversation as soon as it has a
  reply.

  The `Conversation` GenServer only broadcasts on PubSub; this process is the
  WhatsApp listener for one conversation, as the LiveView is the browser's.
  A broadcast is only a wake-up: the relay does not read the broadcast
  messages (they are in-memory maps without database ids) but calls
  `Outbound.enqueue_pending/2`, which reads the persisted messages and
  records those that have no ledger row. The relay never talks to Twilio;
  `Fullstack.Channels.WhatsApp.OutboundWorker` sends, with retries.

  A rate limit broadcast records the `:rate_limited` notice the same way.

  Lifecycle: started by `ensure_started/2` under the conversation
  `DynamicSupervisor` as a temporary child and registered as
  `{:whatsapp_relay, id}` in the conversation registry. It subscribes in
  `init/1` and then runs one catch-up `enqueue_pending/2`, so a reply
  committed while no relay ran is not lost. It stops after `:idle_timeout_ms`
  (default 30 minutes) without activity; the next inbound message starts it
  again, and the periodic `Fullstack.Channels.WhatsApp.OutboundSweepWorker`
  covers replies committed while it was stopped.

  Order matters: start the relay before enqueueing the inbound message, so
  the reply's broadcast cannot happen before the subscription.

  An enqueue error is logged with ids only and never crashes the relay: the
  sweep retries it.
  """
  use GenServer, restart: :temporary
  require Logger

  alias Fullstack.Channels.WhatsApp.Outbound
  alias Fullstack.JidoMarketAgents.{Conversation, ConversationSupervisor}

  @registry Fullstack.JidoMarketAgents.ConversationRegistry
  @default_idle_timeout_ms :timer.minutes(30)

  @doc """
  Returns the relay of `conversation_id`, starting it when none runs.

  Options: `:identity_id` (the recipient's channel identity) and optionally
  `:idle_timeout_ms`. A running relay keeps its options and has its idle
  timer reset.
  """
  @spec ensure_started(Ecto.UUID.t(), keyword()) :: {:ok, pid()} | {:error, term()}
  def ensure_started(conversation_id, opts) do
    case Registry.lookup(@registry, key(conversation_id)) do
      [{pid, _}] ->
        GenServer.cast(pid, :touch)
        {:ok, pid}

      [] ->
        start(conversation_id, opts)
    end
  end

  defp start(conversation_id, opts) do
    spec = {__MODULE__, Keyword.put(opts, :conversation_id, conversation_id)}

    case DynamicSupervisor.start_child(ConversationSupervisor, spec) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      {:error, reason} -> {:error, reason}
    end
  end

  def start_link(opts) do
    id = Keyword.fetch!(opts, :conversation_id)
    GenServer.start_link(__MODULE__, opts, name: {:via, Registry, {@registry, key(id)}})
  end

  defp key(conversation_id), do: {:whatsapp_relay, conversation_id}

  @impl true
  def init(opts) do
    id = Keyword.fetch!(opts, :conversation_id)

    # Subscribe before anything else: the caller enqueues the inbound text
    # only after this returns, so no reply can be broadcast unheard.
    :ok = Conversation.subscribe(id)

    state = %{
      conversation_id: id,
      identity_id: Keyword.fetch!(opts, :identity_id),
      idle_timeout_ms: Keyword.get(opts, :idle_timeout_ms, @default_idle_timeout_ms)
    }

    {:ok, state, {:continue, :catch_up}}
  end

  @impl true
  def handle_continue(:catch_up, state) do
    enqueue_pending(state)
    {:noreply, state, state.idle_timeout_ms}
  end

  @impl true
  def handle_cast(:touch, state), do: {:noreply, state, state.idle_timeout_ms}

  @impl true
  def handle_info({:rate_limited, _payload}, state) do
    guarded(state, "rate limited notice", fn ->
      Outbound.enqueue_notice(state.identity_id, state.conversation_id, :rate_limited)
    end)

    {:noreply, state, state.idle_timeout_ms}
  end

  def handle_info({_event, %{messages: messages}}, state) when is_list(messages) do
    enqueue_pending(state)
    {:noreply, state, state.idle_timeout_ms}
  end

  def handle_info(:timeout, state), do: {:stop, :normal, state}

  def handle_info(_message, state), do: {:noreply, state, state.idle_timeout_ms}

  defp enqueue_pending(state) do
    guarded(state, "replies", fn ->
      Outbound.enqueue_pending(state.identity_id, state.conversation_id)
    end)
  end

  # Logs ids and the error label only: the reason can hold changesets or
  # structs with message text.
  defp guarded(state, what, fun) do
    case fun.() do
      {:error, reason} ->
        log_failure(state, what, Fullstack.Channels.WhatsApp.error_label(reason))

      _ok ->
        :ok
    end
  rescue
    exception -> log_failure(state, what, exception.__struct__)
  catch
    :exit, _reason -> log_failure(state, what, :exit)
  end

  defp log_failure(state, what, label) do
    Logger.error(
      "WhatsApp relay could not enqueue #{what} for conversation " <>
        "#{state.conversation_id} (identity #{state.identity_id}): #{inspect(label)}"
    )
  end
end
