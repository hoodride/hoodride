defmodule HoodrideWeb.AdminLists do
  @moduledoc """
  The admin's lists kept honest while a page is open (owner, 2026-12-13 —
  as the app's own update bar, priv/static/update.js): every admin page
  asks `GET /admin/waiting` now and then (admin.js — paused while hidden;
  Limits.admin_stats_refresh_ms, as the Today card). The answer: the
  menu's badges, and each list's marker — Reports, Appeals, Approvals,
  Activity — a fingerprint of the items it shows. A list's page carries the marker it
  was drawn with; when the poll's differs, a bar says "This list has
  changed." with Refresh — never a reload under the admin's hands (a
  reason half typed, a tap landing on another row). "Changed", not "new":
  another admin may have dismissed one (the owner's facts rule). The
  standard pattern: tab-aware polling, a lasting notice, a manual refresh.
  """
  import HoodrideWeb.AdminPage, only: [e: 1, int: 1]
  alias Hoodride.{I18n, Limits}

  @lists ~w(reports appeals approvals activity)

  @doc "The poll's answer: `%{badges: %{place => n}, tabs: %{tab => n}, version: …, markers: %{list => marker}}`."
  def state,
    do:
      Map.merge(HoodrideWeb.AdminPage.waiting(), %{
        version: HoodrideWeb.AdminPage.version(),
        markers: Map.new(@lists, &{&1, marker(&1)})
      })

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

  # (next batch, owner OK 2026-12-20: Activity's newest entry — entries are
  # only ever added at the top; the yearly prune takes the oldest)
  defp ids("activity"), do: Hoodride.Admin.newest_action_id()

  defp fingerprint(term), do: :erlang.phash2(term)

  @doc """
  The bar for list `list` (hidden until its marker changes): the marker the
  page was drawn with, said and refreshed by admin.js.
  """
  def bar(lang, list) when list in @lists do
    # (call it before reading the list: see marker/1)
    """
    <div class="admin-changed-slot"><p class="admin-note admin-changed" role="status" data-list="#{list}" data-marker="#{marker(list)}" hidden>#{e(I18n.t(lang, "This list has changed."))} <button type="button" class="admin-link">#{e(I18n.t(lang, "Refresh"))}</button></p></div>
    """
  end

  # ===== A list a batch at a time =====
  # (owner, 2026-12-19: People, Reports, Approvals, Appeals and Activity —
  # a batch, the next as the admin nears the end or taps Show more; admin.js
  # loads `ul[data-paged]`. Each page's own order; the place to go on from:
  # the last row's sort key — keyset, never an offset)

  # admin.js's own ask for the next batch (x-hood-batch) — or the page
  # itself, a new tab's Show more opened later: nothing after its place,
  # the list's start (round 31: an empty card)
  def batch_ask(conn, params),
    do: Map.put(params, "_batch", Plug.Conn.get_req_header(conn, "x-hood-batch") == ["1"])

  # the list's start, what came of a save said there too (round 32: a save
  # that emptied a page after a place went there without its "Dismissed." —
  # or its "Couldn't save")
  def start_of(path, query, params) do
    said =
      for k <- ~w(done error),
          is_binary(params[k]) and params[k] =~ ~r/\A[a-z_]{1,40}\z/,
          do: {k, params[k]}

    # (round B7: whom an Approve was for — its Undo offered at the start
    # too; Material 3: a message with an action stays until acted on)
    who =
      for k <- ~w(who),
          is_binary(params[k]) and params[k] =~ ~r/\A[0-9]{1,19}\z/,
          do: {k, params[k]}

    query = Enum.to_list(query) ++ said ++ who

    if query == [], do: path, else: path <> "?" <> URI.encode_query(query)
  end

  # where the list was: a page that started after a place (a new tab's Show
  # more — round 30: a save went back to the start) and how many showed
  def place(params), do: after_part(params) <> shown_part(params)

  defp after_part(%{"after" => a}) when is_binary(a) and byte_size(a) <= 16_384 do
    if a =~ ~r/\A[A-Za-z0-9_-]+\z/, do: "after=#{a}&", else: ""
  end

  defp after_part(_), do: ""

  defp shown_part(params) do
    case int(params["shown"]) do
      n when is_integer(n) -> "shown=#{min(n, Limits.admin_list_shown_max())}&"
      _ -> ""
    end
  end

  # how many a list's page draws: a batch, or as many as were showing
  def batch(params) do
    case int(params["shown"]) do
      n when is_integer(n) ->
        n |> max(Limits.admin_list_page()) |> min(Limits.admin_list_shown_max())

      _ ->
        Limits.admin_list_page()
    end
  end

  # the list's place to go on from: opaque to the page (keyset — the last
  # row's own sort key, JSON, base64url); anything else read as the start
  def cursor(key) when is_tuple(key),
    do: key |> Tuple.to_list() |> Jason.encode!() |> Base.url_encode64(padding: false)

  # (round 29: a name of many marks — 30 graphemes, hundreds of bytes — read
  # as "the start" past 400, the list fetched from the start without end)
  def uncursor(text, kind) when is_binary(text) and byte_size(text) <= 16_384 do
    with {:ok, json} <- Base.url_decode64(text, padding: false),
         {:ok, list} <- Jason.decode(json) do
      # (a number SQLite can't hold — a hand-made address: the start, never
      # a crash page — round B1)
      list = if is_list(list) and Enum.all?(list, &fits?/1), do: list, else: []

      case {kind, list} do
        {:people, [name, id]} when is_binary(name) and is_integer(id) ->
          {name, id}

        {:reports, [r, at, id]} when is_integer(r) and is_integer(at) and is_integer(id) ->
          {r, at, id}

        # (Activity, Approvals, Appeals: a time and an id — owner,
        # 2026-12-19)
        {:at, [at, id]} when is_integer(at) and is_integer(id) ->
          {at, id}

        _ ->
          nil
      end
    else
      _ -> nil
    end
  end

  def uncursor(_, _), do: nil

  # (SQLite's integers: 64 bits, both ends included — round B2)
  defp fits?(n) when is_integer(n),
    do: n >= -9_223_372_036_854_775_808 and n <= 9_223_372_036_854_775_807

  defp fits?(_), do: true

  @doc """
  Admins' and accounts' names by sign-in identity ("google:123" → "Ann"):
  the name shown where an identity is kept (Activity, the history views) —
  never the identity itself.
  """
  def names_of(identities) do
    identities
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
    |> Enum.flat_map(fn id ->
      case String.split(id, ":", parts: 2) do
        [p, sub] -> [{p, sub}]
        _ -> []
      end
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.flat_map(fn {p, subs} ->
      import Ecto.Query

      Hoodride.Repo.all(
        from(u in "users",
          where: u.provider == ^p and u.provider_id in ^subs,
          select: {u.provider_id, u.name}
        )
      )
      |> Enum.map(fn {sub, name} -> {p <> ":" <> sub, name} end)
    end)
    |> Map.new()
  end

  @doc """
  A list's view switch (next batch, owner OK 2026-12-20 — Mastodon's and
  Discourse's status filters): links, the one shown marked aria-current.
  `views`: `[{view or nil, label}]`; nil the list's own (no `view=`).
  """
  def view_switch(lang, path, views, shown) do
    links =
      Enum.map_join(views, fn {view, label} ->
        href = if view, do: path <> "?view=" <> view, else: path
        current = if view == shown, do: ~s( aria-current="page"), else: ""
        ~s(<a href="#{e(href)}"#{current}>#{e(label)}</a>)
      end)

    ~s(<nav class="admin-tabs admin-views" aria-label="#{e(I18n.t(lang, "Show"))}">#{links}</nav>)
  end

  # "Show more" — the next batch's address; admin.js loads it as the admin
  # nears it, a tap when it can't (owner, 2026-12-19: NN/g's load-more for
  # lookup lists)
  def more_link(_lang, _path, _query, nil), do: ""

  def more_link(lang, path, query, next) do
    href = path <> "?" <> URI.encode_query(Map.put(query, "after", cursor(next)))

    ~s(<p class="admin-more"><a class="admin-link" href="#{e(href)}" data-more>#{e(I18n.t(lang, "Show more"))}</a></p>)
  end
end
