defmodule Fullstack.Transcription.Transcriber do
  @moduledoc """
  A speech-to-text provider.

  `Fullstack.Transcription` calls the adapter named in its configuration, so
  the provider is a configuration choice. An adapter turns audio bytes into
  text and nothing else: validating the text is the caller's job.

  Errors are classified so that callers can decide between retrying and giving
  up without knowing the provider:

    * `:not_configured`: no credentials; nothing was sent;
    * `:too_large`: the audio exceeds the provider's size limit; nothing was sent;
    * `:rate_limited`: the provider asked to slow down; retry later;
    * `:unavailable`: a timeout, a transport error or a 5xx; retry;
    * `{:rejected, status}`: any other 4xx; retrying cannot help;
    * `:invalid_response`: the provider answered with something that is not text.

  Reasons never carry the audio, the response body or a credential.
  """

  @type error ::
          :not_configured
          | :too_large
          | :rate_limited
          | :unavailable
          | {:rejected, pos_integer()}
          | :invalid_response

  @callback transcribe(audio :: binary(), format :: :mp3, opts :: keyword()) ::
              {:ok, String.t()} | {:error, error()}
end
