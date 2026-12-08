defmodule Fullstack.Transcription.AudioTest do
  use ExUnit.Case, async: true

  alias Fullstack.AudioFixtures
  alias Fullstack.Transcription.Audio

  setup do
    tmp = Path.join(System.tmp_dir!(), "audio-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf(tmp) end)
    %{opts: [tmp_dir: tmp, max_duration_seconds: 60], tmp: tmp}
  end

  describe "prepare/3" do
    test "converts an OGG/Opus voice note to mono 16 kHz MP3 and reports its duration", ctx do
      assert {:ok, %{data: mp3, duration: duration}} =
               Audio.prepare(AudioFixtures.ogg_opus(2), "audio/ogg; codecs=opus", ctx.opts)

      assert_in_delta duration, 2.0, 0.2
      assert {:ok, %{format: "mp3", sample_rate: 16_000, channels: 1}} = probe(mp3, ctx.tmp)
    end

    test "leaves no temporary file after a success", ctx do
      assert {:ok, _} = Audio.prepare(AudioFixtures.ogg_opus(), "audio/ogg", ctx.opts)
      assert File.ls!(ctx.tmp) == []
    end

    test "rejects a content type that is not in the allowed list", ctx do
      assert {:error, :unsupported_format} =
               Audio.prepare(AudioFixtures.ogg_opus(), "audio/midi", ctx.opts)

      assert File.ls!(ctx.tmp) == []
    end

    test "rejects a media container without an audio stream", ctx do
      assert {:error, :unsupported_format} =
               Audio.prepare(AudioFixtures.video_only(), "audio/ogg", ctx.opts)

      assert File.ls!(ctx.tmp) == []
    end

    test "rejects bytes that are not audio as corrupted and cleans up", ctx do
      assert {:error, :corrupted} =
               Audio.prepare("this is not audio at all", "audio/ogg", ctx.opts)

      assert File.ls!(ctx.tmp) == []
    end

    test "rejects an empty body as corrupted", ctx do
      assert {:error, :corrupted} = Audio.prepare("", "audio/ogg", ctx.opts)
    end

    test "rejects a recording longer than the limit and cleans up", ctx do
      opts = Keyword.put(ctx.opts, :max_duration_seconds, 2)

      assert {:error, :too_long} = Audio.prepare(AudioFixtures.ogg_opus(4), "audio/ogg", opts)
      assert File.ls!(ctx.tmp) == []
    end

    test "accepts a recording exactly at the limit", ctx do
      opts = Keyword.put(ctx.opts, :max_duration_seconds, 3)
      assert {:ok, _} = Audio.prepare(AudioFixtures.ogg_opus(2), "audio/ogg", opts)
    end

    test "reports a missing ffmpeg without touching the disk", ctx do
      opts = Keyword.put(ctx.opts, :ffmpeg, "definitely-not-installed-ffmpeg")

      assert {:error, :ffmpeg_unavailable} =
               Audio.prepare(AudioFixtures.ogg_opus(), "audio/ogg", opts)

      assert File.ls!(ctx.tmp) == []
    end

    test "does not follow a playlist that points at a local file", ctx do
      secret = Path.join(ctx.tmp, "secret.txt")
      File.write!(secret, "top secret")

      playlist =
        "#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:1,\n#{secret}\n#EXT-X-ENDLIST\n"

      assert {:error, reason} = Audio.prepare(playlist, "audio/mpeg", ctx.opts)
      assert reason in [:unsupported_format, :corrupted]
    end
  end

  describe "supported_content_type?/1" do
    test "accepts WhatsApp voice note types, with parameters and any case" do
      assert Audio.supported_content_type?("audio/ogg")
      assert Audio.supported_content_type?("Audio/OGG; codecs=opus")
      assert Audio.supported_content_type?("audio/mpeg")
    end

    test "rejects other types" do
      refute Audio.supported_content_type?("image/jpeg")
      refute Audio.supported_content_type?("audio/midi")
      refute Audio.supported_content_type?(nil)
    end
  end

  defp probe(binary, tmp) do
    path = Path.join(tmp, "probe.bin")
    File.write!(path, binary)

    {out, 0} =
      System.cmd("ffprobe", [
        "-v",
        "error",
        "-show_entries",
        "format=format_name:stream=sample_rate,channels",
        "-of",
        "json",
        path
      ])

    File.rm!(path)
    %{"format" => %{"format_name" => name}, "streams" => [s]} = Jason.decode!(out)

    {:ok,
     %{
       format: name,
       sample_rate: String.to_integer(s["sample_rate"]),
       channels: s["channels"]
     }}
  end
end
