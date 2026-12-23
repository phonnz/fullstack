defmodule FullstackWeb.UrlLiveTest do
  use FullstackWeb.ConnCase

  import Phoenix.LiveViewTest
  import Fullstack.AccountsFixtures
  import Fullstack.UrlsFixtures

  @create_attrs %{origin: "some origin", destiny: "https://example.com"}
  @update_attrs %{origin: "some updated origin", destiny: "https://updated.example.com"}
  @invalid_attrs %{origin: nil, destiny: nil}

  defp create_url(_) do
    url = url_fixture()
    %{url: url}
  end

  defp log_in_admin(%{conn: conn}) do
    %{conn: log_in_user(conn, admin_fixture())}
  end

  defp management_paths(url) do
    [
      ~p"/admin/urls",
      ~p"/admin/urls/new",
      ~p"/admin/urls/#{url}/edit",
      ~p"/admin/urls/#{url}",
      ~p"/admin/urls/#{url}/show/edit"
    ]
  end

  describe "access control" do
    setup [:create_url]

    test "an anonymous visitor is redirected to log in from every management page",
         %{conn: conn, url: url} do
      for path <- management_paths(url) do
        assert {:error, {:redirect, %{to: to}}} = live(conn, path)
        assert to == ~p"/users/log_in"
      end
    end

    test "an authenticated non-admin gets a 404 on every management page",
         %{conn: conn, url: url} do
      conn = log_in_user(conn, user_fixture())

      for path <- management_paths(url) do
        assert_raise Ecto.NoResultsError, fn -> live(conn, path) end
      end
    end

    test "the former public listing no longer renders the management page", %{conn: conn} do
      # "/urls" now falls through to the short-link catch-all, which sends an
      # unknown key home instead of to a page anonymous visitors cannot open.
      assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, "/urls")
    end

    test "an anonymous visitor cannot reach the old create and edit paths",
         %{conn: conn, url: url} do
      for path <- ["/urls/new", "/urls/#{url.id}/edit", "/urls/#{url.id}/show/edit"] do
        assert get(conn, path).status == 404
      end
    end
  end

  describe "public short links" do
    test "/u/:key still redirects anyone to the destination", %{conn: conn} do
      url_fixture(origin: "promo", destiny: "https://example.com")

      conn = get(conn, ~p"/u/promo")

      assert redirected_to(conn) == "https://example.com"
    end

    test "the /:key catch-all still redirects anyone to the destination", %{conn: conn} do
      url_fixture(origin: "promo", destiny: "https://example.com")

      assert {:error, {:redirect, %{to: "https://example.com"}}} = live(conn, "/promo")
    end

    test "an unknown key on the catch-all goes home", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, "/no-such-key")
    end
  end

  describe "Index" do
    setup [:create_url, :log_in_admin]

    test "lists all urls", %{conn: conn, url: url} do
      {:ok, _index_live, html} = live(conn, ~p"/admin/urls")

      assert html =~ "Listing Ulrs"
      assert html =~ url.origin
    end

    test "saves new url", %{conn: conn} do
      {:ok, index_live, _html} = live(conn, ~p"/admin/urls")

      assert index_live |> element("a", "New Url") |> render_click() =~
               "New Url"

      assert_patch(index_live, ~p"/admin/urls/new")

      assert index_live
             |> form("#url-form", url: @invalid_attrs)
             |> render_change() =~ "can&#39;t be blank"

      assert index_live
             |> form("#url-form", url: @create_attrs)
             |> render_submit()

      assert_patch(index_live, ~p"/admin/urls")

      html = render(index_live)
      assert html =~ "Url created successfully"
      assert html =~ "some origin"
    end

    test "updates url in listing", %{conn: conn, url: url} do
      {:ok, index_live, _html} = live(conn, ~p"/admin/urls")

      assert index_live |> element("#ulrs-#{url.id} a", "Edit") |> render_click() =~
               "Edit Url"

      assert_patch(index_live, ~p"/admin/urls/#{url}/edit")

      assert index_live
             |> form("#url-form", url: @invalid_attrs)
             |> render_change() =~ "can&#39;t be blank"

      assert index_live
             |> form("#url-form", url: @update_attrs)
             |> render_submit()

      assert_patch(index_live, ~p"/admin/urls")

      html = render(index_live)
      assert html =~ "Url updated successfully"
      assert html =~ "some updated origin"
    end

    test "deletes url in listing", %{conn: conn, url: url} do
      {:ok, index_live, _html} = live(conn, ~p"/admin/urls")

      assert index_live |> element("#ulrs-#{url.id} a", "Delete") |> render_click()
      refute has_element?(index_live, "#ulrs-#{url.id}")
    end
  end

  describe "Show" do
    setup [:create_url, :log_in_admin]

    test "displays url", %{conn: conn, url: url} do
      {:ok, _show_live, html} = live(conn, ~p"/admin/urls/#{url}")

      assert html =~ "Show Url"
      assert html =~ url.origin
    end

    test "updates url within modal", %{conn: conn, url: url} do
      {:ok, show_live, _html} = live(conn, ~p"/admin/urls/#{url}")

      assert show_live |> element("a", "Edit") |> render_click() =~
               "Edit Url"

      assert_patch(show_live, ~p"/admin/urls/#{url}/show/edit")

      assert show_live
             |> form("#url-form", url: @invalid_attrs)
             |> render_change() =~ "can&#39;t be blank"

      assert show_live
             |> form("#url-form", url: @update_attrs)
             |> render_submit()

      assert_patch(show_live, ~p"/admin/urls/#{url}")

      html = render(show_live)
      assert html =~ "Url updated successfully"
      assert html =~ "some updated origin"
    end
  end
end
