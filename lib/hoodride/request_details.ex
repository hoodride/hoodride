defmodule Hoodride.RequestDetails do
  @moduledoc """
  What a ride request carries besides who asks whom (owner, 2026-12-04):

    * `pickup` — where to meet: the rider's own spot when they don't choose
      one (`chosen: false`), or a place they picked (`chosen: true`, it
      becomes the ride's 📍 meeting pin on Accept). Required: the app asks
      for one when it has no location. Not chosen, its point is where she
      was at Send — a live GPS reading, marked `live: true` (owner,
      2026-12-07; an older app sent her block's middle: `live: false`), kept
      in both phones' Trips after Accept. With a pickup address typed and
      no pin the words are the pickup: only her block's middle is sent
      (`live: false` — owner, 2026-12-08).
    * `pickup_text`, `dest_text` — typed addresses, never looked up
      anywhere (no geocoding): read by people.
    * `dest` — a pin, optional (it gives the trip's length and "Open in
      maps"); the destination's typed address is required.
    * `note` — what the driver should know to decide ("2 bags").
    * `amount` — optional; empty or 0 is a free ride. At most
      `Limits.request_amount_max`.

  Each place comes as its exact point AND its block (the H3 area the map
  already uses for people, ~170 m — the server has no point-to-area math,
  as for the rider's `spot`). Before Accept the driver gets `preview/1`:
  the typed addresses (written for the driver they chose — owner,
  2026-12-04), the two blocks, the trip's straight-line length rounded to
  100 m, the note and the amount — never an exact point (the rider's own
  spot, taken by itself, may be their home). After Accept, `exact/1`:
  everything as sent.

  Kept in memory only, with its request — and with the ride after Accept.
  Once a request ends its details are no longer served to anyone; the row
  itself goes with the repair pass, within about six minutes (Sweeper,
  request_repair_after_ms + a sweep) — round E4 review, 2026-12-05.
  """
  alias Hoodride.{H3, Limits, MsgCount}

  # (chat's: UserChannel — Limits.message_stacked_marks / message_char_bytes)
  @stacked_marks ~r/\p{M}{#{Limits.message_stacked_marks() + 1}}/u
  @max_char_bytes Limits.message_char_bytes()

  @note_max Limits.request_note_max()
  @text_max Limits.request_place_text_max()
  @amount_max Limits.request_amount_max()

  @doc "The details as sent → `{:ok, details}` or `{:error, reason}`."
  def clean(%{} = p) do
    with {:ok, pickup} <- place(p["pickup"], true),
         {:ok, dest} <- place(p["dest"], false),
         {:ok, pickup_text} <- text(p["pickup_text"], @text_max),
         {:ok, dest_text} <- text(p["dest_text"], @text_max),
         {:ok, note} <- text(p["note"], @note_max),
         {:ok, amount} <- amount(p["amount"]) do
      cond do
        pickup == nil ->
          {:error, :bad_place}

        # (the address is required — owner, 2026-12-04: a pin alone told
        # the driver a distance, never where; the pin is optional)
        dest_text == nil ->
          {:error, :no_destination}

        true ->
          {:ok,
           %{
             pickup: pickup,
             dest: dest,
             pickup_text: pickup_text,
             dest_text: dest_text,
             note: note,
             amount: amount
           }}
      end
    end
  end

  def clean(_), do: {:error, :bad_place}

  defguardp coord(lat, lng)
            when is_number(lat) and is_number(lng) and lat >= -90 and lat <= 90 and lng >= -180 and
                   lng <= 180

  defp place(nil, _pickup?), do: {:ok, nil}

  defp place(%{"lat" => lat, "lng" => lng, "spot" => spot} = p, pickup?)
       when coord(lat, lng) and is_binary(spot) do
    # (a real block at the block size — as the rider's own spot is checked)
    if H3.resolution(spot) == H3.spot_res() and H3.areas(spot) != :error do
      base = %{lat: lat, lng: lng, spot: spot}

      cond do
        not pickup? -> {:ok, base}
        p["chosen"] == true -> {:ok, Map.put(base, :chosen, true)}
        true -> own_spot(base, p["live"] == true, p["area"])
      end
    else
      {:error, :bad_place}
    end
  end

  defp place(_, _), do: {:error, :bad_place}

  # her own spot (not chosen): `live` when its point is where she was (a
  # live reading at Send), not her block's middle. `area`: that block's
  # middle — the trip's length before Accept is measured from it, never
  # from her point (round AS3 review, 2026-12-07); an older app sent the
  # middle as the point itself, and none
  defp own_spot(base, live, nil), do: {:ok, Map.merge(base, %{chosen: false, live: live})}

  defp own_spot(base, live, %{"lat" => lat, "lng" => lng}) when coord(lat, lng),
    do: {:ok, Map.merge(base, %{chosen: false, live: live, area: %{lat: lat, lng: lng}})}

  defp own_spot(_, _, _), do: {:error, :bad_place}

  defp text(nil, _max), do: {:ok, nil}

  defp text(t, max) when is_binary(t) do
    # (a line break or tab is a space between words, not nothing: tidy
    # drops control characters)
    case t |> String.replace(~r/[\r\n\t]+/, " ") |> tidy() do
      "" ->
        {:ok, nil}

      tidy ->
        cond do
          MsgCount.count(tidy) > max or byte_size(tidy) > max * 4 ->
            {:error, :too_long}

          # chat's own limits for text piling up over the screen (round D4
          # review, 2026-12-05): marks stacked on one letter, one huge
          # character — a stranger could send it to a driver. Judged on the
          # text AS SENT, as chat does (the tidy's NFC folds one mark in)
          Regex.match?(@stacked_marks, t) or
              Enum.any?(String.graphemes(tidy), &(byte_size(&1) > @max_char_bytes)) ->
            {:error, :stacked_marks}

          true ->
            {:ok, tidy}
        end
    end
  end

  defp text(_, _), do: {:error, :too_long}

  # Payments.tidy, but the two joiners real text needs are kept: the
  # zero-width joiner (U+200D) makes 👨+👩+👧 one family — the app counts it
  # as one emoji; split here, a note the app allowed was refused — and the
  # non-joiner (U+200C) spells Persian and Indic words. Every other control
  # or format mark (a direction override, …) still goes (full review,
  # 2026-12-04)
  defp tidy(text) do
    # (and the tag letters U+E0020…E007F: the Scotland, England and Wales
    # flags are a black flag and these — UTS #51 tag sequences; dropped,
    # the driver saw a plain black flag: full review round 3)
    kept = String.replace(text, ~r/(?![\x{200C}\x{200D}\x{E0020}-\x{E007F}])[\p{Cc}\p{Cf}]/u, "")

    case :unicode.characters_to_nfc_binary(kept) do
      nfc when is_binary(nfc) -> nfc |> String.replace(~r/\s+/u, " ") |> String.trim()
      _ -> ""
    end
  end

  defp amount(nil), do: {:ok, nil}

  # whole, or with cents — what a person types
  defp amount(a) when is_integer(a) and a >= 0 and a <= @amount_max, do: {:ok, a}

  defp amount(a) when is_float(a) and a >= 0 and a <= @amount_max do
    # exactly what 0–2 decimals read as (a crafted 1.0e-9 slipped past an
    # absolute tolerance, shown as a paid "$0.00": round Z3, 2026-12-06)
    if Float.round(a, 2) == a, do: {:ok, a}, else: {:error, :bad_amount}
  end

  defp amount(_), do: {:error, :bad_amount}

  @doc "Before Accept: the typed addresses, the areas, a rough length, the note and the amount — never an exact point."
  def preview(d) do
    %{
      pickup_spot: d.pickup.spot,
      dest_spot: d.dest && d.dest.spot,
      # (from her block's middle when it's her own spot: never her point)
      trip_m: d.dest && round_100(meters(Map.get(d.pickup, :area) || d.pickup, d.dest)),
      # what the rider typed, for the driver they chose (owner, 2026-12-04):
      # shown before Accept — never the exact points
      pickup_text: d.pickup_text,
      dest_text: d.dest_text,
      note: d.note,
      amount: d.amount
    }
  end

  @doc "After Accept: everything as the rider sent it."
  def exact(d) do
    %{
      pickup: Map.take(d.pickup, [:lat, :lng, :chosen, :live]),
      dest: d.dest && Map.take(d.dest, [:lat, :lng]),
      pickup_text: d.pickup_text,
      dest_text: d.dest_text,
      note: d.note,
      amount: d.amount
    }
  end

  defp round_100(m), do: round(m / 100) * 100

  # the great-circle distance (haversine) — a straight line, not the road
  defp meters(a, b) do
    r = 6_371_000
    {p1, p2} = {rad(a.lat), rad(b.lat)}
    dp = rad(b.lat - a.lat)
    dl = rad(b.lng - a.lng)
    h = :math.sin(dp / 2) ** 2 + :math.cos(p1) * :math.cos(p2) * :math.sin(dl / 2) ** 2
    2 * r * :math.asin(min(1.0, :math.sqrt(h)))
  end

  defp rad(d), do: d * :math.pi() / 180
end
