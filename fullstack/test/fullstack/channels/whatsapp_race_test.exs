defmodule Fullstack.Channels.WhatsAppRaceTest do
  # Real committed data on separate connections: the race only exists between
  # concurrent transactions, which the shared sandbox connection would
  # serialize. Everything it creates is deleted in on_exit.
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias Fullstack.Accounts.User
  alias Fullstack.Channels.{Identity, InboundMessage, WhatsApp}
  alias Fullstack.Channels.WhatsApp.InboundWorker
  alias Fullstack.JidoMarketAgents.Conversations.Record
  alias Fullstack.Repo

  @senders 15

  setup do
    senders = for n <- 1..@senders, do: "whatsapp:+5299#{String.pad_leading("#{n}", 7, "0")}"
    sids = for n <- 1..@senders, s <- ~w(a b), do: "SMRACE#{n}#{s}"

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        user_ids = from(i in Identity, where: i.external_id in ^senders, select: i.user_id)
        Repo.delete_all(from j in Oban.Job, where: j.worker == ^inspect(InboundWorker))
        Repo.delete_all(from m in InboundMessage, where: m.external_id in ^sids)
        Repo.delete_all(from r in Record, where: r.user_id in subquery(user_ids))
        Repo.delete_all(from u in User, where: u.id in subquery(user_ids))
      end)
    end)

    %{senders: senders}
  end

  test "two first messages of one new sender both succeed and share one identity",
       %{senders: senders} do
    replies =
      for {from, n} <- Enum.with_index(senders, 1) do
        for suffix <- ["a", "b"] do
          Task.async(fn ->
            # Each task gets its own committed, unsandboxed connection.
            Sandbox.unboxed_run(Repo, fn ->
              WhatsApp.receive_message(%{
                from: from,
                body: "hello",
                message_sid: "SMRACE#{n}#{suffix}"
              })
            end)
          end)
        end
        |> Task.await_many(10_000)
      end
      |> List.flatten()

    identities =
      Sandbox.unboxed_run(Repo, fn ->
        Repo.aggregate(from(i in Identity, where: i.external_id in ^senders), :count)
      end)

    assert Enum.all?(replies, &(&1 == :noreply))
    assert identities == @senders
  end
end
