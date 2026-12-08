defmodule Fullstack.Channels.TwilioTest do
  use ExUnit.Case, async: true

  alias Fullstack.Channels.Twilio

  # Reference vector from Twilio's request validation docs and SDK tests.
  @url "https://mycompany.com/myapp.php?foo=1&bar=2"
  @params %{
    "CallSid" => "CA1234567890ABCDE",
    "Caller" => "+14158675309",
    "Digits" => "1234",
    "From" => "+14158675309",
    "To" => "+18005551212"
  }
  @signature "RSOYDt4T1cUTdK1PDd93/VVr8B8="

  describe "valid_signature?/4" do
    test "accepts the reference signature" do
      assert Twilio.valid_signature?(@url, @params, @signature, "12345")
    end

    test "rejects a tampered parameter, URL or token" do
      refute Twilio.valid_signature?(@url, %{@params | "Digits" => "9999"}, @signature, "12345")
      refute Twilio.valid_signature?(@url <> "&x=1", @params, @signature, "12345")
      refute Twilio.valid_signature?(@url, @params, @signature, "54321")
    end

    test "rejects nested parameters, which Twilio never sends, without raising" do
      params = Map.put(@params, "Nested", %{"a" => "b"})
      refute Twilio.valid_signature?(@url, params, @signature, "12345")
    end

    test "rejects a missing signature or a missing token" do
      refute Twilio.valid_signature?(@url, @params, nil, "12345")
      refute Twilio.valid_signature?(@url, @params, @signature, nil)
      refute Twilio.valid_signature?(@url, @params, @signature, "")
    end
  end

  describe "send_whatsapp/2" do
    test "posts the message to the Messages API with basic auth" do
      test_pid = self()

      Req.Test.stub(Twilio, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        [auth] = Plug.Conn.get_req_header(conn, "authorization")
        send(test_pid, {:twilio, conn.method, conn.request_path, URI.decode_query(body), auth})
        conn |> Plug.Conn.put_status(201) |> Req.Test.json(%{"sid" => "SM42"})
      end)

      assert Twilio.send_whatsapp("whatsapp:+5215512345678", "Hola") == {:ok, "SM42"}

      assert_received {:twilio, "POST", "/2010-04-01/Accounts/ACtest/Messages.json", params, auth}

      assert params == %{
               "From" => "whatsapp:+14155238886",
               "To" => "whatsapp:+5215512345678",
               "Body" => "Hola"
             }

      assert auth == "Basic " <> Base.encode64("ACtest:test_auth_token")
    end

    test "returns the status and body of a rejected request" do
      Req.Test.stub(Twilio, fn conn ->
        conn |> Plug.Conn.put_status(400) |> Req.Test.json(%{"code" => 21_211})
      end)

      assert Twilio.send_whatsapp("whatsapp:+1", "Hi") ==
               {:error, {:http, 400, %{"code" => 21_211}}}
    end
  end

  describe "download_media/2" do
    @media_url "https://api.twilio.com/2010-04-01/Accounts/ACtest/Messages/MM1/Media/ME1"

    test "downloads the bytes with basic auth" do
      test_pid = self()

      Req.Test.stub(Twilio, fn conn ->
        [auth] = Plug.Conn.get_req_header(conn, "authorization")
        send(test_pid, {:media, conn.method, conn.host, conn.request_path, auth})
        Plug.Conn.send_resp(conn, 200, <<0, 1, 2, 3>>)
      end)

      assert Twilio.download_media(@media_url, 100) == {:ok, <<0, 1, 2, 3>>}

      assert_received {:media, "GET", "api.twilio.com",
                       "/2010-04-01/Accounts/ACtest/Messages/MM1/Media/ME1", auth}

      assert auth == "Basic " <> Base.encode64("ACtest:test_auth_token")
    end

    test "does not send the credentials to the host a redirect points at" do
      test_pid = self()

      Req.Test.stub(Twilio, fn
        %{host: "api.twilio.com"} = conn ->
          conn
          |> Plug.Conn.put_resp_header("location", "https://media.example-cdn.test/file")
          |> Plug.Conn.send_resp(302, "")

        conn ->
          send(
            test_pid,
            {:redirected, conn.host, Plug.Conn.get_req_header(conn, "authorization")}
          )

          Plug.Conn.send_resp(conn, 200, "audio")
      end)

      assert Twilio.download_media(@media_url, 100) == {:ok, "audio"}
      assert_received {:redirected, "media.example-cdn.test", []}
    end

    test "refuses a body over the limit" do
      Req.Test.stub(Twilio, fn conn ->
        Plug.Conn.send_resp(conn, 200, String.duplicate("a", 11))
      end)

      assert Twilio.download_media(@media_url, 10) == {:error, :too_large}
      assert {:ok, _} = Twilio.download_media(@media_url, 11)
    end

    test "never sends the credentials to a URL that is not Twilio's" do
      Req.Test.stub(Twilio, fn _conn -> flunk("no request must be made") end)

      for url <- [
            "https://evil.example.com/media",
            "http://api.twilio.com/media",
            "https://api.twilio.com.evil.test/media",
            "https://user@evil.test/media",
            "ftp://api.twilio.com/media",
            "not a url",
            nil
          ] do
        assert Twilio.download_media(url, 100) == {:error, :media_url_rejected}
      end
    end

    test "classifies the failures" do
      for {status, expected} <- [
            {429, {:error, :rate_limited}},
            {503, {:error, :unavailable}},
            {404, {:error, {:rejected, 404}}}
          ] do
        Req.Test.stub(Twilio, fn conn -> Plug.Conn.send_resp(conn, status, "x") end)
        assert Twilio.download_media(@media_url, 100) == expected
      end

      Req.Test.stub(Twilio, fn conn -> Req.Test.transport_error(conn, :timeout) end)
      assert Twilio.download_media(@media_url, 100) == {:error, :unavailable}
    end
  end
end
