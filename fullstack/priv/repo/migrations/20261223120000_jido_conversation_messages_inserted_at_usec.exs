defmodule Fullstack.Repo.Migrations.JidoConversationMessagesInsertedAtUsec do
  use Ecto.Migration

  # Messages are listed in `inserted_at` order. With whole seconds, the user's
  # message and the assistant's reply saved in one turn share a timestamp and
  # come back in either order. Existing rows keep their whole-second values.
  def change do
    alter table(:jido_conversation_messages) do
      modify :inserted_at, :naive_datetime_usec, null: false, from: {:naive_datetime, null: false}
    end
  end
end
