defmodule OpenChatWeb.ApiVersionPrefixTest do
  @moduledoc """
  The CometChat iOS SDK prepends `chatAPIVersion` to message calls while using
  the configured host verbatim for login. With a host that already carries the
  version, those arrive as `/v3.0/v3.0/users/.../messages` and 404 — after
  which the SDK's fetch callback never fires and the client hangs.
  """
  use OpenChat.HttpCase, async: false

  setup do
    OpenChat.Store.reset!()
    :ok
  end

  test "a doubled API-version prefix resolves to the same route" do
    {:ok, _} = OpenChat.Store.upsert_user(%{"uid" => "dbl", "name" => "Dbl"})

    single = auth_conn(:get, "/v3.0/users/dbl", %{}, "uid:alice")
    doubled = auth_conn(:get, "/v3.0/v3.0/users/dbl", %{}, "uid:alice")

    assert single.status == 200
    assert doubled.status == 200
    assert json(doubled)["data"]["uid"] == "dbl"
  end

  test "the /v3 prefix doubles the same way, and a single prefix is untouched" do
    {:ok, _} = OpenChat.Store.upsert_user(%{"uid" => "dbl2", "name" => "Dbl2"})

    assert auth_conn(:get, "/v3/v3/users/dbl2", %{}, "uid:alice").status == 200
    # Idempotent: collapsing must not disturb a well-formed path.
    assert auth_conn(:get, "/v3.0/users/dbl2", %{}, "uid:alice").status == 200
    assert auth_conn(:get, "/v3/users/dbl2", %{}, "uid:alice").status == 200
  end

  test "a tripled prefix is still not a route" do
    # Collapsing exactly one duplicate is the contract; anything else is a
    # genuinely wrong path and should stay a 404 rather than being papered over.
    {:ok, _} = OpenChat.Store.upsert_user(%{"uid" => "dbl3", "name" => "Dbl3"})

    assert auth_conn(:get, "/v3.0/v3.0/v3.0/users/dbl3", %{}, "uid:alice").status == 404
  end
end
