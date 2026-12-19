defmodule HoodrideWeb.LightReloadTest do
  @moduledoc """
  Light reload (owner, 2026-11-08) — the server half. The app asks for the
  chat LIST (`/api/state?chats=list`) in pages. Since store and forward
  (4b, owner 2026-11-30) the history is on the phones: each chat brings
  only what WAITS for me there, in full, and `since` — where the chat
  begins, so a phone never runs an ended chat's history into a new one.
  `open_peer`: that chat on the first page, however old. One chat's waiting
  messages: `GET /api/chat?peer=` (a chat opened before its page came),
  your own chats only, with its own budget. Without `chats=list`: every
  chat, no pages (older app copies, mid-deploy).
  """
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Chat}

  setup do
    # (budgets and chats are per account, and ids repeat between tests)
    Hoodride.TestHelpers.scrub_live_state()
    :ok
  end

  defp user(key) do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "dev", provider_id: key, name: key})
    :ok = Accounts.agree_to_terms(u.id)
    Accounts.get_user(u.id)
  end

  defp who(u), do: %{id: u.id, name: u.name, photo: nil}

  # signed in, the Terms agreed (in the session, as after "I agree")
  defp signed_in(u) do
    session =
      Hoodride.TestHelpers.session_for(u.id) |> Map.put("terms_version", Hoodride.Terms.version())

    init_test_session(build_conn(), session)
  end

  defp say(from, to, text), do: {:ok, _} = Chat.send_message(who(from), to.id, text)

  defp list(u, extra \\ ""),
    do: json_response(get(signed_in(u), "/api/state?chats=list" <> extra), 200)

  defp chat(u, peer), do: get(signed_in(u), "/api/chat?peer=" <> peer)

  defp by_peer(body, u), do: Enum.find(body["conversations"], &(&1["peer"]["id"] == u.id))

  # how many database queries `fun` makes (Ecto's telemetry)
  defp queries(fun) do
    me = self()
    id = {__MODULE__, make_ref()}

    :telemetry.attach(
      id,
      [:hoodride, :repo, :query],
      fn _, _, meta, _ -> send(me, {:q, meta.query}) end,
      nil
    )

    try do
      result = fun.()
      {result, collect([])}
    after
      :telemetry.detach(id)
    end
  end

  defp collect(acc) do
    receive do
      {:q, q} -> collect([q | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  describe "the chat list (chats=list)" do
    # (store and forward, 4b, owner 2026-11-30: the history is on the
    # phones — each chat brings what WAITS for me there, in full, at once:
    # at most a chat's box, and my phone confirms it ("got"))
    test "each chat with what waits for me there, oldest first, and where the chat begins" do
      me = user("lr-me")
      ann = user("lr-ann")
      say(ann, me, "hi there")
      say(me, ann, "on my way")
      say(ann, me, "great, see you")

      c = by_peer(list(me), ann)
      assert c["peer"]["name"] == "lr-ann"
      assert is_integer(c["last_activity"])
      assert [%{"text" => "hi there", "from" => f}, %{"text" => "great, see you"}] = c["messages"]
      assert f == ann.id

      assert Enum.all?(
               c["messages"],
               &(Map.keys(&1) |> Enum.sort() == ["from", "id", "tag", "text", "ts"])
             )

      # where it begins: its first message
      assert c["since"] == hd(c["messages"])["id"]
      refute Map.has_key?(c, "last") or Map.has_key?(c, "theirs")
      # (my own: on my phone, never handed back to me)
      refute Jason.encode!(list(me)) =~ "on my way"
    end

    test "my own message: not given back to me (Bo has it); a ride's chat: no message, and where it begins" do
      me = user("lr-me2")
      bo = user("lr-bo")
      cy = user("lr-cy")
      say(me, bo, "me last")
      :ok = Chat.open(me.id, cy.id)

      body = list(me)
      assert by_peer(body, bo)["messages"] == []
      assert by_peer(body, cy)["messages"] == []
      assert is_integer(by_peer(body, cy)["since"]) and by_peer(body, cy)["since"] > 0
      # (…while Bo, who hasn't got it yet, does)
      assert [%{"text" => "me last"}] = by_peer(list(bo), me)["messages"]
    end

    test "the list and /api/chat: the same waiting messages, in order, and the same start" do
      me = user("lr-me4")
      eve = user("lr-eve")
      for i <- 1..5, do: say(eve, me, "m#{i}")

      c = by_peer(list(me), eve)
      ids = Enum.map(c["messages"], & &1["id"])
      assert length(ids) == 5 and ids == Enum.sort(ids)

      body = json_response(chat(me, Integer.to_string(eve.id)), 200)
      assert Enum.map(body["messages"], & &1["id"]) == ids
      assert hd(body["messages"])["text"] == "m1"
      assert body["since"] == c["since"]
    end

    test "confirmed (\"got\"): no longer in the list nor /api/chat" do
      me = user("lr-me5")
      fay = user("lr-fay")
      say(fay, me, "one")
      say(fay, me, "two")
      [m1, _] = by_peer(list(me), fay)["messages"]
      :ok = Chat.delivered(me.id, fay.id, [m1["id"]])

      assert [%{"text" => "two"}] = by_peer(list(me), fay)["messages"]

      assert [%{"text" => "two"}] =
               json_response(chat(me, Integer.to_string(fay.id)), 200)["messages"]
    end

    test "open_peer: that chat on the first page, however old; one that isn't mine or odd: nothing extra" do
      me = user("lr-me6")
      hal = user("lr-hal")
      ivy = user("lr-ivy")
      say(hal, me, "hello")

      assert [%{"text" => "hello"}] = by_peer(list(me, "&open_peer=#{hal.id}"), hal)["messages"]

      for extra <- [
            "&open_peer=#{ivy.id}",
            "&open_peer=#{me.id}",
            "&open_peer=0#{hal.id}",
            "&open_peer=#{hal.id}abc",
            "&open_peer[]=#{hal.id}",
            "&open_peer="
          ] do
        assert [%{"peer" => %{"id" => id}}] = list(me, extra)["conversations"], extra
        assert id == hal.id
      end
    end

    test "without chats=list, or a chats value that isn't exactly \"list\": the full answer as before" do
      me = user("lr-me7")
      jo = user("lr-jo")
      say(jo, me, "full please")

      for path <- [
            "/api/state",
            "/api/state?chats=lists",
            "/api/state?chats[]=list",
            "/api/state?chats[a]=list"
          ] do
        c = by_peer(json_response(get(signed_in(me), path), 200), jo)
        assert [%{"text" => "full please"}] = c["messages"], path
      end
    end

    test "a partner whose account is gone: left out of the list (as before)" do
      me = user("lr-me8")
      kit = user("lr-kit")
      say(kit, me, "bye")
      Hoodride.Repo.query!("DELETE FROM users WHERE id = ?", [kit.id])

      assert list(me)["conversations"] == []
    end

    test "one database query for everyone the list mentions (as before)" do
      me = user("lr-me9")
      for i <- 1..4, do: say(user("lr-q#{i}"), me, "hi #{i}")

      conn = signed_in(me)
      {res, qs} = queries(fn -> get(conn, "/api/state?chats=list") end)
      assert length(json_response(res, 200)["conversations"]) == 4
      assert length(qs) == 1, inspect(qs)
    end

    test "never stored by a browser or proxy: no-store, signed out too" do
      me = user("lr-me10")

      assert get_resp_header(get(signed_in(me), "/api/state?chats=list"), "cache-control") == [
               "no-store"
             ]

      assert get_resp_header(get(signed_in(me), "/api/state"), "cache-control") == ["no-store"]
      assert get_resp_header(get(build_conn(), "/api/state"), "cache-control") == ["no-store"]
    end
  end

  describe "one chat's messages (GET /api/chat)" do
    # (store and forward, 4b: what waits for ME there — my own are on my phone)
    test "my chat: the messages waiting for me, oldest first, today's shape" do
      me = user("lr-c1")
      lu = user("lr-lu")
      say(lu, me, "one")
      say(me, lu, "two")
      say(lu, me, "three")

      res = chat(me, Integer.to_string(lu.id))
      assert get_resp_header(res, "cache-control") == ["no-store"]
      msgs = json_response(res, 200)["messages"]
      assert [%{"text" => "one", "from" => f1}, %{"text" => "three", "from" => f2}] = msgs
      assert {f1, f2} == {lu.id, lu.id}

      assert Enum.all?(
               msgs,
               &(Map.keys(&1) |> Enum.sort() == ["from", "id", "tag", "text", "ts"])
             )
    end

    test "a ride's chat with no message yet: an empty list, and where it begins" do
      me = user("lr-c2")
      mo = user("lr-mo")
      :ok = Chat.open(me.id, mo.id)

      assert json_response(chat(me, Integer.to_string(mo.id)), 200) == %{
               "messages" => [],
               "since" => Chat.since(me.id, mo.id)
             }
    end

    test "not mine, my own id, made up, missing or odd: the same 404, nothing told" do
      me = user("lr-c3")
      ned = user("lr-ned")
      ola = user("lr-ola")
      # (Ned and Ola talk; I'm not in it)
      say(ned, ola, "private")
      say(ned, me, "hi")

      for peer <- [
            Integer.to_string(ola.id),
            Integer.to_string(me.id),
            "999999",
            "0#{ned.id}",
            "#{ned.id}x",
            ""
          ] do
        res = chat(me, peer)
        assert json_response(res, 404) == %{"error" => "none"}, peer
      end

      assert json_response(get(signed_in(me), "/api/chat"), 404) == %{"error" => "none"}

      assert json_response(get(signed_in(me), "/api/chat?peer[]=#{ned.id}"), 404) == %{
               "error" => "none"
             }
    end

    test "an index row left behind by a deleted chat: 404 (the chat itself is checked)" do
      me = user("lr-c4")
      pam = user("lr-pam")
      say(pam, me, "soon gone")
      key = Chat.pair_key(me.id, pam.id)
      # (a delete removes the index first; a race can leave one row)
      :ets.delete(:chat_conversations, key)
      :ets.delete(:chat_messages, key)

      assert json_response(chat(me, Integer.to_string(pam.id)), 404) == %{"error" => "none"}
    end

    test "a partner whose account is gone: still loads (never listed — harmless)" do
      me = user("lr-c5")
      quin = user("lr-quin")
      say(quin, me, "still here")
      Hoodride.Repo.query!("DELETE FROM users WHERE id = ?", [quin.id])

      assert [%{"text" => "still here"}] =
               json_response(chat(me, Integer.to_string(quin.id)), 200)["messages"]
    end

    test "signed out: 401; the Terms not agreed: 403 terms (as the connection pass)" do
      me = user("lr-c6")

      assert json_response(get(build_conn(), "/api/chat?peer=1"), 401) == %{
               "error" => "unauthenticated"
             }

      fresh = Hoodride.TestHelpers.session_for(me.id) |> Map.put("terms_version", "1999-01-01")
      res = init_test_session(build_conn(), fresh) |> get("/api/chat?peer=1")
      assert json_response(res, 403) == %{"error" => "terms"}
    end

    test "the tab showing another account: refused (one account per tab)" do
      me = user("lr-c7")
      rex = user("lr-rex")

      res =
        signed_in(me)
        |> put_req_header("x-hood-user", Integer.to_string(rex.id))
        |> get("/api/chat?peer=1")

      assert res.status == 409
      assert get_resp_header(res, "x-hood-other-account") == ["1"]
    end

    test "no database query at all" do
      me = user("lr-c8")
      sue = user("lr-sue")
      say(sue, me, "fast")
      conn = signed_in(me)
      {res, qs} = queries(fn -> get(conn, "/api/chat?peer=#{sue.id}") end)
      assert json_response(res, 200)
      assert qs == [], inspect(qs)
    end

    test "its own budget: 61 at once, the 62nd waits — and /api/state still answers" do
      me = user("lr-c9")
      tom = user("lr-tom")
      say(tom, me, "hi")
      peer = Integer.to_string(tom.id)

      for i <- 1..61, do: assert(chat(me, peer).status == 200, "call #{i}")
      assert json_response(chat(me, peer), 429)
      assert json_response(get(signed_in(me), "/api/state?chats=list"), 200)
    end
  end
end
