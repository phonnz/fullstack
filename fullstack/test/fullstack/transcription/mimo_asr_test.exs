defmodule Fullstack.Transcription.MimoASRTest do
  use ExUnit.Case, async: true

  alias Fullstack.Transcription.MimoASR

  @audio <<1, 2, 3, 250, 251, 252>>

  defp opts(extra \\ []) do
    Keyword.merge(
      [
        api_key: "mimo-secret-key",
        base_url: "https://asr.test/v1",
        model: "mimo-v2.5-asr",
        language: "auto",
        req_options: [plug: {Req.Test, __MODULE__}, retry: false]
      ],
      extra
    )
  end

  defp stub_json(status, body) do
    Req.Test.stub(__MODULE__, fn conn ->
      conn |> Plug.Conn.put_status(status) |> Req.Test.json(body)
    end)
  end

  defp completion(content),
    do: %{"choices" => [%{"message" => %{"role" => "assistant", "content" => content}}]}

  describe "request" do
    test "posts the documented body with the api-key header" do
      test_pid = self()

      Req.Test.stub(__MODULE__, fn conn ->
        {:ok, raw, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:request, conn.method, conn.request_path, conn.req_headers, raw})
        Req.Test.json(conn, completion("hello world"))
      end)

      assert {:ok, "hello world"} = MimoASR.transcribe(@audio, :mp3, opts(language: "en"))

      assert_receive {:request, "POST", "/v1/chat/completions", headers, raw}
      assert {"api-key", "mimo-secret-key"} in headers
      refute List.keymember?(headers, "authorization", 0)

      assert Jason.decode!(raw) == %{
               "model" => "mimo-v2.5-asr",
               "messages" => [
                 %{
                   "role" => "user",
                   "content" => [
                     %{
                       "type" => "input_audio",
                       "input_audio" => %{
                         "data" => "data:audio/mpeg;base64," <> Base.encode64(@audio)
                       }
                     }
                   ]
                 }
               ],
               "asr_options" => %{"language" => "en"}
             }
    end

    test "sends the configured model and the default language auto" do
      test_pid = self()

      Req.Test.stub(__MODULE__, fn conn ->
        {:ok, raw, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:body, Jason.decode!(raw)})
        Req.Test.json(conn, completion("x"))
      end)

      assert {:ok, "x"} = MimoASR.transcribe(@audio, :mp3, opts(model: "other-asr"))
      assert_receive {:body, %{"model" => "other-asr", "asr_options" => %{"language" => "auto"}}}
    end

    test "refuses audio whose base64 form exceeds the 10 MB limit without calling the API" do
      Req.Test.stub(__MODULE__, fn _conn -> flunk("the API must not be called") end)

      assert {:error, :too_large} =
               MimoASR.transcribe(@audio, :mp3, opts(max_base64_bytes: 4))
    end

    test "without an API key nothing is sent" do
      Req.Test.stub(__MODULE__, fn _conn -> flunk("the API must not be called") end)

      for key <- [nil, ""] do
        assert {:error, :not_configured} = MimoASR.transcribe(@audio, :mp3, opts(api_key: key))
      end
    end
  end

  describe "response" do
    test "returns the message content as given" do
      stub_json(200, completion("  hola mundo \n"))
      assert {:ok, "  hola mundo \n"} = MimoASR.transcribe(@audio, :mp3, opts())
    end

    test "passes speaker-less text through, whatever it contains" do
      text = "Speaker 1: hi\nSpeaker 2: hello"
      stub_json(200, completion(text))
      assert {:ok, ^text} = MimoASR.transcribe(@audio, :mp3, opts())
    end

    test "any other response shape is :invalid_response" do
      for body <- [%{}, %{"choices" => []}, completion(nil), completion(["a"]), completion(7)] do
        stub_json(200, body)
        assert {:error, :invalid_response} = MimoASR.transcribe(@audio, :mp3, opts())
      end
    end

    test "429 is :rate_limited" do
      stub_json(429, %{"error" => "slow down"})
      assert {:error, :rate_limited} = MimoASR.transcribe(@audio, :mp3, opts())
    end

    test "5xx is :unavailable" do
      stub_json(503, %{"error" => "busy"})
      assert {:error, :unavailable} = MimoASR.transcribe(@audio, :mp3, opts())
    end

    test "other 4xx is a rejection that carries only the status" do
      stub_json(400, %{"error" => "echoes the audio and mimo-secret-key"})
      assert {:error, {:rejected, 400}} = MimoASR.transcribe(@audio, :mp3, opts())
    end

    test "a timeout is :unavailable" do
      Req.Test.stub(__MODULE__, fn conn -> Req.Test.transport_error(conn, :timeout) end)
      assert {:error, :unavailable} = MimoASR.transcribe(@audio, :mp3, opts())
    end
  end
end
