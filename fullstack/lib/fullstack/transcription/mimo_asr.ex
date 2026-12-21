defmodule Fullstack.Transcription.MimoASR do
  @moduledoc """
  `Fullstack.Transcription.Transcriber` for MiMo-V2.5-ASR.

  The request follows the provider's speech recognition guide: a chat
  completion with the audio as a base64 data URL in an `input_audio` content
  part, the language in `asr_options`, and the key in the `api-key` header.
  The base64 string may be at most 10 MB; larger audio is refused before any
  request is made.

  The guide does not document the response. This adapter assumes the
  OpenAI-compatible shape (`choices[0].message.content` is the text) and
  answers `:invalid_response` for anything else, so a different shape fails
  loudly instead of passing garbage on.

  The guide documents the languages `auto`, `zh` and `en`; support for others,
  Spanish included, is unverified.

  Options: `:api_key`, `:base_url`, `:model`, `:language`, `:receive_timeout`,
  `:max_base64_bytes` and `:req_options` (extra `Req` options; tests plug
  `Req.Test` there). They are read once by `Fullstack.Transcription`.
  """
  @behaviour Fullstack.Transcription.Transcriber

  @max_base64_bytes 10_000_000
  @receive_timeout :timer.seconds(60)

  @impl true
  def transcribe(audio, :mp3, opts) when is_binary(audio) do
    with {:ok, api_key} <- fetch_api_key(opts),
         {:ok, data} <- data_url(audio, opts) do
      [
        method: :post,
        url: String.trim_trailing(Keyword.fetch!(opts, :base_url), "/") <> "/chat/completions",
        headers: [{"api-key", api_key}],
        json: body(data, opts),
        receive_timeout: Keyword.get(opts, :receive_timeout, @receive_timeout)
      ]
      |> Keyword.merge(Keyword.get(opts, :req_options, []))
      |> Req.request()
      |> handle_response()
    end
  end

  defp fetch_api_key(opts) do
    case Keyword.get(opts, :api_key) do
      key when is_binary(key) and key != "" -> {:ok, key}
      _ -> {:error, :not_configured}
    end
  end

  defp data_url(audio, opts) do
    encoded = Base.encode64(audio)

    if byte_size(encoded) > Keyword.get(opts, :max_base64_bytes, @max_base64_bytes),
      do: {:error, :too_large},
      else: {:ok, "data:audio/mpeg;base64," <> encoded}
  end

  defp body(data, opts) do
    %{
      model: Keyword.fetch!(opts, :model),
      messages: [
        %{role: "user", content: [%{type: "input_audio", input_audio: %{data: data}}]}
      ],
      asr_options: %{language: Keyword.get(opts, :language, "auto")}
    }
  end

  defp handle_response({:ok, %Req.Response{status: 200, body: body}}), do: extract_text(body)
  defp handle_response({:ok, %Req.Response{status: 429}}), do: {:error, :rate_limited}

  defp handle_response({:ok, %Req.Response{status: status}}) when status >= 500,
    do: {:error, :unavailable}

  defp handle_response({:ok, %Req.Response{status: status}}), do: {:error, {:rejected, status}}
  defp handle_response({:error, _exception}), do: {:error, :unavailable}

  defp extract_text(%{"choices" => [%{"message" => %{"content" => text}} | _]})
       when is_binary(text),
       do: {:ok, text}

  defp extract_text(_body), do: {:error, :invalid_response}
end
