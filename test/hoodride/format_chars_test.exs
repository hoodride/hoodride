defmodule Hoodride.FormatCharsTest do
  # (review round 19) ordinary text carries Unicode "format" characters:
  # Persian's zero-width non-joiner, the joiners inside emoji (🤦‍♀️), the
  # direction marks of Hebrew and Arabic. A report's details, a ban's
  # reason, an appeal and a turn-down reason refused them ("try again",
  # which never worked) — dropped now, as a name's are (Payments.tidy):
  # nothing invisible or disguising is kept, and the text goes through.
  use Hoodride.DataCase, async: false

  alias Hoodride.{Accounts, Approvals, Moderation, Repo, Reports}

  @zwnj "\u200C"
  @zwj "\u200D"
  @rlm "\u200F"
  # (a direction override: disguising — dropped too)
  @rlo "\u202E"

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("settings")
    Hoodride.Admin.forget_settings()
    on_exit(&Hoodride.Admin.forget_settings/0)
    :ok
  end

  defp user(sub, name) do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: sub, name: name})
    u
  end

  test "a report's details: kept, the format characters dropped" do
    a = user("g-fa", "Ann")
    b = user("g-fb", "Bo")
    text = "می#{@zwnj}خواهم 🤦#{@zwj}♀️ #{@rlo}x"
    assert Reports.report(a.id, b.id, "other", text) == :ok
    [r] = Reports.open() |> Enum.flat_map(& &1.reports)
    assert r.details == "میخواهم 🤦♀️ x"
  end

  # (round 20) emoji newer than this server's Unicode tables (unassigned to
  # it) and private-use characters (Apple's logo): ordinary text — kept;
  # refused, "try again" never worked. Only control characters are refused.
  test "emoji newer than the server's Unicode, private use: kept" do
    a = user("g-fe", "Eve")
    b = user("g-ff", "Fay")
    text = "new \u{1FAEA} and \u{F8FF}"
    assert Reports.report(a.id, b.id, "other", text) == :ok
    # (kept AS WRITTEN — read back, never only "ok": round 21)
    [r] = Reports.open() |> Enum.flat_map(& &1.reports)
    assert r.details == text
    u = user("g-fg", "Gus")
    :ok = Moderation.ban(u.id, "x", "google:a")
    assert Moderation.appeal(u.id, text) == :ok
    [ap] = Moderation.waiting_appeals()
    assert ap.message == text
    w = user("g-fh", "Hal")
    :ok = Approvals.apply(w.id)
    assert Approvals.reject(w.id, text, "google:a") == :ok
    assert Approvals.status(Accounts.get_user(w.id)) == {:rejected, text}
  end

  test "control characters still refused" do
    a = user("g-fi", "Ivy")
    b = user("g-fj", "Jo")
    assert Reports.report(a.id, b.id, "other", "bell \a here") == {:error, :details}
  end

  test "a ban's reason and an appeal: kept, the format characters dropped" do
    u = user("g-fc", "Cy")
    assert Moderation.ban(u.id, "שלום#{@rlm} spam", "google:a") == :ok
    assert Accounts.get_user(u.id).ban_reason == "שלום spam"
    assert Moderation.appeal(u.id, "sorry 🤦#{@zwj}♀️") == :ok
    [a] = Moderation.waiting_appeals()
    assert a.message == "sorry 🤦♀️"
  end

  test "a turn-down reason: kept, the format characters dropped" do
    u = user("g-fd", "Dee")
    :ok = Approvals.apply(u.id)
    assert Approvals.reject(u.id, "نه#{@zwnj}خیر", "google:a") == :ok
    assert Approvals.status(Accounts.get_user(u.id)) == {:rejected, "نهخیر"}
  end
end
