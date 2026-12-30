defmodule HoodrideWeb.AdminMessagesTest do
  # What the admin is told after each action, and what the Activity calls
  # each change — every one of them (coverage audit, round 37: these were
  # only reached by the browser journeys, some by none). Each said in its
  # note (admin-ok / admin-note) with its address's word, and not without it.
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Admin, Repo}
  alias HoodrideWeb.AdminAuth

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")
    Repo.delete_all("admin_actions")
    Repo.delete_all("settings")
    Admin.forget_settings()
    on_exit(&Admin.forget_settings/0)

    {:ok, ann} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-ann", name: "Ann"})

    :ok = Accounts.agree_to_terms(ann.id)
    Repo.insert_all("admins", [%{identity: "google:g-ann", inserted_at: System.os_time(:second)}])
    %{ann: Accounts.get_user(ann.id)}
  end

  defp page(u, path) do
    now = System.os_time(:second)

    session =
      Hoodride.TestHelpers.session_for(u.id)
      |> Map.put("admin_token", AdminAuth.new_session("google:" <> u.provider_id, now, now))

    init_test_session(build_conn(), session) |> get(path) |> html_response(200)
  end

  defp note(kind, text) do
    class = if kind == :ok, do: "admin-ok", else: "admin-note"
    # (a warning here is what came of the last action: marked so — said in
    # its corner too, AdminPage.failed/1: owner, 2026-12-15)
    result = if kind == :ok, do: "", else: " data-result"

    ~s(<p class="#{class}" role="#{if kind == :ok, do: "status", else: "alert"}"#{result}>#{text}</p>)
  end

  @messages [
    # Home: currency, Look, Legal, Community links
    {"/admin", "saved=currency", :ok, "Saved."},
    {"/admin", "error=currency", :warn, "Not a currency code — pick one from the list."},
    {"/admin", "error=failed", :warn, "Couldn&#39;t save right now — try again in a moment."},
    {"/admin", "saved=look", :ok, "Saved."},
    {"/admin", "error=name", :warn,
     "Not a name we can use — at most 30 characters, without &lt; &gt; &amp; ` { }, quote marks or backslashes."},
    {"/admin", "error=dark", :warn, "Too dark to read on the app — pick a lighter color."},
    {"/admin", "error=color", :warn, "Not a color — pick one."},
    {"/admin", "error=line", :warn, "That line is too long."},
    {"/admin", "saved=legal", :ok, "Saved."},
    {"/admin", "error=legal", :warn, "One of these isn&#39;t right — check it and save again."},
    {"/admin", "saved=links", :ok, "Saved."},
    # People
    {"/admin/people", "done=banned", :ok, "Banned."},
    {"/admin/people", "done=unbanned", :ok, "Ban lifted."},
    {"/admin/people", "error=reason", :warn, "Write the reason — they&#39;ll see it."},
    {"/admin/people", "error=admin", :warn,
     "Admins can&#39;t be banned — remove them as admin first."},
    {"/admin/people", "error=not_found", :warn, "That account is gone."},
    # Approvals
    {"/admin/approvals", "done=approved", :ok, "Approved."},
    {"/admin/approvals", "done=rejected", :ok, "Rejected."},
    {"/admin/approvals", "error=reason", :warn, "That reason is too long."},
    {"/admin/approvals", "error=failed", :warn,
     "Couldn&#39;t save right now — try again in a moment."},
    # Reports
    {"/admin/reports", "done=dismissed", :ok, "Dismissed."},
    {"/admin/reports", "done=banned", :ok, "Banned."},
    {"/admin/reports", "error=reason", :warn, "Write the reason — they&#39;ll see it."},
    {"/admin/reports", "error=admin", :warn,
     "Admins can&#39;t be banned — remove them as admin first."},
    {"/admin/reports", "error=failed", :warn,
     "Couldn&#39;t save right now — try again in a moment."},
    # Appeals
    {"/admin/appeals", "done=lifted", :ok, "Ban lifted."},
    {"/admin/appeals", "done=kept", :ok, "Ban kept."},
    {"/admin/appeals", "error=failed", :warn,
     "Couldn&#39;t save right now — try again in a moment."},
    # Admins
    {"/admin/admins", "removed=1", :ok, "Removed."},
    {"/admin/admins", "confirmed=1", :ok, "Confirmed — tap Remove again."},
    {"/admin/admins", "error=last", :warn, "The last admin can&#39;t be removed."},
    # Updates (wizard part 2 — round P3). "Confirmed — tap Update again."
    # and "Confirm…, then tap Update again." are said only beside an Update
    # to tap (the 80-item check, C4): checked there, with one offered —
    # AdminUpdateTest
    {"/admin/update", "error=check", :warn,
     "Couldn&#39;t get the newest version from GitHub — try again later."},
    {"/admin/update", "error=request", :warn, "Couldn&#39;t start the update — try again."}
  ]

  test "after each action: its message, in its note — never without it", %{ann: ann} do
    # (someone to remove: "tap Remove again" only then)
    Repo.insert_all("admins", [%{identity: "google:g-bo", inserted_at: System.os_time(:second)}])

    for {path, query, kind, text} <- @messages do
      assert page(ann, path <> "?" <> query) =~ note(kind, text), "#{path}?#{query}"
      refute page(ann, path) =~ note(kind, text), "#{path} (nothing done)"
    end
  end

  test "the Activity: each kind of change named in words, never its code", %{ann: ann} do
    for {action, note_code} <- [
          {"unban", nil},
          {"appeal_lifted", nil},
          {"appeal_kept", nil},
          {"approve", nil},
          {"dismiss_reports", nil},
          {"setting", "brand"},
          {"setting", "accent"},
          {"setting", "legal"},
          {"setting", "currency"},
          {"setting", "links"},
          {"approval_mode", "off"}
        ],
        do: Admin.record!("google:g-ann", action, nil, note_code)

    [body] =
      Regex.run(~r{<ul class="admin-activity" data-paged>.*?</ul>}s, page(ann, "/admin/activity"))

    for label <- [
          "Ban lifted",
          "Appeal: ban lifted",
          "Appeal: ban kept",
          "Approved",
          "Reports dismissed",
          "Setting changed",
          "Off — no approval needed"
        ],
        do: assert(body =~ label, label)

    for word <- ["Name", "Color", "Legal pages", "Currency", "Community links"],
        do: assert(body =~ ~r{<[^>]+>[^<]*#{word}[^<]*</}, word)

    for code <- ~w(appeal_lifted appeal_kept dismiss_reports approval_mode),
        do: refute(body =~ code, code)
  end

  # (round 37) a message's number is the limit's own — Hoodride.Limits —
  # never written into the text (raised, the 50 languages still said 30)
  test "the name's length and the picture's size: from Hoodride.Limits", %{ann: ann} do
    n = Hoodride.Limits.brand_chars()
    w = Hoodride.Limits.preview_width()
    h = Hoodride.Limits.preview_height()
    assert page(ann, "/admin?error=name") =~ "at most #{n} characters,"
    body = page(ann, "/admin")
    assert body =~ "Link preview picture (cut to #{w} × #{h})"
    assert body =~ ~s(data-w="#{w}" data-h="#{h}")
    pot = File.read!("priv/gettext/default.pot")

    assert pot =~
             ~s|msgid "Not a name we can use — at most {n} characters, without < > & ` { }, quote marks or backslashes."|

    assert pot =~ ~s|msgid "Link preview picture (cut to {w} × {h})"|
  end
end
