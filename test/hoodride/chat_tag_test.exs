defmodule Hoodride.ChatTagTest do
  @moduledoc """
  The server's mark on each chat message (Hoodride.ChatTag — owner,
  2026-12-16): made the same way every time, matching only the message it
  was made for, and sent out with the message everywhere it goes — live,
  waiting after a reload, and in the sender's own "sent" answer.
  """
  use Hoodride.DataCase, async: false

  alias Hoodride.{Accounts, Chat, ChatTag}

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    :ok
  end

  defp user(sub, name) do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: sub, name: name})
    u
  end

  describe "the mark" do
    test "the same message: the same mark, every time; url-safe, 43 characters" do
      a = ChatTag.tag(7, 1, 2, 1_700_000_000, "hi there")
      assert a == ChatTag.tag(7, 1, 2, 1_700_000_000, "hi there")
      assert a =~ ~r/\A[A-Za-z0-9_-]{43}\z/
      assert ChatTag.valid?(a, 7, 1, 2, 1_700_000_000, "hi there")
    end

    test "any part changed: it doesn't match" do
      tag = ChatTag.tag(7, 1, 2, 1_700_000_000, "hi there")

      for {id, from, to, ts, text} <- [
            {8, 1, 2, 1_700_000_000, "hi there"},
            {7, 3, 2, 1_700_000_000, "hi there"},
            {7, 1, 3, 1_700_000_000, "hi there"},
            # (the two people swapped: whose it is matters)
            {7, 2, 1, 1_700_000_000, "hi there"},
            {7, 1, 2, 1_700_000_001, "hi there"},
            {7, 1, 2, 1_700_000_000, "hi there!"},
            {7, 1, 2, 1_700_000_000, ""}
          ] do
        refute ChatTag.valid?(tag, id, from, to, ts, text), inspect({id, from, to, ts, text})
      end
    end

    test "no two messages read the same (the numbers can't run into the text)" do
      # "1:23:" + text vs "12:3:" + text: different people, different marks
      refute ChatTag.tag(1, 23, 4, 5, "x") == ChatTag.tag(12, 3, 4, 5, "x")
      refute ChatTag.tag(1, 2, 3, 45, "6:x") == ChatTag.tag(1, 2, 3, 456, ":x")
    end

    test "a mark that isn't one, or anything not a message: false, never a crash" do
      refute ChatTag.valid?("", 7, 1, 2, 3, "hi")
      refute ChatTag.valid?("AAAA", 7, 1, 2, 3, "hi")
      refute ChatTag.valid?(nil, 7, 1, 2, 3, "hi")
      refute ChatTag.valid?(ChatTag.tag(7, 1, 2, 3, "hi"), "7", 1, 2, 3, "hi")
      refute ChatTag.valid?(ChatTag.tag(7, 1, 2, 3, "hi"), 7, 1, 2, 3, nil)
    end

    test "made from the site's secret: another secret, another mark" do
      tag = ChatTag.tag(7, 1, 2, 3, "hi")
      config = Application.get_env(:hoodride, HoodrideWeb.Endpoint)

      try do
        Application.put_env(
          :hoodride,
          HoodrideWeb.Endpoint,
          Keyword.put(config, :secret_key_base, String.duplicate("z", 64))
        )

        HoodrideWeb.Endpoint.config_change(
          [{HoodrideWeb.Endpoint, Application.get_env(:hoodride, HoodrideWeb.Endpoint)}],
          []
        )

        refute ChatTag.tag(7, 1, 2, 3, "hi") == tag
        refute ChatTag.valid?(tag, 7, 1, 2, 3, "hi")
      after
        Application.put_env(:hoodride, HoodrideWeb.Endpoint, config)
        HoodrideWeb.Endpoint.config_change([{HoodrideWeb.Endpoint, config}], [])
      end

      assert ChatTag.tag(7, 1, 2, 3, "hi") == tag
    end
  end

  describe "sent out with every message" do
    test "live, in the sender's answer, and waiting for a reload: the same mark, the message's own" do
      ann = user("ct-ann", "Ann")
      bo = user("ct-bo", "Bo")
      Phoenix.PubSub.subscribe(Hoodride.PubSub, "user:#{bo.id}")

      {:ok, receipt} = Chat.send_message(ann, bo.id, "on my way")
      assert ChatTag.valid?(receipt.tag, receipt.id, ann.id, bo.id, receipt.ts, "on my way")

      assert_receive %Phoenix.Socket.Broadcast{event: "msg", payload: live}
      assert live.tag == receipt.tag

      assert [waiting] = Chat.waiting_for(bo.id, ann.id)
      assert waiting.tag == receipt.tag

      # (and Bo's answer: its own mark, from Bo to Ann)
      {:ok, back} = Chat.send_message(bo, ann.id, "ok")
      assert ChatTag.valid?(back.tag, back.id, bo.id, ann.id, back.ts, "ok")
      refute ChatTag.valid?(back.tag, back.id, ann.id, bo.id, back.ts, "ok")
    end

    test "a chat's opening carries the marks too" do
      ann = user("ct-ann2", "Ann")
      bo = user("ct-bo2", "Bo")
      {:ok, r} = Chat.send_message(ann, bo.id, "hello")

      {:ok, msgs} = Chat.conversation_messages(bo.id, Integer.to_string(ann.id))
      assert [%{tag: tag}] = msgs
      assert tag == r.tag
    end
  end
end
