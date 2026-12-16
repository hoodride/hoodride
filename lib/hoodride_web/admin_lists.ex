defmodule HoodrideWeb.AdminLists do
  @moduledoc """
  The admin's lists kept honest while a page is open (owner, 2026-12-13 —
  as the app's own update bar, priv/static/update.js): every admin page
  asks `GET /admin/waiting` now and then (admin.js — paused while hidden;
  Limits.admin_stats_refresh_ms, as the Today card). The answer: the
  menu's badges, and each list's marker — Reports, Appeals, Approvals — a
  fingerprint of the items it shows. A list's page carries the marker it
  was drawn with; when the poll's differs, a bar says "This list has
  changed." with Refresh — never a reload under the admin's hands (a
  reason half typed, a tap landing on another row). "Changed", not "new":
  another admin may have dismissed one (the owner's facts rule). The
  standard pattern: tab-aware polling, a lasting notice, a manual refresh.
  """
  import HoodrideWeb.AdminPage, only: [e: 1]
  alias Hoodride.I18n

  @lists ~w(reports appeals approvals)

  @doc "The poll's answer: `%{badges: %{place => n}, markers: %{list => marker}}`."
  def state,
    do: %{badges: HoodrideWeb.AdminPage.badges(), markers: Map.new(@lists, &{&1, marker(&1)})}

  @doc """
  A list's marker: a fingerprint of the items its page shows. A page reads
  it BEFORE its list (round 66): an item arriving in between is then in the
  list but not the marker — the bar comes on the next poll, never lost.
  """
  def marker(list) do
    # (tests: a change arriving just before the marker is read — after the
    # page's list, were it read first)
    if hook = Application.get_env(:hoodride, :admin_lists_marker_hook), do: hook.(list)
    fingerprint(ids(list))
  end

  defp ids("reports"), do: Hoodride.Reports.open_ids()
  defp ids("appeals"), do: Hoodride.Moderation.waiting_appeal_ids()

  # (the page says "Approvals are off" while they are: on or off is part of
  # what it shows — Drivers only or Everyone isn't: round 66)
  defp ids("approvals"),
    do: {Hoodride.Approvals.mode() == "off", Hoodride.Approvals.waiting_ids()}

  defp fingerprint(term), do: :erlang.phash2(term)

  @doc """
  The bar for list `list` (hidden until its marker changes): the marker the
  page was drawn with, said and refreshed by admin.js.
  """
  def bar(lang, list) when list in @lists do
    # (call it before reading the list: see marker/1)
    """
    <p class="admin-note admin-changed" role="status" data-list="#{list}" data-marker="#{marker(list)}" hidden>#{e(I18n.t(lang, "This list has changed."))} <button type="button" class="admin-link">#{e(I18n.t(lang, "Refresh"))}</button></p>
    """
  end
end
