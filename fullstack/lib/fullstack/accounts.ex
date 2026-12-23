defmodule Fullstack.Accounts do
  @moduledoc """
  The Accounts context.
  """

  import Ecto.Query, warn: false
  alias Fullstack.Repo

  alias Fullstack.Accounts.{User, UserNotifier, UserToken}

  ## Database getters

  @doc """
  Gets a user by email.

  ## Examples

      iex> get_user_by_email("foo@example.com")
      %User{}

      iex> get_user_by_email("unknown@example.com")
      nil

  """
  def get_user_by_email(email) when is_binary(email) do
    Repo.get_by(User, email: email)
  end

  @doc """
  Gets a user by email and password.

  ## Examples

      iex> get_user_by_email_and_password("foo@example.com", "correct_password")
      %User{}

      iex> get_user_by_email_and_password("foo@example.com", "invalid_password")
      nil

  """
  def get_user_by_email_and_password(email, password)
      when is_binary(email) and is_binary(password) do
    user = Repo.get_by(User, email: email)
    if User.valid_password?(user, password), do: user
  end

  @doc """
  Gets a single user.

  Raises `Ecto.NoResultsError` if the User does not exist.

  ## Examples

      iex> get_user!(123)
      %User{}

      iex> get_user!(456)
      ** (Ecto.NoResultsError)

  """
  def get_user!(id), do: Repo.get!(User, id)

  ## User registration

  @doc """
  Registers a user.

  ## Examples

      iex> register_user(%{field: value})
      {:ok, %User{}}

      iex> register_user(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def register_user(attrs) do
    %User{}
    |> User.registration_changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Registers a user created by a messaging channel. Unlike `register_user/1`
  it accepts the reserved `.invalid` placeholder emails.
  """
  def register_channel_user(attrs) do
    %User{}
    |> User.registration_changeset(attrs, allow_reserved_domain: true)
    |> Repo.insert()
  end

  @doc """
  Returns true when the given user holds the `:admin` role.

  Accepts `nil` so call sites can pass an unauthenticated `current_user`
  without a guard. `:staff` is deliberately not an admin — it exists as a
  role value but carries no privileges yet.

  ## Examples

      iex> admin?(%User{role: :admin})
      true

      iex> admin?(%User{role: :user})
      false

      iex> admin?(nil)
      false

  """
  def admin?(%User{role: :admin}), do: true
  def admin?(_user), do: false

  @doc """
  Returns true when `email` is configured as a bootstrap admin.

  The comparison is case- and whitespace-insensitive because `users.email`
  is a `citext` column: a stricter check here than the database performs
  would let `BOSS@example.com` register as a plain `:user` while still
  colliding with `boss@example.com` on the unique index.

  ## Examples

      iex> bootstrap_admin_email?("boss@example.com")
      true

      iex> bootstrap_admin_email?("someone@example.com")
      false

  """
  def bootstrap_admin_email?(email) when is_binary(email) do
    normalized = normalize_email(email)

    :fullstack
    |> Application.get_env(:bootstrap_admin_emails, [])
    |> Enum.any?(&(normalize_email(&1) == normalized))
  end

  def bootstrap_admin_email?(_email), do: false

  @doc """
  Grants the `:admin` role to every configured bootstrap admin that already
  exists and has confirmed their email, and returns `{promoted_count, nil}`.

  Unconfirmed accounts are skipped: registering an address does not prove
  control of its inbox. Idempotent: users already holding `:admin` are
  excluded, so a second run promotes nobody. A no-op when nothing is
  configured.

  Called by the `add_user_role` migration and safe to re-run from a console
  or seed script.
  """
  def promote_bootstrap_admins do
    emails = Application.get_env(:fullstack, :bootstrap_admin_emails, [])

    case Enum.map(emails, &normalize_email/1) |> Enum.reject(&(&1 == "")) do
      [] ->
        {0, nil}

      normalized ->
        User
        |> where([u], fragment("lower(?::text)", u.email) in ^normalized)
        |> where([u], u.role != :admin)
        |> where([u], not is_nil(u.confirmed_at))
        |> Repo.update_all(set: [role: :admin])
    end
  end

  defp normalize_email(email) when is_binary(email),
    do: email |> String.trim() |> String.downcase()

  defp normalize_email(_email), do: ""

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking user changes.

  ## Examples

      iex> change_user_registration(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_registration(%User{} = user, attrs \\ %{}) do
    User.registration_changeset(user, attrs, hash_password: false, validate_email: false)
  end

  ## Settings

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the user email.

  ## Examples

      iex> change_user_email(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_email(user, attrs \\ %{}) do
    User.email_changeset(user, attrs, validate_email: false)
  end

  @doc """
  Emulates that the email will change without actually changing
  it in the database.

  ## Examples

      iex> apply_user_email(user, "valid password", %{email: ...})
      {:ok, %User{}}

      iex> apply_user_email(user, "invalid password", %{email: ...})
      {:error, %Ecto.Changeset{}}

  """
  def apply_user_email(user, password, attrs) do
    user
    |> User.email_changeset(attrs)
    |> User.validate_current_password(password)
    |> Ecto.Changeset.apply_action(:update)
  end

  @doc """
  Updates the user email using the given token.

  If the token matches, the user email is updated and the token is deleted.
  The confirmed_at date is also updated to the current time.
  """
  def update_user_email(user, token) do
    context = "change:#{user.email}"

    with {:ok, query} <- UserToken.verify_change_email_token_query(token, context),
         %UserToken{sent_to: email} <- Repo.one(query),
         {:ok, _} <- Repo.transaction(user_email_multi(user, email, context)) do
      :ok
    else
      _ -> :error
    end
  end

  defp user_email_multi(user, email, context) do
    changeset =
      user
      |> User.email_changeset(%{email: email})
      |> User.confirm_changeset()

    Ecto.Multi.new()
    |> Ecto.Multi.update(:user, changeset)
    |> Ecto.Multi.delete_all(:tokens, UserToken.by_user_and_contexts_query(user, [context]))
  end

  @doc ~S"""
  Delivers the update email instructions to the given user.

  ## Examples

      iex> deliver_user_update_email_instructions(user, current_email, &url(~p"/users/settings/confirm_email/#{&1})")
      {:ok, %{to: ..., body: ...}}

  """
  def deliver_user_update_email_instructions(%User{} = user, current_email, update_email_url_fun)
      when is_function(update_email_url_fun, 1) do
    {encoded_token, user_token} = UserToken.build_email_token(user, "change:#{current_email}")

    Repo.insert!(user_token)
    UserNotifier.deliver_update_email_instructions(user, update_email_url_fun.(encoded_token))
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the user password.

  ## Examples

      iex> change_user_password(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_password(user, attrs \\ %{}) do
    User.password_changeset(user, attrs, hash_password: false)
  end

  @doc """
  Updates the user password.

  ## Examples

      iex> update_user_password(user, "valid password", %{password: ...})
      {:ok, %User{}}

      iex> update_user_password(user, "invalid password", %{password: ...})
      {:error, %Ecto.Changeset{}}

  """
  def update_user_password(user, password, attrs) do
    changeset =
      user
      |> User.password_changeset(attrs)
      |> User.validate_current_password(password)

    Ecto.Multi.new()
    |> Ecto.Multi.update(:user, changeset)
    |> Ecto.Multi.delete_all(:tokens, UserToken.by_user_and_contexts_query(user, :all))
    |> Repo.transaction()
    |> case do
      {:ok, %{user: user}} -> {:ok, user}
      {:error, :user, changeset, _} -> {:error, changeset}
    end
  end

  ## Session

  @doc """
  Generates a session token.
  """
  def generate_user_session_token(user) do
    {token, user_token} = UserToken.build_session_token(user)
    Repo.insert!(user_token)
    token
  end

  @doc """
  Gets the user with the given signed token.
  """
  def get_user_by_session_token(token) do
    {:ok, query} = UserToken.verify_session_token_query(token)
    Repo.one(query)
  end

  @doc """
  Deletes the signed token with the given context.
  """
  def delete_user_session_token(token) do
    Repo.delete_all(UserToken.by_token_and_context_query(token, "session"))
    :ok
  end

  ## Confirmation

  @doc ~S"""
  Delivers the confirmation email instructions to the given user.

  ## Examples

      iex> deliver_user_confirmation_instructions(user, &url(~p"/users/confirm/#{&1}"))
      {:ok, %{to: ..., body: ...}}

      iex> deliver_user_confirmation_instructions(confirmed_user, &url(~p"/users/confirm/#{&1}"))
      {:error, :already_confirmed}

  """
  def deliver_user_confirmation_instructions(%User{} = user, confirmation_url_fun)
      when is_function(confirmation_url_fun, 1) do
    if user.confirmed_at do
      {:error, :already_confirmed}
    else
      {encoded_token, user_token} = UserToken.build_email_token(user, "confirm")
      Repo.insert!(user_token)
      UserNotifier.deliver_confirmation_instructions(user, confirmation_url_fun.(encoded_token))
    end
  end

  @doc """
  Confirms a user by the given token.

  If the token matches, the user account is marked as confirmed
  and the token is deleted. A configured bootstrap admin email is granted
  the `:admin` role in the same transaction.
  """
  def confirm_user(token) do
    with {:ok, query} <- UserToken.verify_email_token_query(token, "confirm"),
         %User{} = user <- Repo.one(query),
         {:ok, %{user: user}} <- Repo.transaction(confirm_user_multi(user)) do
      {:ok, user}
    else
      _ -> :error
    end
  end

  # A configured bootstrap admin is promoted here, on confirmation, and not
  # at registration: only confirming proves control of the inbox, so whoever
  # registers the address first cannot claim the role. The role cannot ride
  # in on a user-facing changeset (see User.role_changeset/2).
  defp confirm_user_multi(user) do
    Ecto.Multi.new()
    |> Ecto.Multi.update(:user, confirm_changeset(user))
    |> Ecto.Multi.delete_all(:tokens, UserToken.by_user_and_contexts_query(user, ["confirm"]))
  end

  defp confirm_changeset(user) do
    changeset = User.confirm_changeset(user)

    if bootstrap_admin_email?(user.email) do
      User.role_changeset(changeset, %{role: :admin})
    else
      changeset
    end
  end

  ## Reset password

  @doc ~S"""
  Delivers the reset password email to the given user.

  ## Examples

      iex> deliver_user_reset_password_instructions(user, &url(~p"/users/reset_password/#{&1}"))
      {:ok, %{to: ..., body: ...}}

  """
  def deliver_user_reset_password_instructions(%User{} = user, reset_password_url_fun)
      when is_function(reset_password_url_fun, 1) do
    {encoded_token, user_token} = UserToken.build_email_token(user, "reset_password")
    Repo.insert!(user_token)
    UserNotifier.deliver_reset_password_instructions(user, reset_password_url_fun.(encoded_token))
  end

  @doc """
  Gets the user by reset password token.

  ## Examples

      iex> get_user_by_reset_password_token("validtoken")
      %User{}

      iex> get_user_by_reset_password_token("invalidtoken")
      nil

  """
  def get_user_by_reset_password_token(token) do
    with {:ok, query} <- UserToken.verify_email_token_query(token, "reset_password"),
         %User{} = user <- Repo.one(query) do
      user
    else
      _ -> nil
    end
  end

  ## WhatsApp login links

  @doc """
  Creates a one-time WhatsApp login token for `user` and returns its
  encoded value. Only the hash is stored; see `consume_whatsapp_login_token/1`.
  """
  def generate_whatsapp_login_token(%User{} = user) do
    {encoded_token, user_token} = UserToken.build_whatsapp_login_token(user)
    Repo.insert!(user_token)
    encoded_token
  end

  @doc """
  Returns the user of a valid WhatsApp login token without consuming it, or
  `nil`. Used to render the confirmation page, which link previews may fetch.
  """
  def get_user_by_whatsapp_login_token(token) do
    with {:ok, query} <- UserToken.verify_whatsapp_login_token_query(token),
         {_token, %User{} = user} <- Repo.one(query) do
      user
    else
      _ -> nil
    end
  end

  @doc """
  Consumes a valid WhatsApp login token and returns its user. The token is
  deleted, so a second call (even a concurrent one) returns `:error`.
  """
  def consume_whatsapp_login_token(token) do
    with {:ok, query} <- UserToken.verify_whatsapp_login_token_query(token),
         {%UserToken{id: id}, %User{} = user} <- Repo.one(query),
         {1, _} <- Repo.delete_all(from(t in UserToken, where: t.id == ^id)) do
      {:ok, user}
    else
      _ -> :error
    end
  end

  @doc """
  Resets the user password.

  ## Examples

      iex> reset_user_password(user, %{password: "new long password", password_confirmation: "new long password"})
      {:ok, %User{}}

      iex> reset_user_password(user, %{password: "valid", password_confirmation: "not the same"})
      {:error, %Ecto.Changeset{}}

  """
  def reset_user_password(user, attrs) do
    Ecto.Multi.new()
    |> Ecto.Multi.update(:user, User.password_changeset(user, attrs))
    |> Ecto.Multi.delete_all(:tokens, UserToken.by_user_and_contexts_query(user, :all))
    |> Repo.transaction()
    |> case do
      {:ok, %{user: user}} -> {:ok, user}
      {:error, :user, changeset, _} -> {:error, changeset}
    end
  end
end
