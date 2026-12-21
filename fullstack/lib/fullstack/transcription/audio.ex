defmodule Fullstack.Transcription.Audio do
  @moduledoc """
  Turns an untrusted audio upload into the small MP3 the speech-to-text
  service accepts.

  `prepare/3` writes the bytes to a private temporary directory, asks
  `ffprobe` what they are, rejects what cannot be transcribed, and converts
  the rest to mono 16 kHz MP3 at 64 kbps (about 480 KB per minute, against
  about 1.9 MB per minute for 16-bit WAV). The directory is removed before the
  function returns, whatever the outcome, so audio is never kept on disk.

  Both tools run with `-protocol_whitelist file`, so a crafted playlist
  cannot make them fetch a network address, and the container name reported by
  `ffprobe` must be on a short allow-list before anything is converted.

  Errors:

    * `:unsupported_format`: the content type or the container is not an
      accepted audio format, or the file has no audio stream;
    * `:corrupted`: the bytes could not be read or decoded as media;
    * `:too_long`: the recording is longer than `:max_duration_seconds`;
    * `:ffmpeg_unavailable`: `ffmpeg` or `ffprobe` is not installed.

  Options: `:max_duration_seconds` (required), `:tmp_dir` (defaults to
  `System.tmp_dir!/0`), `:ffmpeg` and `:ffprobe` (executable names).
  """

  @content_types ~w(
    audio/ogg audio/opus audio/mpeg audio/mp3 audio/mp4 audio/x-m4a audio/aac
    audio/amr audio/3gpp audio/wav audio/x-wav audio/webm audio/flac
  )
  @containers ~w(ogg mp3 mov mp4 m4a 3gp wav amr aac flac matroska webm)

  @type prepared :: %{data: binary(), duration: float()}
  @type reason :: :unsupported_format | :corrupted | :too_long | :ffmpeg_unavailable

  @doc "Whether `content_type` (parameters and case ignored) is an accepted audio type."
  @spec supported_content_type?(String.t() | nil) :: boolean()
  def supported_content_type?(content_type) when is_binary(content_type) do
    content_type
    |> String.split(";", parts: 2)
    |> hd()
    |> String.trim()
    |> String.downcase()
    |> then(&(&1 in @content_types))
  end

  def supported_content_type?(_content_type), do: false

  @doc "Validates `binary` and converts it to MP3. See the module documentation."
  @spec prepare(binary(), String.t() | nil, keyword()) :: {:ok, prepared()} | {:error, reason()}
  def prepare(binary, content_type, opts) when is_binary(binary) do
    max_duration = Keyword.fetch!(opts, :max_duration_seconds)

    with true <- supported_content_type?(content_type) || {:error, :unsupported_format},
         {:ok, ffmpeg} <- executable(opts, :ffmpeg, "ffmpeg"),
         {:ok, ffprobe} <- executable(opts, :ffprobe, "ffprobe") do
      in_workdir(opts, fn dir ->
        input = Path.join(dir, "input.bin")
        File.write!(input, binary)

        with {:ok, duration} <- inspect_media(ffprobe, input),
             :ok <- check_duration(duration, max_duration),
             {:ok, data} <- convert(ffmpeg, input, Path.join(dir, "output.mp3")) do
          {:ok, %{data: data, duration: duration}}
        end
      end)
    end
  end

  defp check_duration(duration, max) when duration <= max, do: :ok
  defp check_duration(_duration, _max), do: {:error, :too_long}

  defp executable(opts, key, default) do
    name = Keyword.get(opts, key, default)

    case System.find_executable(name) do
      nil -> {:error, :ffmpeg_unavailable}
      path -> {:ok, path}
    end
  end

  defp in_workdir(opts, fun) do
    base = Keyword.get_lazy(opts, :tmp_dir, &System.tmp_dir!/0)
    dir = Path.join(base, "voice-" <> Base.url_encode64(:crypto.strong_rand_bytes(9)))
    File.mkdir_p!(dir)

    try do
      File.chmod!(dir, 0o700)
      fun.(dir)
    after
      File.rm_rf(dir)
    end
  end

  defp inspect_media(ffprobe, input) do
    args = [
      "-v",
      "error",
      "-protocol_whitelist",
      "file",
      "-show_entries",
      "format=format_name,duration:stream=codec_type",
      "-of",
      "json",
      input
    ]

    with {:ok, output} <- run(ffprobe, args),
         {:ok, %{"format" => format} = info} <- Jason.decode(output),
         :ok <- check_container(format),
         :ok <- check_audio_stream(info) do
      parse_duration(format)
    else
      {:error, :unsupported_format} -> {:error, :unsupported_format}
      _ -> {:error, :corrupted}
    end
  end

  defp check_container(%{"format_name" => names}) when is_binary(names) do
    if Enum.any?(String.split(names, ","), &(&1 in @containers)),
      do: :ok,
      else: {:error, :unsupported_format}
  end

  defp check_container(_format), do: {:error, :corrupted}

  defp check_audio_stream(info) do
    streams = Map.get(info, "streams", [])

    if Enum.any?(streams, &(&1["codec_type"] == "audio")),
      do: :ok,
      else: {:error, :unsupported_format}
  end

  defp parse_duration(%{"duration" => value}) when is_binary(value) do
    case Float.parse(value) do
      {duration, ""} when duration > 0 -> {:ok, duration}
      _ -> {:error, :corrupted}
    end
  end

  defp parse_duration(_format), do: {:error, :corrupted}

  defp convert(ffmpeg, input, output) do
    args = [
      "-nostdin",
      "-v",
      "error",
      "-y",
      "-protocol_whitelist",
      "file",
      "-i",
      input,
      "-vn",
      "-ac",
      "1",
      "-ar",
      "16000",
      "-c:a",
      "libmp3lame",
      "-b:a",
      "64k",
      "-f",
      "mp3",
      output
    ]

    with {:ok, _output} <- run(ffmpeg, args),
         {:ok, data} when data != "" <- File.read(output) do
      {:ok, data}
    else
      _ -> {:error, :corrupted}
    end
  end

  # The tool output is discarded by callers on failure: it can echo file
  # names, and it never reaches logs.
  defp run(executable, args) do
    case System.cmd(executable, args, stderr_to_stdout: true) do
      {output, 0} -> {:ok, output}
      {_output, _status} -> {:error, :command_failed}
    end
  end
end
