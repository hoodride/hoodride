defmodule Hoodride.PaymentsTest do
  @moduledoc """
  A driver's payment methods (owner, 2026-12-02): tags as on YouTube —
  1 to 5, each 2 to 24 counted as X counts (Hoodride.MsgCount: CJK and
  emoji 2), a byte backstop, no two alike, NAMES only (no links, emails,
  handles, cashtags or phone numbers — every rider who taps the car reads
  them). The cases are shared with the app (test/fixtures/payment_tags.json,
  test_js/payments.test.mjs): the two must agree.
  """
  use ExUnit.Case, async: true

  alias Hoodride.{Limits, Payments}

  @fixture "test/fixtures/payment_tags.json" |> File.read!() |> Jason.decode!()

  test "every shared case: kept as tidied, or refused for its reason" do
    for c <- @fixture["cases"] do
      got = Payments.problem(c["tag"], c["before"] || [])

      case c do
        %{"ok" => kept} ->
          assert got == {:ok, kept}, "#{inspect(c["tag"])}: #{inspect(got)}"

        %{"problem" => why} ->
          assert got == {:error, why}, "#{inspect(c["tag"])}: #{inspect(got)}"
      end
    end
  end

  test "the limits are limits.ex's" do
    assert Payments.max_tags() == Limits.payment_tags_max()
    assert Limits.payment_tags_max() == 5
    assert Limits.payment_tag_min() == 2
    assert Limits.payment_tag_max() == 24
    assert Limits.payment_tag_bytes() == 96
  end

  describe "check/1: the whole list, as saved" do
    test "1 to 5 tags: kept tidied, in order" do
      assert Payments.check(["  Cash ", "Venmo"]) == {:ok, ["Cash", "Venmo"]}
      five = ["Free", "Cash", "Venmo", "Zelle", "Pix"]
      assert Payments.check(five) == {:ok, five}
    end

    test "none, or more than 5: refused — each for its own reason" do
      assert Payments.check([]) == {:error, :none}
      assert Payments.check(["a1", "b2", "c3", "d4", "e5", "f6"]) == {:error, :count}
    end

    test "not a list of text: refused, never a crash" do
      for bad <- [nil, "Cash", 5, %{"a" => 1}, [1], ["Cash", nil], [["Cash"]]],
          do: assert(Payments.check(bad) == {:error, :bad}, inspect(bad))
    end

    test "a refused tag: which one, and why — the rest left as they were" do
      assert Payments.check(["Cash", "venmo.com/jake", "cash"]) ==
               {:error, [{1, "contact"}, {2, "duplicate"}]}
    end
  end
end
