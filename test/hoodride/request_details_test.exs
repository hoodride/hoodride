defmodule Hoodride.RequestDetailsTest do
  @moduledoc """
  A request's details (owner, 2026-12-04): where to pick up (optional — the
  app sends the rider's own spot when they don't choose one), where to (a
  pin and/or a typed address: required), a note (100, counted as X counts)
  and an amount (optional; empty or 0 is a free ride; no price cap — only
  a sane number). Before Accept the driver gets only areas (the ~170 m
  blocks), the trip's rough length, the note and the amount; typed
  addresses and exact pins only once they accept.
  """
  use ExUnit.Case, async: true

  alias Hoodride.RequestDetails, as: D

  @pickup %{"lat" => 40.7154, "lng" => -74.0086, "spot" => "892a1072c63ffff", "chosen" => false}
  @dest %{"lat" => 40.7484, "lng" => -73.9857, "spot" => "892a100d2c3ffff"}

  defp ok(extra \\ %{}),
    do: Map.merge(%{"pickup" => @pickup, "dest" => @dest, "dest_text" => "Riverside Mall"}, extra)

  test "a full request: tidied and kept" do
    assert {:ok, d} =
             D.clean(
               ok(%{
                 "pickup_text" => "  12 Elm St,\nside door ",
                 "dest_text" => "Riverside Mall",
                 "note" => "2 bags",
                 "amount" => 10
               })
             )

    assert d.pickup == %{
             lat: 40.7154,
             lng: -74.0086,
             spot: "892a1072c63ffff",
             chosen: false,
             live: false
           }

    assert d.dest == %{lat: 40.7484, lng: -73.9857, spot: "892a100d2c3ffff"}
    assert d.pickup_text == "12 Elm St, side door"
    assert d.dest_text == "Riverside Mall"
    assert d.note == "2 bags"
    assert d.amount == 10
  end

  # (owner, 2026-12-04: the destination's address is required — a pin
  # alone gave the driver only a distance, never where)
  test "the destination's address is required; its pin is optional" do
    assert {:error, :no_destination} = D.clean(%{"pickup" => @pickup})
    assert {:error, :no_destination} = D.clean(%{"pickup" => @pickup, "dest" => @dest})

    assert {:ok, %{dest: nil, dest_text: "Riverside Mall"}} =
             D.clean(%{"pickup" => @pickup, "dest_text" => "Riverside Mall"})

    assert {:ok, %{dest: %{}, dest_text: "Riverside Mall"}} =
             D.clean(%{"pickup" => @pickup, "dest" => @dest, "dest_text" => "Riverside Mall"})

    # (only spaces is no address)
    assert {:error, :no_destination} = D.clean(%{"pickup" => @pickup, "dest_text" => "   "})
  end

  test "an amount: empty, 0 or positive with cents — never negative, never absurd" do
    assert {:ok, %{amount: nil}} = D.clean(ok())
    assert {:ok, %{amount: nil}} = D.clean(ok(%{"amount" => nil}))
    assert {:ok, %{amount: 0}} = D.clean(ok(%{"amount" => 0}))
    assert {:ok, %{amount: 7.5}} = D.clean(ok(%{"amount" => 7.5}))
    assert {:ok, %{amount: 9_999_999}} = D.clean(ok(%{"amount" => 9_999_999}))

    # (round Z3 review, 2026-12-06) past the cents by a hair: a crafted
    # 1.0e-9 read as a paid "$0.00", not a free ride
    assert {:ok, %{amount: 9_999_998.99}} = D.clean(ok(%{"amount" => 9_999_998.99}))
    assert {:ok, %{amount: 0.07}} = D.clean(ok(%{"amount" => 0.07}))

    for bad <- [-1, 1.005, 10_000_000, "10", :nan, true, 1.0e-9, 10.000000001, 0.001] do
      assert {:error, :bad_amount} = D.clean(ok(%{"amount" => bad})), inspect(bad)
    end
  end

  test "the note and the typed addresses: at most 100, counted as X counts (CJK and emoji 2)" do
    assert {:ok, _} = D.clean(ok(%{"note" => String.duplicate("a", 100)}))
    assert {:error, :too_long} = D.clean(ok(%{"note" => String.duplicate("a", 101)}))
    assert {:ok, _} = D.clean(ok(%{"note" => String.duplicate("字", 50)}))
    assert {:error, :too_long} = D.clean(ok(%{"note" => String.duplicate("字", 51)}))
    assert {:error, :too_long} = D.clean(ok(%{"dest_text" => String.duplicate("a", 101)}))
    assert {:error, :too_long} = D.clean(ok(%{"pickup_text" => String.duplicate("a", 101)}))
    # empty: none
    assert {:ok, %{note: nil, pickup_text: nil}} =
             D.clean(ok(%{"note" => "  ", "pickup_text" => ""}))
  end

  test "places: real coordinates and a block id, or refused" do
    for bad <- [
          %{"lat" => 91, "lng" => 0, "spot" => "892a1072c63ffff"},
          %{"lat" => 0, "lng" => 181, "spot" => "892a1072c63ffff"},
          %{"lat" => "40", "lng" => 0, "spot" => "892a1072c63ffff"},
          %{"lat" => 40.7, "lng" => -74.0, "spot" => "not-a-cell"},
          %{"lat" => 40.7, "lng" => -74.0}
        ] do
      assert {:error, :bad_place} = D.clean(%{"pickup" => @pickup, "dest" => bad}), inspect(bad)
      assert {:error, :bad_place} = D.clean(%{"pickup" => bad, "dest" => @dest}), inspect(bad)
    end

    assert {:error, :bad_place} = D.clean(%{"dest" => @dest})
  end

  # (owner, 2026-12-04: the typed addresses too — the rider wrote them for
  # the driver they chose; the exact points only with the Accept)
  test "before Accept: the typed addresses, areas, a rough length, the note and amount — no exact point" do
    {:ok, d} =
      D.clean(
        ok(%{
          "pickup_text" => "12 Elm St",
          "dest_text" => "My home, 4 Oak Ave",
          "note" => "2 bags",
          "amount" => 10
        })
      )

    p = D.preview(d)

    assert p == %{
             pickup_spot: "892a1072c63ffff",
             dest_spot: "892a100d2c3ffff",
             trip_m: p.trip_m,
             pickup_text: "12 Elm St",
             dest_text: "My home, 4 Oak Ave",
             note: "2 bags",
             amount: 10
           }

    # ~4.1 km in a straight line, rounded to 100 m
    assert p.trip_m in 4000..4300
    assert rem(p.trip_m, 100) == 0
    refute inspect(p) =~ "40.7154"
    refute inspect(p) =~ "40.7484"
  end

  # (round AS3 review, 2026-12-07) "Current location" sends her EXACT live
  # point — the trip's length before Accept is measured from her BLOCK's
  # middle (`area`), never the point: rounded to 100 m from a known
  # destination, it narrowed her down inside her block
  test "Current location: the length before Accept is from her block's middle, never her point" do
    here = fn lat, lng ->
      %{
        "lat" => lat,
        "lng" => lng,
        "spot" => "892a1072c63ffff",
        "chosen" => false,
        "live" => true,
        "area" => %{"lat" => 40.7154, "lng" => -74.0086}
      }
    end

    {:ok, a} = D.clean(ok(%{"pickup" => here.(40.71610, -74.00950)}))
    {:ok, b} = D.clean(ok(%{"pickup" => here.(40.71470, -74.00770)}))
    assert D.preview(a).trip_m == D.preview(b).trip_m
    {:ok, c} = D.clean(ok())
    assert D.preview(a).trip_m == D.preview(c).trip_m, "as from the block's middle"
    # …and the area is never served: not before Accept, not after
    refute inspect(D.preview(a)) =~ "40.7161"
    refute Map.has_key?(D.exact(a).pickup, :area)
    assert D.exact(a).pickup == %{lat: 40.7161, lng: -74.0095, chosen: false, live: true}
  end

  test "Current location's area that isn't a place: refused" do
    bad =
      Map.merge(@pickup, %{
        "chosen" => false,
        "live" => true,
        "area" => %{"lat" => 91, "lng" => 0}
      })

    assert D.clean(ok(%{"pickup" => bad})) == {:error, :bad_place}
  end

  test "after Accept: everything as the rider sent it" do
    {:ok, d} = D.clean(ok(%{"pickup_text" => "12 Elm St", "note" => "2 bags"}))
    e = D.exact(d)
    assert e.pickup == %{lat: 40.7154, lng: -74.0086, chosen: false, live: false}
    assert e.dest == %{lat: 40.7484, lng: -73.9857}
    assert e.pickup_text == "12 Elm St"
    assert e.note == "2 bags"
  end

  # (full review, 2026-12-04) the joiners real text needs are kept: the
  # zero-width joiner makes 👨+👩+👧 one family (the app counts it as one
  # emoji — the server split it and refused what the app allowed), the
  # non-joiner spells Persian and Indic words. Other invisible marks — a
  # direction override — still go
  test "joiners kept: an emoji family is one, a Persian address unchanged; an override still dropped" do
    family = String.duplicate("👨‍👩‍👧", 20) <> String.duplicate("a", 20)
    assert {:ok, %{note: ^family}} = D.clean(ok(%{"note" => family}))

    persian = "خیابان می‌روم"
    assert {:ok, %{dest_text: ^persian}} = D.clean(ok(%{"dest_text" => persian}))

    assert {:ok, %{note: "abc"}} = D.clean(ok(%{"note" => "a\u202Eb\u2066c"}))
  end

  # (round D4 review, 2026-12-05) chat's own limits for text that piles up
  # over the screen: more than 30 marks stacked in a row, or one character
  # over 100 bytes — a stranger could send it to a driver before Accept
  test "stacked marks refused, as in chat" do
    stacked = "a" <> String.duplicate("́", 31)
    assert {:error, :stacked_marks} = D.clean(ok(%{"note" => stacked}))
    assert {:error, :stacked_marks} = D.clean(ok(%{"dest_text" => stacked}))
    # (30 is fine — as in chat)
    assert {:ok, _} = D.clean(ok(%{"note" => "a" <> String.duplicate("́", 30)}))
  end

  # (full review round 3, 2026-12-04) the Scotland, England and Wales flags
  # are a black flag and invisible "tag" letters (UTS #51 emoji tag
  # sequences): dropped, the driver saw a plain black flag
  test "a subdivision flag (Scotland) comes through whole" do
    scotland = "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F} x"
    assert {:ok, %{note: ^scotland}} = D.clean(ok(%{"note" => scotland}))
  end
end
