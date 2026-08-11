defmodule OpenChat.IosSdkContractTest do
  @moduledoc """
  The response shapes the CometChat iOS SDK will not tolerate.

  Every bug guarded here has the same shape: a field the JS SDK ignores and the
  Swift SDK force unwraps or parses strictly. That asymmetry is why they all
  survived — a web client keeps working perfectly and hides them.

  Two of them are not degraded features but crashes. The SDK force unwraps
  fields while decoding the login response, so a missing key is a SIGTRAP
  inside `CometChat.loginCallToServerWith`, raised on a URLSession completion
  queue before the login callback can fire. From the app it looks like login
  hangs forever.

  When re-testing any of this by hand, use a CLEAN device: the SDK caches
  settings in the keychain and the keychain survives an app uninstall, so a
  stale cache will happily mask a fix or a regression.
  """
  use ExUnit.Case, async: true

  alias OpenChat.Config
  alias OpenChat.Store.AuthTokens

  test "every advertised extension carries the keys the iOS SDK unwraps" do
    extensions = Config.settings()["extensions"]

    assert is_list(extensions)
    refute extensions == [], "an empty list is safe, but then say so deliberately"

    for extension <- extensions do
      assert Map.has_key?(extension, "enabled"),
             "extension #{inspect(extension["id"])} has no \"enabled\" — this crashes iOS login"

      assert is_boolean(extension["enabled"])
      assert Map.has_key?(extension, "id")
      assert Map.has_key?(extension, "name")
    end
  end

  test "login response does not carry wsChannel" do
    # The SDK traps on this value while decoding the login response. Nothing of
    # ours reads it — the JS SDK ignores it and the socket channel is assigned
    # server-side at WS auth — and clean-device bisection proved absence is the
    # safe shape (present = dead before the login callback, absent = LOGIN OK).
    {:ok, _} = OpenChat.Store.upsert_user(%{"uid" => "contract-ios", "name" => "Contract"})
    {:ok, me} = OpenChat.Store.me("uid:contract-ios")

    refute Map.has_key?(me, "wsChannel"),
           "wsChannel is back in the login response — this crashes iOS login on a clean device"
  end

  test "settings carry the transport keys the SDK needs to dial the socket" do
    settings = Config.settings()

    for key <- ~w(CHAT_HOST CHAT_WSS_PORT CHAT_WS_PORT CHAT_USE_SSL CHAT_API_VERSION) do
      assert Map.has_key?(settings, key), "missing #{key}"
    end

    # The port must stay a string. Decoding it as an integer is a plausible
    # "cleanup" that makes the whole settings payload fail to parse.
    assert is_binary(settings["CHAT_WSS_PORT"])
  end

  test "CHAT_HOST carries no port or path, or the socket URL is malformed" do
    # The SDK builds wss://<CHAT_HOST>:<CHAT_WSS_PORT>. A host carrying a port
    # or an API-version path yields wss://host:4443:4443 or wss://host/v3.0:443,
    # neither of which is a URL — the client force-unwraps nil and dies.
    host = Config.settings()["CHAT_HOST"]

    refute String.contains?(host, ":"), "CHAT_HOST must not carry a port"
    refute String.contains?(host, "/"), "CHAT_HOST must not carry a path"
  end

  test "the login JWT is structurally decodable" do
    # The header segment used to be the literal string "local" — 5 characters,
    # and a base64 segment can never be 1 more than a multiple of 4, so the
    # token could not be decoded by anything that tried. The iOS SDK decodes it,
    # gets nil, and per its own log line ("jwtToken found nil calling
    # disconnect") tears the socket down BEFORE dialling: zero WebSocket
    # attempts while every REST call succeeds.
    jwt = AuthTokens.local_jwt("alice", "uid:alice")
    assert [header, payload, _signature] = String.split(jwt, ".", parts: 3)

    assert {:ok, header_json} = Base.url_decode64(header, padding: false)
    assert %{"alg" => _, "typ" => "JWT"} = Jason.decode!(header_json)

    assert {:ok, payload_json} = Base.url_decode64(payload, padding: false)
    assert %{"uid" => "alice", "token" => "uid:alice"} = Jason.decode!(payload_json)

    # Every segment must be valid base64url — that is what "decodable" means to
    # a strict client.
    for segment <- String.split(jwt, ".") do
      assert rem(String.length(segment), 4) != 1,
             "segment #{segment} has an impossible base64 length"
    end
  end

  test "tokens minted before the JWT header fix still authenticate" do
    # Those are in clients' hands right now; rejecting them signs everyone out.
    jwt = AuthTokens.local_jwt("alice", "uid:alice")
    [_header, payload, signature] = String.split(jwt, ".", parts: 3)

    assert {:ok, "uid:alice"} = AuthTokens.local_jwt_token(jwt)
    assert {:ok, "uid:alice"} = AuthTokens.local_jwt_token("local.#{payload}.#{signature}")
    # An arbitrary header is still not a free pass.
    assert :error = AuthTokens.local_jwt_token("bogus.#{payload}.#{signature}")
  end

  test "a JWT that fails verification is not retried as an opaque token" do
    # Otherwise a tampered or stale-secret credential could match a real stored
    # token by string equality. Both header spellings must be covered.
    jwt = AuthTokens.local_jwt("alice", "uid:alice")
    [header, payload, _signature] = String.split(jwt, ".", parts: 3)

    assert AuthTokens.lookup_tokens("#{header}.#{payload}.not-the-signature") == []
    assert AuthTokens.lookup_tokens("local.#{payload}.not-the-signature") == []
  end

  test "the JWT shape test recognises both headers" do
    jwt = AuthTokens.local_jwt("alice", "uid:alice")
    [header, payload, signature] = String.split(jwt, ".", parts: 3)

    assert AuthTokens.local_jwt_shaped?(jwt)
    assert AuthTokens.local_jwt_shaped?("local.#{payload}.#{signature}")
    refute AuthTokens.local_jwt_shaped?("uid:alice")
    refute AuthTokens.local_jwt_shaped?("#{header}")
  end
end
