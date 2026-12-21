defmodule Fullstack.Transcription do
  @moduledoc """
  Speech to text for voice notes.

  `transcribe/3` takes the bytes and content type of an untrusted recording
  and returns validated text:

    1. `Fullstack.Transcription.Audio.prepare/3` rejects what is not audio, is
       too long or is corrupted, and converts the rest to a small MP3;
    2. the configured `Fullstack.Transcription.Transcriber` adapter turns the
       MP3 into text;
    3. the text is validated before anyone uses it: it must be UTF-8, control
       characters (a NUL byte cannot be stored) are dropped, surrounding
       whitespace is trimmed, and it must be neither empty
       (`:empty_transcript`) nor longer than `:max_transcript_chars`
       (`:transcript_too_long`).

  Speaker labels are not requested or interpreted: whatever plain text the
  provider returns is the transcript.

  ## Configuration

  `config :fullstack, Fullstack.Transcription`:

    * `:adapter`: the `Transcriber` module (MiMo-V2.5-ASR by default);
    * `:adapter_opts`: passed to the adapter. For MiMo: `:model`, `:language`
      (`"auto"`, `"zh"` or `"en"`), `:base_url`, `:api_key`,
      `:receive_timeout` and `:req_options`. `config/runtime.exs` sets
      `:api_key` from `MIMO_API_KEY` and `:base_url` from `MIMO_BASE_URL`;
    * `:max_duration_seconds`: the longest recording accepted (default 300);
    * `:max_media_bytes`: the largest download accepted (default 16 MB);
    * `:max_transcript_chars`: the longest transcript accepted (default 8000);
    * `:tmp_dir`: where temporary files go (default `System.tmp_dir!/0`).

  Options given to `transcribe/3` override the configuration.

  Nothing here logs audio or text. Errors are atoms or `{atom, status}`.
  """
  alias Fullstack.Transcription.Audio

  @type error ::
          Audio.reason()
          | Fullstack.Transcription.Transcriber.error()
          | :empty_transcript
          | :transcript_too_long

  @doc "Transcribes `media` (of `content_type`) into validated text."
  @spec transcribe(binary(), String.t() | nil, keyword()) :: {:ok, String.t()} | {:error, error()}
  def transcribe(media, content_type, overrides \\ []) when is_binary(media) do
    config = Keyword.merge(config(), overrides)

    with {:ok, %{data: mp3}} <- Audio.prepare(media, content_type, audio_opts(config)),
         {:ok, text} <- config[:adapter].transcribe(mp3, :mp3, config[:adapter_opts]) do
      validate(text, config[:max_transcript_chars])
    end
  end

  @doc "The largest media download accepted, in bytes."
  @spec max_media_bytes() :: pos_integer()
  def max_media_bytes, do: config()[:max_media_bytes]

  defp audio_opts(config),
    do: Keyword.take(config, [:max_duration_seconds, :tmp_dir, :ffmpeg, :ffprobe])

  defp config, do: Application.fetch_env!(:fullstack, __MODULE__)

  defp validate(text, max_chars) when is_binary(text) do
    with true <- String.valid?(text) || {:error, :invalid_response},
         cleaned =
           text |> String.replace(~r/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/u, "") |> String.trim(),
         true <- cleaned != "" || {:error, :empty_transcript},
         true <- String.length(cleaned) <= max_chars || {:error, :transcript_too_long} do
      {:ok, cleaned}
    end
  end

  defp validate(_text, _max_chars), do: {:error, :invalid_response}
end
