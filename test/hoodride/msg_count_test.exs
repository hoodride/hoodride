defmodule Hoodride.MsgCountTest do
  @moduledoc """
  A message's weighted length, as X counts a post (owner, 2026-11-22) — the
  server's count. The app's (priv/static/msgcount.js) is checked against the
  SAME fixture (test_js/msgcount.test.mjs): the two never disagree.
  """
  use ExUnit.Case, async: true

  alias Hoodride.MsgCount

  @fixture "test/fixtures/msgcount.json" |> File.read!() |> Jason.decode!()

  test "as X counts: twitter-text's own cases (links left out)" do
    assert length(@fixture["twitter_text"]) >= 14

    for c <- @fixture["twitter_text"],
        do: assert(MsgCount.count(c["text"]) == c["weight"], c["about"])
  end

  test "the same count as the app on every mixed string (the shared fixture)" do
    assert length(@fixture["mixed"]) > 3000
    bad = Enum.reject(@fixture["mixed"], &(MsgCount.count(&1["text"]) == &1["weight"]))
    assert Enum.take(bad, 5) == []
  end

  test "letters 1; CJK and the rest 2; an emoji 2, however many pieces" do
    assert MsgCount.count("hello") == 5
    assert MsgCount.count("你好") == 4
    assert MsgCount.count("👨‍👩‍👧‍👦") == 2
    assert MsgCount.count("🇺🇸") == 2
    assert MsgCount.count("é") == 1
    assert MsgCount.count("") == 0
  end

  test "glued 'emoji' longer than the longest real one: every piece counts" do
    assert MsgCount.count("🧑🏻‍❤️‍💋‍🧑🏼") == 2
    assert MsgCount.count(Enum.join(List.duplicate("😀", 30), "‍")) > 60
  end

  test "not valid UTF-8: no crash" do
    assert is_integer(MsgCount.count(<<0xFF, 0xFE, ?a>>))
  end
end
