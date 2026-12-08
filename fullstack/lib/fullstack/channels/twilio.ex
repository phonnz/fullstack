defmodule Fullstack.Channels.Twilio do
  @moduledoc """
  Minimal Twilio client for the WhatsApp channel: request signature
  validation for inbound webhooks and outbound messages through the
  Messages API.

  Configuration (`config :fullstack, Fullstack.Channels.Twilio`):

    * `:account_sid` and `:auth_token` — API credentials; the auth token also
      signs inbound webhooks.
    * `:whatsapp_from` — the sender address, for example
      `"whatsapp:+14155238886"`.
    * `:webhook_base_url` — the public base URL Twilio calls, when it differs
      from the endpoint URL (proxy or tunnel); signatures are computed over it.
    * `:base_url` — defaults to `"https://api.twilio.com"`.
    * `:media_hosts` — the hosts media may be downloaded from with the API
      credentials; defaults to `["api.twilio.com"]`.
    * `:req_options` — extra `Req` options (tests plug `Req.Test` here).
  """

  @default_base_url "https://api.twilio.com"
  @default_media_hosts ["api.twilio.com"]

  @doc """
  Checks an `X-Twilio-Signature` header.

  Twilio signs the full URL it requested followed by every POST parameter
  name and value, sorted by name, with HMAC-SHA1 keyed by the auth token,
  Base64-encoded. A missing signature or token is never valid.
  """
  @spec valid_signature?(String.t(), map(), String.t() | nil, String.t() | nil) :: boolean()
  def valid_signature?(url, params, signature, auth_token)
      when is_binary(signature) and is_binary(auth_token) and auth_token != "" do
    # Twilio only sends flat string parameters; anything nested is not theirs.
    Enum.all?(params, fn {_key, value} -> is_binary(value) end) and
      Plug.Crypto.secure_compare(signature(url, params, auth_token), signature)
  end

  def valid_signature?(_url, _params, _signature, _auth_token), do: false

  @doc "Computes the `X-Twilio-Signature` value Twilio sends for a request."
  @spec signature(String.t(), map(), String.t()) :: String.t()
  def signature(url, params, auth_token) do
    payload =
      params
      |> Enum.sort_by(fn {key, _value} -> key end)
      |> Enum.reduce(url, fn {key, value}, acc -> acc <> key <> to_string(value) end)

    :crypto.mac(:hmac, :sha, auth_token, payload) |> Base.encode64()
  end

  @doc """
  The public base URL Twilio calls (`:webhook_base_url`), needed to verify
  signatures behind a proxy or tunnel; `nil` when not configured.
  """
  @spec webhook_base_url() :: String.t() | nil
  def webhook_base_url, do: Keyword.get(config(), :webhook_base_url)

  @doc "The configured auth token, used to validate inbound webhooks."
  @spec auth_token() :: String.t() | nil
  def auth_token, do: Keyword.get(config(), :auth_token)

  @doc """
  Sends `body` to the WhatsApp address `to` (for example
  `"whatsapp:+5215512345678"`). Returns the Twilio message sid.
  """
  @spec send_whatsapp(String.t(), String.t()) ::
          {:ok, String.t()} | {:error, :not_configured | {:http, integer(), term()} | term()}
  def send_whatsapp(to, body) do
    config = config()

    with {:ok, sid} <- fetch(config, :account_sid),
         {:ok, token} <- fetch(config, :auth_token),
         {:ok, from} <- fetch(config, :whatsapp_from) do
      [
        method: :post,
        base_url: Keyword.get(config, :base_url, @default_base_url),
        url: "/2010-04-01/Accounts/#{sid}/Messages.json",
        auth: {:basic, "#{sid}:#{token}"},
        form: [From: from, To: to, Body: body]
      ]
      |> Keyword.merge(Keyword.get(config, :req_options, []))
      |> Req.request()
      |> handle_response()
    end
  end

  @doc """
  Downloads inbound media (a voice note, for example) with the API
  credentials and returns its bytes.

  The URL comes from a webhook parameter, so the credentials are only sent
  to an `https` URL on one of the `:media_hosts` (a look-alike host, a plain
  `http` URL or one with user info gets `:media_url_rejected` and no request).
  Twilio redirects the media to its storage; `Req` drops the credentials when
  a redirect leaves the original host. The body is read in chunks and the
  download stops with `:too_large` once it passes `max_bytes`.

  Errors: `:media_url_rejected`, `:not_configured`, `:too_large`,
  `:rate_limited` (429), `:unavailable` (5xx, timeouts, transport errors) and
  `{:rejected, status}` (any other status). Reasons never carry the URL.
  """
  @spec download_media(String.t() | nil, pos_integer()) ::
          {:ok, binary()}
          | {:error,
             :media_url_rejected
             | :not_configured
             | :too_large
             | :rate_limited
             | :unavailable
             | {:rejected, integer()}}
  def download_media(url, max_bytes) do
    config = config()

    with :ok <- check_media_url(url, config),
         {:ok, sid} <- fetch(config, :account_sid),
         {:ok, token} <- fetch(config, :auth_token) do
      [
        method: :get,
        url: url,
        auth: {:basic, "#{sid}:#{token}"},
        retry: false,
        into: &collect_chunk(&1, &2, max_bytes)
      ]
      |> Keyword.merge(Keyword.get(config, :req_options, []))
      |> Req.request()
      |> handle_media_response()
    end
  end

  defp check_media_url(url, config) when is_binary(url) do
    hosts = Keyword.get(config, :media_hosts, @default_media_hosts)

    case URI.parse(url) do
      %URI{scheme: "https", host: host, userinfo: nil} when is_binary(host) ->
        if host in hosts, do: :ok, else: {:error, :media_url_rejected}

      _ ->
        {:error, :media_url_rejected}
    end
  end

  defp check_media_url(_url, _config), do: {:error, :media_url_rejected}

  defp collect_chunk({:data, chunk}, {request, response}, max_bytes) do
    size = Req.Response.get_private(response, :media_size, 0) + byte_size(chunk)

    if size > max_bytes do
      {:halt, {request, Req.Response.put_private(response, :media_too_large, true)}}
    else
      parts = Req.Response.get_private(response, :media_parts, [])

      response =
        response
        |> Req.Response.put_private(:media_size, size)
        |> Req.Response.put_private(:media_parts, [chunk | parts])

      {:cont, {request, response}}
    end
  end

  defp handle_media_response({:ok, %Req.Response{} = response}) do
    cond do
      Req.Response.get_private(response, :media_too_large, false) ->
        {:error, :too_large}

      response.status in 200..299 ->
        {:ok,
         response
         |> Req.Response.get_private(:media_parts, [])
         |> Enum.reverse()
         |> IO.iodata_to_binary()}

      response.status == 429 ->
        {:error, :rate_limited}

      response.status >= 500 ->
        {:error, :unavailable}

      true ->
        {:error, {:rejected, response.status}}
    end
  end

  defp handle_media_response({:error, _exception}), do: {:error, :unavailable}

  defp handle_response({:ok, %Req.Response{status: status, body: %{"sid" => sid}}})
       when status in 200..299,
       do: {:ok, sid}

  defp handle_response({:ok, %Req.Response{status: status, body: body}}),
    do: {:error, {:http, status, body}}

  defp handle_response({:error, reason}), do: {:error, reason}

  defp fetch(config, key) do
    case Keyword.get(config, key) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, :not_configured}
    end
  end

  defp config, do: Application.get_env(:fullstack, __MODULE__, [])
end
