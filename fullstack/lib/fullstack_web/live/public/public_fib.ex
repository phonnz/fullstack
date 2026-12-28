defmodule FullstackWeb.Public.FibonacciLive.Index do
  use FullstackWeb, :live_view
  alias Fullstack.Algos.FastFib
  alias Fullstack.Servers.Fibonacci.Fibonacci

  @max_n 1000

  @impl true
  def mount(_params, _session, socket) do
    Process.flag(:trap_exit, true)

    socket =
      socket
      |> assign(:messages, [])
      |> assign(:memo_messages, [])
      |> assign(:task, nil)
      |> assign(:task_m, nil)
      |> assign(:fast_fib, "")
      |> assign(:form, to_form(%{}))

    {:ok, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <h1 class="text-2xl font-bold">Fibonacci</h1>
    <.form
      for={@form}
      id="fib_form"
      phx-submit="compute"
      class="flex flex-wrap items-center grid grid-cols-6 gap-2"
    >
      <.input
        type="text"
        name="value"
        field={@form[:value]}
        value="3"
        required={true}
        placeholder="number"
        class="px-10 py-3 w-full "
        autocomplete="off"
        phx-debounce="500"
      />

      <button
        :if={is_nil(@task)}
        type="submit"
        name="option"
        value="simple"
        class="span-col-1 btn font-medium text-sm mb-2 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 btn-primary focus-visible:outline-primary me-2 col-span-full sm:col-span-1"
      >
        Simple
      </button>
      <button
        :if={is_nil(@task)}
        type="submit"
        name="option"
        value="memoized"
        class="span-col-1 btn font-medium text-sm mb-2 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 btn-warning focus-visible:outline-warning col-span-full sm:col-span-1"
      >
        Memoized
      </button>
      <button
        :if={is_nil(@task)}
        type="submit"
        name="option"
        value="fast"
        class="span-col-1 btn font-medium text-sm mb-2 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 btn-accent focus-visible:outline-accent col-span-full sm:col-span-1"
      >
        Fast Fib
      </button>
      <button
        :if={is_nil(@task)}
        type="submit"
        name="option"
        value="both"
        phx-action="both"
        class="span-col-1 btn font-medium text-sm mb-2 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 btn-success focus-visible:outline-success col-span-full sm:col-span-1"
      >
        All
      </button>
      <button
        :if={@task || @task_m}
        type="button"
        phx-click="cancel"
        class="span-col-1 btn font-medium text-sm mb-2 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 btn-error focus-visible:outline-error me-2 col-span-full lg:col-span-1"
      >
        Cancel
      </button>
    </.form>
    <div class="grid grid-cols-3 gap-10 max-h-[150px]">
      <div class="col-span-3 lg:col-span-1 h-full  max-h-1/3">
        <h3 class="text-lg font-bold">Simple</h3>
        <span :for={message <- @messages} class="font-size-8">
          <%= if String.starts_with?(message, "=>") do %>
            <p>{message}</p>
            <br />
          <% else %>
            .
          <% end %>
        </span>
      </div>
      <div class="col-span-3 lg:col-span-1  max-h-1/3">
        <h3 class="text-lg font-bold">Memoization</h3>
        <article :for={message <- @memo_messages} class="overflow-x-auto">
          <b>{message}</b>
        </article>
      </div>
      <div class="col-span-3 lg:col-span-1 max-h-1/3 overflow-x-auto">
        <h3 class="text-lg font-bold">Fast Fib</h3>
        <b>{@fast_fib}</b>
      </div>
    </div>
    """
  end

  @impl true
  def handle_params(_params, _uri, socket) do
    {:noreply, socket}
  end

  @impl true
  def handle_info({:new_message, %{message: message}}, socket) do
    messages = socket.assigns.messages

    {:noreply, assign(socket, :messages, [message | messages])}
  end

  @impl true
  def handle_info({:new_memo_message, %{message: message}}, socket) do
    messages = socket.assigns.memo_messages

    {:noreply, assign(socket, :memo_messages, [message | messages])}
  end

  @impl true
  def handle_info({:EXIT, pid, _reason} = _args, socket) do
    socket =
      cond do
        pid == socket.assigns.task ->
          assign(socket, :task, nil)

        pid == socket.assigns.task_m ->
          assign(socket, :task_m, nil)
      end

    {:noreply, socket}
  end

  @impl true
  def handle_event("compute", %{"option" => option, "value" => value} = _params, socket)
      when option in ["simple", "both", "memoized", "fast"] and
             value not in [nil, ""] do
    case parse_n(value) do
      {:ok, _n} ->
        {:noreply, compute(option, value, socket)}

      :error ->
        {:noreply, put_flash(socket, :error, "Enter a whole number from 0 to #{@max_n}")}
    end
  end

  def handle_event("cancel", _, socket) do
    if is_pid(socket.assigns.task), do: Process.exit(socket.assigns.task, :kill)
    if is_pid(socket.assigns.task_m), do: Process.exit(socket.assigns.task_m, :kill)

    socket =
      socket
      |> assign(:task, nil)
      |> assign(:task_m, nil)
      |> put_flash(:info, "Cancelled")

    {:noreply, socket}
  end

  # Anyone can submit this form, and every algorithm here grows with n:
  # negative values never reach a base case, and large ones build huge
  # integers or deep recursion. Only whole numbers in 0..@max_n get through.
  defp parse_n(value) do
    case Integer.parse(value) do
      {n, ""} when n in 0..@max_n -> {:ok, n}
      _ -> :error
    end
  end

  defp compute(option, value, socket) do
    pid_from = self()

    case option do
      "simple" ->
        {:ok, task} =
          Task.start_link(fn ->
            Fibonacci.fib(value, pid_from)
          end)

        socket
        |> assign(:messages, [])
        |> assign(:task, task)

      "both" ->
        {:ok, task} =
          Task.start_link(fn ->
            Fibonacci.fib(value, pid_from)
          end)

        {:ok, task_m} = Task.start_link(fn -> Fibonacci.fibm(pid_from, value) end)

        socket
        |> assign(:messages, [])
        |> assign(:memo_messages, [])
        |> assign(:task, task)
        |> assign(:task_m, task_m)
        |> assign(:fast_fib, FastFib.fib(String.to_integer(value)))

      "memoized" ->
        {:ok, task_m} = Task.start_link(fn -> Fibonacci.fibm(pid_from, value) end)

        socket
        |> assign(:memo_messages, [])
        |> assign(:task_m, task_m)

      "fast" ->
        socket
        |> assign(:fast_fib, FastFib.fib(String.to_integer(value)))
    end
  end
end
