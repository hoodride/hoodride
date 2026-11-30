defmodule HoodrideWeb.ChatPagingTest do
  @moduledoc """
  The chat list in pages (owner, 2026-11-14). Nothing capped how many chats
  OTHER people start with you, and the light reload (`/api/state?chats=
  list`) brought every one on every app open and reconnect. Now:

    * the first page: the @page most recent chats (last activity, newest
      first), and `more` — where the next page starts, or nil;
    * `GET /api/chats?before=<more>`: the next page, the same shape. The
      cursor is "older than this chat", not "page 2": chats moving to the
      top meanwhile cause no duplicates or gaps;
    * the chat on screen (`open_peer`) always comes, in full, older or not;
    * `unread_more` (and `unread_rest`, per chat) counts what still waits
      for me in the chats NOT yet loaded — not on my phone yet, so unread
      (store and forward, 4b) — so the 💬 badge is right without them.
  """
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Chat}

  @page Hoodride.Limits.chat_page()

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    :ok
  end

  defp user(key) do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "dev", provider_id: key, name: key})
    :ok = Accounts.agree_to_terms(u.id)
    Accounts.get_user(u.id)
  end

  defp who(u), do: %{id: u.id, name: u.name, photo: nil}

  defp signed_in(u) do
    session =
      Hoodride.TestHelpers.session_for(u.id) |> Map.put("terms_version", Hoodride.Terms.version())

    init_test_session(build_conn(), session)
  end

  defp say(from, to, text), do: {:ok, _} = Chat.send_message(who(from), to.id, text)

  # this chat's last activity, `s` seconds after a fixed start (ties apart)
  defp at(a, b, s),
    do:
      true =
        :ets.update_element(:chat_conversations, Chat.pair_key(a.id, b.id), {2, 1_000_000 + s})

  defp list(u, extra \\ ""),
    do: json_response(get(signed_in(u), "/api/state?chats=list" <> extra), 200)

  defp older(u, cursor),
    do: json_response(get(signed_in(u), "/api/chats?before=" <> URI.encode_www_form(cursor)), 200)

  defp peers(body), do: Enum.map(body["conversations"], & &1["peer"]["id"])

  # `n` people each message me once; the first the quietest
  defp crowd(me, n, key) do
    for i <- 1..n do
      p = user("#{key}-#{i}")
      say(p, me, "hi #{i}")
      at(me, p, i)
      p
    end
  end

  describe "pages" do
    test "the first page: the most recent chats, newest first, and where the next starts" do
      me = user("pg-me")
      crowd = crowd(me, @page + 5, "pg")

      body = list(me)
      assert peers(body) == crowd |> Enum.reverse() |> Enum.take(@page) |> Enum.map(& &1.id)
      assert is_binary(body["more"])
    end

    test "the next page from the cursor, then no more; nothing twice, nothing missed" do
      me = user("pg2-me")
      crowd = crowd(me, @page + 5, "pg2")

      first = list(me)
      second = older(me, first["more"])
      assert second["more"] == nil
      assert peers(first) ++ peers(second) == crowd |> Enum.reverse() |> Enum.map(& &1.id)
      # as the first page's: what waits for me, and where each chat begins
      assert Enum.all?(
               second["conversations"],
               &(match?([%{"text" => "hi " <> _}], &1["messages"]) and is_integer(&1["since"]))
             )
    end

    test "a chat moving to the top meanwhile: no duplicate, no gap" do
      me = user("pg3-me")
      crowd = crowd(me, @page + 5, "pg3")

      first = list(me)
      # the quietest one writes again: now the newest — already seen on
      # page one? no: it moves to the top, which the next page never shows
      quiet = hd(crowd)
      say(quiet, me, "again")
      at(me, quiet, 10_000)

      second = older(me, first["more"])
      seen = peers(first) ++ peers(second)
      assert length(seen) == length(Enum.uniq(seen))
      # every other chat is in one page or the other
      assert MapSet.subset?(MapSet.new(Enum.map(tl(crowd), & &1.id)), MapSet.new(seen))
    end

    test "a few chats: one page, no more" do
      me = user("pg4-me")
      crowd(me, 3, "pg4")
      body = list(me)
      assert length(body["conversations"]) == 3
      assert body["more"] == nil
      assert body["unread_more"] == 0
    end

    test "the chat on screen comes in full, however old" do
      me = user("pg5-me")
      [oldest | _] = crowd(me, @page + 5, "pg5")

      body = list(me, "&open_peer=#{oldest.id}")
      c = Enum.find(body["conversations"], &(&1["peer"]["id"] == oldest.id))
      assert [%{"text" => "hi 1"}] = c["messages"]
    end

    # (review of the older chats, 2026-11-20) the chat on screen comes in
    # full — and its unread was counted AGAIN among the older chats' (the
    # app's 💬 count kept them after it was read: a phantom)
    test "the chat on screen in full: not counted again among the older chats' unread" do
      me = user("pg5b-me")
      [oldest | _] = crowd(me, @page + 5, "pg5b")

      plain = list(me)
      assert plain["unread_rest"][Integer.to_string(oldest.id)] == 1

      body = list(me, "&open_peer=#{oldest.id}")
      refute Map.has_key?(body["unread_rest"], Integer.to_string(oldest.id))
      assert body["unread_more"] == plain["unread_more"] - 1
    end

    test "a cursor that isn't one: 400" do
      me = user("pg6-me")

      for bad <- ["", "x", "1.2.3", "-1.5", "99999999999999999999999.1"] do
        conn = get(signed_in(me), "/api/chats?before=" <> URI.encode_www_form(bad))
        assert conn.status == 400, "#{inspect(bad)}: #{conn.status}"
      end

      assert get(signed_in(me), "/api/chats").status == 400
    end

    test "signed out: 401" do
      assert get(build_conn(), "/api/chats?before=1.1").status == 401
    end
  end

  # (the server's "read up to" — and its tests — removed with 4b, owner
  # 2026-11-30: the phone counts its own unread from its own history)

  describe "unread in the chats not loaded yet" do
    # (store and forward, 4b: what still waits for me is unread — it isn't
    # on my phone yet; once my phone has it ("got"), it's no longer counted)
    test "what still waits for me, in every chat after the page" do
      me = user("un-me")
      crowd = crowd(me, @page + 3, "un")
      # the 3 quietest are past the first page: 1 message each (crowd), and
      # the quietest says two more
      [quietest, second, _third | _] = crowd
      say(quietest, me, "a")
      say(quietest, me, "b")
      at(me, quietest, 1)

      body = list(me)
      refute quietest.id in peers(body)
      assert body["unread_more"] == 5
      # per chat too (owner, 2026-11-14): a chat not loaded that gets a new
      # message takes its own over — read, they go with it
      assert body["unread_rest"] == %{
               to_string(quietest.id) => 3,
               to_string(second.id) => 1,
               to_string(Enum.at(crowd, 2).id) => 1
             }

      # the second-quietest's on my phone now: 4 left
      [m] = Chat.waiting_for(me.id, second.id)

      :ok = Chat.delivered(me.id, second.id, [m.id])
      assert list(me)["unread_more"] == 4
      # (only the chats with unread)
      refute Map.has_key?(list(me)["unread_rest"], to_string(second.id))

      # and on the next page, counted after IT: nothing left beyond
      assert older(me, body["more"])["unread_more"] == 0
    end

    # (store and forward, 4b: what's on my phone but unread is counted BY
    # my phone — it needs every chat past the page: which, where each
    # begins (an ended chat's copy isn't counted), and what still waits
    # there — ids, so nothing is counted twice)
    test "every chat past the page: its partner, where it begins, what still waits there" do
      me = user("un3-me")
      crowd = crowd(me, @page + 3, "un3")
      [quietest, second, third | _] = crowd
      say(quietest, me, "a")
      at(me, quietest, 1)
      [m] = Chat.waiting_for(me.id, second.id)
      :ok = Chat.delivered(me.id, second.id, [m.id])

      body = list(me)
      rest = Map.new(body["rest"], fn [peer, since, ids] -> {peer, {since, ids}} end)
      assert Map.keys(rest) |> Enum.sort() == Enum.sort([quietest.id, second.id, third.id])
      assert rest[second.id] == {Chat.since(me.id, second.id), []}

      assert rest[quietest.id] ==
               {Chat.since(me.id, quietest.id),
                Enum.map(Chat.waiting_for(me.id, quietest.id), & &1.id)}

      assert length(elem(rest[quietest.id], 1)) == 2
      # (none on the first page)
      refute Enum.any?(peers(body), &Map.has_key?(rest, &1))
      # the next page: what's past IT — nothing
      assert older(me, body["more"])["rest"] == []
      # (the chat on screen comes on the page: not past it)
      refute Enum.any?(list(me, "&open_peer=#{quietest.id}")["rest"], &(hd(&1) == quietest.id))
    end

    test "your own messages never count" do
      me = user("un2-me")
      crowd = crowd(me, @page + 1, "un2")
      say(me, hd(crowd), "my reply")
      at(me, hd(crowd), 0)
      assert list(me)["unread_more"] == 1
    end
  end
end
