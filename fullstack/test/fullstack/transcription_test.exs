defmodule Fullstack.TranscriptionTest do
  use ExUnit.Case, async: false

  alias Fullstack.AudioFixtures
  alias Fullstack.Transcription

  # Answers with whatever the test put in the process dictionary of the
  # calling process (the facade calls the adapter in the same process).
  defmodule StubTranscriber do
    @behaviour Fullstack.Transcription.Transcriber
    def transcribe(audio, format, opts) do
      send(Keyword.fetch!(opts, :test_pid), {:transcribe, byte_size(audio), format, opts})
      Keyword.fetch!(opts, :result)
    end
  end

  setup do
    tmp = Path.join(System.tmp_dir!(), "transcription-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf(tmp) end)
    %{tmp: tmp}
  end

  defp opts(ctx, result, extra \\ []) do
    Keyword.merge(
      [
        adapter: StubTranscriber,
        adapter_opts: [test_pid: self(), result: result, language: "zh"],
        tmp_dir: ctx.tmp,
        max_duration_seconds: 60,
        max_transcript_chars: 50
      ],
      extra
    )
  end

  defp voice, do: AudioFixtures.ogg_opus(1)

  describe "transcribe/3" do
    test "hands the converted MP3 to the adapter and returns the trimmed text", ctx do
      assert {:ok, "hello there"} =
               Transcription.transcribe(voice(), "audio/ogg", opts(ctx, {:ok, "  hello there\n"}))

      assert_received {:transcribe, size, :mp3, adapter_opts}
      assert size > 0 and size < 100_000
      assert adapter_opts[:language] == "zh"
      assert File.ls!(ctx.tmp) == []
    end

    test "passes multi-speaker text through as plain text", ctx do
      text = "Ana: hi\nBen: hello"
      assert {:ok, ^text} = Transcription.transcribe(voice(), "audio/ogg", opts(ctx, {:ok, text}))
    end

    test "an empty or blank transcript is :empty_transcript", ctx do
      for text <- ["", "   \n\t "] do
        assert {:error, :empty_transcript} =
                 Transcription.transcribe(voice(), "audio/ogg", opts(ctx, {:ok, text}))
      end
    end

    test "a transcript of only control characters is empty", ctx do
      assert {:error, :empty_transcript} =
               Transcription.transcribe(voice(), "audio/ogg", opts(ctx, {:ok, <<0, 7, 27>>}))
    end

    test "control characters are dropped, so the text can be stored", ctx do
      assert {:ok, "a b"} =
               Transcription.transcribe(voice(), "audio/ogg", opts(ctx, {:ok, <<"a", 0, " b">>}))
    end

    test "a transcript over the limit is :transcript_too_long", ctx do
      long = String.duplicate("a", 51)

      assert {:error, :transcript_too_long} =
               Transcription.transcribe(voice(), "audio/ogg", opts(ctx, {:ok, long}))

      assert {:ok, _} =
               Transcription.transcribe(
                 voice(),
                 "audio/ogg",
                 opts(ctx, {:ok, String.duplicate("a", 50)})
               )
    end

    test "text that is not valid UTF-8 is :invalid_response", ctx do
      assert {:error, :invalid_response} =
               Transcription.transcribe(voice(), "audio/ogg", opts(ctx, {:ok, <<255, 254>>}))
    end

    test "adapter errors are returned untouched and the adapter is not called on bad audio",
         ctx do
      assert {:error, :unavailable} =
               Transcription.transcribe(voice(), "audio/ogg", opts(ctx, {:error, :unavailable}))

      assert {:error, :corrupted} =
               Transcription.transcribe("junk", "audio/ogg", opts(ctx, {:ok, "never used"}))

      refute_received {:transcribe, 4, _, _}
      assert File.ls!(ctx.tmp) == []
    end

    test "a recording over the duration limit never reaches the adapter", ctx do
      assert {:error, :too_long} =
               Transcription.transcribe(
                 AudioFixtures.ogg_opus(3),
                 "audio/ogg",
                 opts(ctx, {:ok, "x"}, max_duration_seconds: 1)
               )

      refute_received {:transcribe, _, _, _}
    end

    test "uses the configured MiMo adapter by default and the application configuration" do
      Req.Test.stub(Fullstack.Transcription.MimoASR, fn conn ->
        {:ok, raw, conn} = Plug.Conn.read_body(conn)
        send(self(), {:asr_body, Jason.decode!(raw)})

        Req.Test.json(conn, %{"choices" => [%{"message" => %{"content" => "configured"}}]})
      end)

      assert {:ok, "configured"} = Transcription.transcribe(voice(), "audio/ogg")

      assert_received {:asr_body,
                       %{"model" => "mimo-v2.5-asr", "asr_options" => %{"language" => "auto"}}}
    end
  end

  test "max_media_bytes/0 comes from the configuration" do
    assert Transcription.max_media_bytes() == 16_000_000
  end
end
