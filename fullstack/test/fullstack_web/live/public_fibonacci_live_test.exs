defmodule FullstackWeb.Public.FibonacciLiveTest do
  use FullstackWeb.ConnCase

  import Phoenix.LiveViewTest

  @invalid_message "Enter a whole number from 0 to 1000"

  defp submit(view, option, value) do
    view
    |> form("#fib_form")
    |> render_submit(%{"value" => value, "option" => option})
  end

  # The memoized algorithm runs in a task that messages the LiveView, so its
  # result reaches the page asynchronously.
  defp eventually(fun, attempts \\ 50) do
    cond do
      fun.() -> true
      attempts == 0 -> false
      true -> Process.sleep(20) && eventually(fun, attempts - 1)
    end
  end

  describe "compute" do
    test "computes a value inside the range", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/fibonacci")

      refute has_element?(view, "b", ~r/^\s*55\s*$/)

      submit(view, "fast", "10")

      assert has_element?(view, "b", ~r/^\s*55\s*$/)
      refute render(view) =~ @invalid_message
    end

    test "runs the memoized task for a value inside the range", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/fibonacci")

      submit(view, "memoized", "10")

      assert eventually(fn -> render(view) =~ "=&gt; Fib for 10 = 55" end)
    end

    for {option, value} <- [
          {"memoized", "-5"},
          {"simple", "-5"},
          {"fast", "abc"},
          {"both", "1.5"},
          {"fast", "100000000"},
          {"memoized", "1001"}
        ] do
      test "rejects #{inspect(value)} for #{option} and stays alive", %{conn: conn} do
        {:ok, view, _html} = live(conn, ~p"/fibonacci")

        html = submit(view, unquote(option), unquote(value))

        assert html =~ @invalid_message
        assert Process.alive?(view.pid)
        # Nothing was started: the page still offers to compute.
        assert has_element?(view, ~s(button[value="#{unquote(option)}"]))
      end
    end
  end
end
