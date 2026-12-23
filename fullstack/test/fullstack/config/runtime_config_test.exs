defmodule Fullstack.Config.RuntimeConfigTest do
  # Reads config/runtime.exs as production would. It mutates OS environment
  # variables for the duration of each test, so it must not run async.
  use ExUnit.Case, async: false

  @runtime_config Path.expand("../../../config/runtime.exs", __DIR__)

  # Variables the prod block raises without. The values are placeholders that
  # only have to be present; nothing connects to them.
  @required_prod_env %{
    "DATABASE_URL" => "ecto://user:pass@localhost/placeholder",
    "SECRET_KEY_BASE" => String.duplicate("a", 64),
    "SENTRY_DSN" => "https://public@example.invalid/1"
  }

  defp read_prod_config(env) do
    keys = Map.keys(@required_prod_env) ++ ["BOOTSTRAP_ADMIN_EMAILS"]
    previous = Map.new(keys, &{&1, System.get_env(&1)})

    try do
      Enum.each(keys, &System.delete_env/1)
      Enum.each(Map.merge(@required_prod_env, env), fn {k, v} -> System.put_env(k, v) end)

      Config.Reader.read!(@runtime_config, env: :prod, target: :host)
    after
      Enum.each(previous, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)
    end
  end

  describe "bootstrap_admin_emails in prod" do
    test "is empty when BOOTSTRAP_ADMIN_EMAILS is not set" do
      config = read_prod_config(%{})

      assert config[:fullstack][:bootstrap_admin_emails] == []
    end

    test "is read from BOOTSTRAP_ADMIN_EMAILS as a comma-separated list" do
      config = read_prod_config(%{"BOOTSTRAP_ADMIN_EMAILS" => " a@example.com, ,b@example.com "})

      assert config[:fullstack][:bootstrap_admin_emails] == ["a@example.com", "b@example.com"]
    end
  end
end
