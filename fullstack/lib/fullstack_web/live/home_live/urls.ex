defmodule FullstackWeb.HomeLive.Urls do
  use FullstackWeb, :live_view
  alias Fullstack.Urls

  @impl true
  def mount(params, _session, socket) do
    case Urls.find_url(params["key"]) do
      {:ok, destiny} ->
        {:ok, redirect(socket, external: destiny)}

      # Home, not the short-link listing: that page is admin-only, and "/urls"
      # itself would land back on this catch-all as an unknown key.
      {:error, :not_found} ->
        {:ok, push_navigate(socket, to: ~p"/")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <h1>redirection</h1>
    <pre>
      <%= inspect(assigns, pretty: true) %>
    </pre>

    <pre>
      defmodule  Some  do
          def code(x)   do
            x +  1
          end
        end
    </pre>
    """
  end

  @impl true
  def handle_params(_params, _uri, socket) do
    {:noreply, socket}
  end
end
