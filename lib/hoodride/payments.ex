defmodule Hoodride.Payments do
  @moduledoc """
  A driver's payment methods — "Payment I accept" (owner, 2026-12-02): tags
  as on YouTube, typed, each a bubble. Every rider who taps the car reads
  them, so the server decides what's kept (the app checks the same, for
  instant feedback — priv/static/payments.js, test/fixtures/payment_tags.json):

    * 1 to `payment_tags_max` (5) tags — going online needs at least one
      (as a car: Hoodride.Accounts.ready_to_drive?/1);
    * each tidied as a name is (hidden characters and direction tricks
      dropped, NFC, spaces squeezed), then `payment_tag_min`..`payment_tag_max`
      (2..24) counted as X counts (Hoodride.MsgCount: CJK and emoji 2 — the
      chat's own counter), and at most `payment_tag_bytes` (96) bytes;
    * NAMES only — no links, emails, @handles, $cashtags or phone numbers:
      a stranger reads this; the handle goes in chat, once a ride's agreed;
    * no two alike, capitals ignored ("cash" after "Cash").

  No suggestions are kept here: the app offers "Free" and "Cash" (owner: no
  brand names — a driver's country is unknown).
  """

  alias Hoodride.{Limits, MsgCount}

  @max_tags Limits.payment_tags_max()
  @min Limits.payment_tag_min()
  @max Limits.payment_tag_max()
  @bytes Limits.payment_tag_bytes()

  # contact details: a link (a scheme, www., or a word.word domain such as
  # venmo.com or paypal.me — "St. Mary" has a space after the dot), an
  # email or @handle, a $cashtag, or a phone number (5+ digits, any script)
  @contact [
    ~r/:\/\//u,
    ~r/\bwww\./iu,
    ~r/[\p{L}\p{N}-]\.\p{L}{2,}/u,
    ~r/@/u,
    ~r/\$\p{L}/u
  ]

  def max_tags, do: @max_tags

  @doc """
  The whole list, as a driver saves it → `{:ok, tidied}`, `{:error, :count}`
  (more than the most), `{:error, :none}`, `{:error, :bad}` (not a list of text), or
  `{:error, [{index, reason}]}` — each refused tag and why ("short",
  "long", "contact", "duplicate").
  """
  def check(tags) when is_list(tags) do
    cond do
      not Enum.all?(tags, &is_binary/1) -> {:error, :bad}
      tags == [] -> {:error, :none}
      length(tags) > @max_tags -> {:error, :count}
      true -> check_each(tags)
    end
  end

  def check(_), do: {:error, :bad}

  defp check_each(tags) do
    {kept, wrong} =
      tags
      |> Enum.with_index()
      |> Enum.reduce({[], []}, fn {tag, i}, {kept, wrong} ->
        case problem(tag, kept) do
          {:ok, t} -> {kept ++ [t], wrong}
          {:error, why} -> {kept, wrong ++ [{i, why}]}
        end
      end)

    if wrong == [], do: {:ok, kept}, else: {:error, wrong}
  end

  @doc """
  One tag, after the ones `before` it → `{:ok, tidied}` or `{:error, reason}`.
  """
  def problem(tag, before \\ []) when is_binary(tag) do
    t = tidy(tag)
    n = if t == "", do: 0, else: MsgCount.count(t)

    cond do
      n < @min -> {:error, "short"}
      n > @max or byte_size(t) > @bytes -> {:error, "long"}
      contact?(t) -> {:error, "contact"}
      Enum.any?(before, &(fold(&1) == fold(t))) -> {:error, "duplicate"}
      true -> {:ok, t}
    end
  end

  @doc "As a name is tidied: hidden characters dropped, NFC, spaces squeezed and trimmed."
  def tidy(text) when is_binary(text) do
    case :unicode.characters_to_nfc_binary(String.replace(text, ~r/[\p{Cc}\p{Cf}]/u, "")) do
      nfc when is_binary(nfc) -> nfc |> String.replace(~r/\s+/u, " ") |> String.trim()
      # not valid text: nothing kept (short)
      _ -> ""
    end
  end

  # judged on a PROBE, never what's kept: lookalikes made plain (NFKC: a
  # fullwidth "．", "＠", "＄", "․" or circled ① become ".", "@", "$", "1")
  # and invisible marks dropped (a variation selector inside "venmo.️com"
  # shows nothing) — review 2026-12-02
  defp contact?(t) do
    probe =
      case :unicode.characters_to_nfkc_binary(t) do
        p when is_binary(p) -> String.replace(p, ~r/[\p{M}\p{Cf}]/u, "")
        _ -> t
      end

    Enum.any?(@contact, &Regex.match?(&1, probe)) or length(Regex.scan(~r/\p{Nd}/u, probe)) >= 5
  end

  defp fold(t), do: t |> tidy() |> String.downcase()
end
