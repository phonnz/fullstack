defmodule Fullstack.Channels.WhatsApp.TranscriptionWorker do
  @moduledoc """
  Turns one inbound WhatsApp voice note into text and hands the text to the
  conversation.

  `Fullstack.Channels.WhatsApp.receive_message/1` inserts this job in the
  transaction that records the message, so a duplicate `MessageSid` never
  gets a second job. Args are ids plus the media URL and content type:
  `"message_sid"`, `"identity_id"`, `"conversation_id"`, `"media_url"` and
  `"content_type"`. No credential is ever stored in them: the Twilio
  credentials are read from configuration when the media is downloaded.

  The job runs, in this order:

    1. skip when `transcribed_at` is already set;
    2. `Twilio.download_media/2`, limited to `max_media_bytes`;
    3. `Fullstack.Transcription.transcribe/2` (conversion, duration limit,
       MiMo-V2.5-ASR, validation of the text); the audio only ever lives in
       memory and in a temporary directory that is removed before it returns;
    4. one transaction that sets `transcribed_at` (only when it is still
       null) and inserts the `InboundWorker` job carrying the transcript.

  Step 4 is the only handoff to the conversation. A retry after a failure in
  steps 2 or 3 never reaches it, and a retry after step 4 stops at step 1, so
  the transcript is enqueued exactly once per `MessageSid`;
  `InboundWorker` then forwards it once through its own `forwarded_at` marker.

  ## Results

  | Cause | Effect | Notice to the sender |
  |---|---|---|
  | timeout, 5xx, transport error, `ffmpeg` missing | `{:error, label}`, retried with backoff | `:voice_failed` after the last attempt |
  | 429 (Twilio or MiMo) | `{:snooze, 30}` | none |
  | audio format not accepted, no audio stream | `{:cancel, :unsupported_format}` | `:voice_unsupported` |
  | corrupted audio, URL not Twilio's, 4xx, no API key, unusable response | `{:cancel, reason}` | `:voice_failed` |
  | longer than the duration limit, download or transcript over its limit | `{:cancel, reason}` | `:voice_too_long` |
  | empty transcript | `{:cancel, :empty_transcript}` | `:voice_empty` |
  | message gone | `{:cancel, :inbound_message_not_found}` | none |

  Notices are queued through `Outbound.enqueue_notice/3`, so they use the
  same durable queue as every other WhatsApp message. A job killed by
  `timeout/1` on its last attempt, or whose node dies, is discarded without a
  notice.

  Logs carry the message id, an attempt number and an error label. They never
  carry the transcript, the audio, the media URL or the phone number, and
  raised exceptions are logged by module with arity-only stack frames.
  """
  use Oban.Worker, queue: :whatsapp_transcription, max_attempts: 5

  require Logger

  alias Fullstack.Channels
  alias Fullstack.Channels.Twilio
  alias Fullstack.Channels.WhatsApp
  alias Fullstack.Channels.WhatsApp.{InboundWorker, Outbound}
  alias Fullstack.Repo
  alias Fullstack.Transcription

  @channel "whatsapp"
  @job_timeout_ms :timer.minutes(3)
  @max_backoff_seconds 300
  @rate_limit_snooze_seconds 30

  @type args :: %{required(String.t()) => String.t()}

  @doc "Builds the job that transcribes the voice note of inbound message `:message_sid`."
  @spec build(%{
          message_sid: String.t(),
          identity_id: Ecto.UUID.t(),
          conversation_id: Ecto.UUID.t(),
          media_url: String.t(),
          content_type: String.t()
        }) :: Oban.Job.changeset()
  def build(%{
        message_sid: sid,
        identity_id: identity_id,
        conversation_id: conversation_id,
        media_url: url,
        content_type: content_type
      }) do
    new(%{
      "message_sid" => sid,
      "identity_id" => identity_id,
      "conversation_id" => conversation_id,
      "media_url" => url,
      "content_type" => content_type
    })
  end

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}),
    do: min(@max_backoff_seconds, 5 * Integer.pow(2, attempt))

  @impl Oban.Worker
  def timeout(_job), do: @job_timeout_ms

  @impl Oban.Worker
  def perform(%Oban.Job{args: args} = job) do
    case transcribe_and_hand_over(args) do
      :ok ->
        :ok

      {:snooze, seconds} ->
        {:snooze, seconds}

      {:cancel, reason, notice} ->
        Logger.warning("WhatsApp voice note #{sid_of(args)} cancelled: #{inspect(reason)}")
        notify(args, notice)
        {:cancel, reason}

      {:error, reason} ->
        if job.attempt >= job.max_attempts do
          Logger.error(
            "WhatsApp voice note #{sid_of(args)} failed after all attempts: #{inspect(reason)}"
          )

          notify(args, :voice_failed)
        end

        {:error, reason}
    end
  end

  defp transcribe_and_hand_over(%{"message_sid" => sid} = args) do
    with {:ok, false} <- transcribed_state(sid),
         {:ok, media} <- Twilio.download_media(args["media_url"], Transcription.max_media_bytes()),
         {:ok, text} <- Transcription.transcribe(media, args["content_type"]),
         :ok <- hand_over(args, text) do
      :ok
    else
      {:ok, true} -> :ok
      {:error, reason} -> classify(reason)
    end
  rescue
    exception ->
      Logger.error(
        "WhatsApp voice note job raised #{inspect(exception.__struct__)} " <>
          "(message #{sid_of(args)})\n" <> format_frames(__STACKTRACE__)
      )

      {:error, :raised}
  catch
    :exit, _reason -> {:error, :exit}
  end

  defp transcribed_state(sid) do
    case Channels.inbound_transcribed?(@channel, sid) do
      {:error, :not_found} -> {:error, :inbound_message_not_found}
      other -> other
    end
  end

  defp hand_over(%{"message_sid" => sid} = args, text) do
    result =
      Repo.transaction(fn ->
        with {:ok, :marked} <- Channels.mark_inbound_transcribed(@channel, sid),
             {:ok, _job} <- Oban.insert(inbound_job(args, text)) do
          :ok
        else
          {:ok, :already} -> :ok
          {:error, :not_found} -> Repo.rollback(:inbound_message_not_found)
          {:error, reason} -> Repo.rollback(WhatsApp.error_label(reason))
        end
      end)

    with {:ok, :ok} <- result, do: :ok
  end

  defp inbound_job(args, text) do
    InboundWorker.build(%{
      message_sid: args["message_sid"],
      identity_id: args["identity_id"],
      conversation_id: args["conversation_id"],
      text: text
    })
  end

  # Maps a failure to the job result and, for permanent ones, the notice for
  # the sender. Reasons are atoms, so logging and storing them is safe.
  defp classify(:inbound_message_not_found), do: {:cancel, :inbound_message_not_found, nil}

  defp classify(:rate_limited), do: {:snooze, @rate_limit_snooze_seconds}
  defp classify(:unsupported_format), do: {:cancel, :unsupported_format, :voice_unsupported}
  defp classify(:empty_transcript), do: {:cancel, :empty_transcript, :voice_empty}

  defp classify(reason) when reason in [:too_long, :too_large, :transcript_too_long],
    do: {:cancel, reason, :voice_too_long}

  defp classify(reason)
       when reason in [
              :corrupted,
              :media_url_rejected,
              :not_configured,
              :invalid_response
            ],
       do: {:cancel, reason, :voice_failed}

  defp classify({:rejected, status}) when is_integer(status),
    do: {:cancel, :rejected, :voice_failed}

  defp classify(reason) when reason in [:unavailable, :ffmpeg_unavailable],
    do: {:error, reason}

  defp classify(reason), do: {:error, WhatsApp.error_label(reason)}

  defp notify(_args, nil), do: :ok

  defp notify(args, key) do
    with %{"identity_id" => identity_id, "conversation_id" => conversation_id} <- args,
         {:error, reason} <- Outbound.enqueue_notice(identity_id, conversation_id, key) do
      Logger.error(
        "WhatsApp voice note notice for #{sid_of(args)} could not be queued: " <>
          inspect(WhatsApp.error_label(reason))
      )
    end

    :ok
  rescue
    exception ->
      Logger.error(
        "WhatsApp voice note notice for #{sid_of(args)} could not be queued: " <>
          inspect(exception.__struct__)
      )

      :ok
  end

  # Frames keep module, function, arity and location; argument values (the
  # job args and the audio) are dropped.
  defp format_frames(stacktrace) do
    stacktrace
    |> Enum.map(fn
      {module, function, args, location} when is_list(args) ->
        {module, function, length(args), location}

      frame ->
        frame
    end)
    |> Exception.format_stacktrace()
  end

  defp sid_of(%{"message_sid" => sid}), do: sid
  defp sid_of(_args), do: "unknown"
end
