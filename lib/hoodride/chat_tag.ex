defmodule Hoodride.ChatTag do
  @moduledoc """
  The server's mark on each chat message it passes along, so a report can
  carry the chat and the server can tell it's real (owner, 2026-12-16).
  Message franking, as Messenger's (Grubbs, Lu, Ristenpart, CRYPTO 2017) —
  simpler here: the server sees the text, so it marks it itself.

  The tag: HMAC-SHA256 over the message's server id, its sender, its
  recipient, its server time and its text, with a key made from
  `secret_key_base` for this use alone (Plug.Crypto.KeyGenerator, its own
  salt — the way Phoenix makes its cookie keys). Never kept on the server:
  made again the same way whenever the message is sent out, and checked by
  making it again. A text, time, sender or recipient changed: it doesn't
  match. A new `secret_key_base`: older tags don't match (as every
  sign-in).
  """

  @salt "hoodride chat report tag v1"

  @doc "The tag of message `id` from `from` to `to` at `ts` (seconds), `text`."
  def tag(id, from, to, ts, text)
      when is_integer(id) and is_integer(from) and is_integer(to) and is_integer(ts) and
             is_binary(text) do
    # (the text last: the numbers before it can't contain ":", so no two
    # messages read the same)
    :crypto.mac(:hmac, :sha256, key(), "#{id}:#{from}:#{to}:#{ts}:" <> text)
    |> Base.url_encode64(padding: false)
  end

  @doc "Whether `tag` is this message's (a timing-safe compare)."
  def valid?(tag, id, from, to, ts, text)
      when is_binary(tag) and is_integer(id) and is_integer(from) and is_integer(to) and
             is_integer(ts) and is_binary(text),
      do: Plug.Crypto.secure_compare(tag, tag(id, from, to, ts, text))

  def valid?(_tag, _id, _from, _to, _ts, _text), do: false

  # (made once per secret: a test or a restart with another secret gets its
  # own — the secret's hash is part of the cache's name)
  defp key do
    secret = HoodrideWeb.Endpoint.config(:secret_key_base)
    name = {__MODULE__, :crypto.hash(:sha256, secret)}

    case :persistent_term.get(name, nil) do
      nil ->
        k = Plug.Crypto.KeyGenerator.generate(secret, @salt, length: 32)
        :persistent_term.put(name, k)
        k

      k ->
        k
    end
  end
end
