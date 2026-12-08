defmodule Fullstack.AudioFixtures do
  @moduledoc """
  Audio fixtures generated with the local `ffmpeg` at test time, so no binary
  file is committed. Every file is created in a throwaway directory that is
  removed before the function returns.
  """

  @doc "A sine tone of `seconds` seconds encoded as OGG/Opus (a WhatsApp voice note)."
  @spec ogg_opus(number()) :: binary()
  def ogg_opus(seconds \\ 1), do: encode(seconds, ["-c:a", "libopus"], "ogg")

  @doc "A sine tone of `seconds` seconds encoded as MP3."
  @spec mp3(number()) :: binary()
  def mp3(seconds \\ 1), do: encode(seconds, ["-c:a", "libmp3lame"], "mp3")

  @doc "A video-only Matroska file: a valid media container without an audio stream."
  @spec video_only() :: binary()
  def video_only do
    run_in_tmp("mkv", fn out ->
      ffmpeg(["-f", "lavfi", "-i", "color=c=red:s=64x64:d=1", "-c:v", "mpeg4", out])
    end)
  end

  @doc "An OGG/Opus file cut in half, so its tail is missing."
  @spec truncated_ogg_opus() :: binary()
  def truncated_ogg_opus do
    data = ogg_opus(2)
    binary_part(data, 0, div(byte_size(data), 3))
  end

  defp encode(seconds, codec, extension) do
    run_in_tmp(extension, fn out ->
      ffmpeg(["-f", "lavfi", "-i", "sine=frequency=440:duration=#{seconds}"] ++ codec ++ [out])
    end)
  end

  defp run_in_tmp(extension, build) do
    dir = Path.join(System.tmp_dir!(), "audio-fixture-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    out = Path.join(dir, "fixture.#{extension}")

    try do
      build.(out)
      File.read!(out)
    after
      File.rm_rf(dir)
    end
  end

  defp ffmpeg(args) do
    {_, 0} =
      System.cmd("ffmpeg", ["-nostdin", "-v", "error", "-y"] ++ args, stderr_to_stdout: true)
  end
end
