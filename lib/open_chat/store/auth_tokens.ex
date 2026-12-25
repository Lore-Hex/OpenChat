defmodule OpenChat.Store.AuthTokens do
  @moduledoc false

  alias OpenChat.{Config, Time}

  @sdk_jwt_advisory_ttl_seconds 24 * 60 * 60

  # A real base64url JWT header, not the literal marker "local". "local" is 5
  # characters, and a base64 segment can never be 1 more than a multiple of 4 —
  # so the token was structurally undecodable by anything that tried to parse
  # it. The JS SDK never looks inside and passes it around happily; the iOS SDK
  # decodes it, gets nil, and by its own log line ("jwtToken found nil calling
  # disconnect") tears the socket down BEFORE dialling. That is why a native
  # client makes zero WebSocket attempts while every REST call succeeds.
  @jwt_header Base.url_encode64(~s({"alg":"HS256","typ":"JWT"}), padding: false)

  @doc """
  True when a token CLAIMS to be one of our local JWTs, whichever header it
  carries. Callers use this to route a credential to JWT verification rather
  than treating it as an opaque token.

  A shared predicate on purpose: spelling the prefix out at each call site is
  how changing the header silently breaks the ones you forget.
  """
  def local_jwt_shaped?(token) do
    token = to_s(token)
    String.starts_with?(token, "local.") or String.starts_with?(token, @jwt_header <> ".")
  end

  def local_jwt(uid, auth_token, now \\ Time.now()) do
    payload =
      %{
        "uid" => to_s(uid),
        "token" => to_s(auth_token),
        "iat" => now,
        "exp" => now + @sdk_jwt_advisory_ttl_seconds
      }
      |> Jason.encode!()
      |> Base.url_encode64(padding: false)

    @jwt_header <> "." <> payload <> "." <> signature(payload)
  end

  def lookup_tokens(token) do
    token = to_s(token)

    token
    |> local_jwt_token()
    |> case do
      {:ok, auth_token} -> [auth_token]
      :error -> opaque_token_candidates(token)
    end
    |> Enum.reject(&blank?/1)
    |> Enum.uniq()
  end

  def local_jwt_token(token) do
    # Accept both headers: tokens minted before this change are still held by
    # clients, so rejecting them would sign everyone out. The signature covers
    # the payload in both cases — the header was never signed material, so
    # nothing about the security changes.
    with [header, payload, token_signature] when header in ["local", @jwt_header] <-
           String.split(to_s(token), ".", parts: 3),
         true <- valid_signature?(payload, token_signature),
         {:ok, json} <- Base.url_decode64(payload, padding: false),
         {:ok, %{"token" => auth_token} = payload_map} <- Jason.decode(json),
         true <- valid_expiry_claim?(payload_map),
         auth_token <- to_s(auth_token),
         false <- blank?(auth_token) do
      {:ok, auth_token}
    else
      _ -> :error
    end
  end

  def uid_token("uid:" <> uid) when uid != "", do: {:ok, uid}
  def uid_token(_token), do: :error

  # A token that CLAIMS to be one of our JWTs but failed verification must never
  # be retried as an opaque stored token — that would let a tampered or
  # stale-secret credential match a real token by string equality. This keyed on
  # the "local." prefix, so changing the header would silently reopen the
  # fallback; match on either header instead.
  defp opaque_token_candidates(token) do
    if local_jwt_shaped?(token), do: [], else: [token]
  end

  defp valid_signature?(payload, token_signature) do
    secure_compare(to_s(token_signature), signature(payload))
  end

  defp signature(payload) do
    :crypto.mac(:hmac, :sha256, Config.local_jwt_secret(), payload)
    |> Base.url_encode64(padding: false)
  end

  defp secure_compare(left, right) when byte_size(left) == byte_size(right) do
    :crypto.hash_equals(left, right)
  end

  defp secure_compare(_left, _right), do: false

  # CometChat SDKs persist this websocket credential and do not reliably
  # refresh it. Revocation of the underlying opaque token is authoritative.
  defp valid_expiry_claim?(%{"exp" => exp}), do: to_int(exp) > 0
  defp valid_expiry_claim?(_payload), do: false

  defp blank?(value), do: value in [nil, "", false]

  defp to_s(nil), do: ""
  defp to_s(value) when is_binary(value), do: value
  defp to_s(value), do: to_string(value)

  defp to_int(nil), do: 0
  defp to_int(value) when is_integer(value), do: value

  defp to_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, _rest} -> int
      :error -> 0
    end
  end

  defp to_int(value), do: value |> to_s() |> to_int()
end
