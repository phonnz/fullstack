defmodule FullstackWeb.HomeLiveTest do
  use FullstackWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  @inc "span[phx-click=inc][phx-value-id=identified]"
  @dec "span[phx-click=dec][phx-value-id=identified]"
  @counter "p:has(> span[phx-value-id=identified])"

  # A session CSRF token of the shape Plug.CSRFProtection generates, so the
  # visitor id the page derives from it is known to the test.
  defp with_fresh_session(conn) do
    token = Base.url_encode64(:crypto.strong_rand_bytes(18))
    visitor_id = token |> String.downcase() |> String.slice(1..14)

    {Plug.Test.init_test_session(conn, %{"_csrf_token" => token}), visitor_id}
  end

  describe "identified counter" do
    test "a visitor's id never becomes an atom", %{conn: conn} do
      {conn, visitor_id} = with_fresh_session(conn)

      {:ok, view, _html} = live(conn, ~p"/")
      view |> element(@inc) |> render_click()
      view |> element(@dec) |> render_click()

      assert_raise ArgumentError, fn -> String.to_existing_atom(visitor_id) end
    end

    test "still counts per visitor", %{conn: conn} do
      {conn, _visitor_id} = with_fresh_session(conn)

      {:ok, view, _html} = live(conn, ~p"/")
      assert has_element?(view, @counter, ~r/^\s*-\s*0\s*\+\s*$/)

      view |> element(@inc) |> render_click()
      view |> element(@inc) |> render_click()

      assert has_element?(view, @counter, ~r/^\s*-\s*2\s*\+\s*$/)
    end
  end

  describe "get_fib" do
    test "starts at 30 and computes it on mount", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, ~s(form[phx-submit=get_fib] input[value="30"]))
      assert render_async(view, 5_000) =~ "= 832040"
    end

    for value <- ["-5", "abc", "36", "49"] do
      test "answers #{inspect(value)} with the range message instead of computing",
           %{conn: conn} do
        {:ok, view, _html} = live(conn, ~p"/")

        view
        |> element("form[phx-submit=get_fib]")
        |> render_submit(%{"from" => unquote(value)})

        assert render_async(view, 1_000) =~ "Only values from 0 to 35"
        assert Process.alive?(view.pid)
      end
    end

    test "still computes a value inside the range", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      view
      |> element("form[phx-submit=get_fib]")
      |> render_submit(%{"from" => "10"})

      assert render_async(view, 1_000) =~ "= 55"
    end

    test "still computes the top of the range", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      view
      |> element("form[phx-submit=get_fib]")
      |> render_submit(%{"from" => "35"})

      assert render_async(view, 5_000) =~ "= 9227465"
    end
  end
end
