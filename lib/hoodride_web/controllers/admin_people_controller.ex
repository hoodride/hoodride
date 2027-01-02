defmodule HoodrideWeb.AdminPeopleController do
  @moduledoc """
  The admin's People and Appeals pages (admin batch 2 — owner, 2026-12-11;
  Hoodride.Moderation): find someone by name, ban them — a reason always
  (shown to them: the EU's DSA art. 17, a statement of reasons), warned
  first when it ends a ride — or lift a ban; decide appeals (lift or keep).
  Admins only (the router's :admin_only); every form with its forgery
  token; every value escaped; anything crafted (not text, not a number)
  refused without a change.
  """
  use HoodrideWeb, :controller

  alias Hoodride.{I18n, Limits, Moderation}
  alias HoodrideWeb.AdminAuth

  import HoodrideWeb.AdminLists,
    only: [
      batch_ask: 2,
      start_of: 3,
      place: 1,
      batch: 1,
      uncursor: 2,
      more_link: 4,
      names_of: 1,
      view_switch: 4
    ]

  import HoodrideWeb.AdminPage,
    only: [
      send_admin: 4,
      warn: 1,
      fold_cancel: 1,
      failed: 1,
      failed_row: 1,
      ok: 1,
      avatar: 2,
      avatar_mini: 2,
      date: 1,
      fill: 2,
      csrf: 0,
      e: 1,
      int: 1,
      name_html: 2,
      person_name: 2
    ]

  # GET /admin/people?q=…
  # a page the database can't build just now: said so, 503 — never a
  # crash page (round 42; a save it refuses: `guarded/3`'s "try again")
  def action(conn, _opts) do
    apply(__MODULE__, action_name(conn), [conn, conn.params])
  rescue
    e ->
      if conn.method == "GET" and Hoodride.Repo.down?(e),
        do: HoodrideWeb.AdminPage.unavailable(conn),
        else: reraise(e, __STACKTRACE__)
  end

  def people(conn, params) do
    lang = HoodrideWeb.Lang.pick(conn)
    q = text(params["q"])

    send_admin(
      conn,
      lang,
      "/admin/people",
      people_page(lang, q, batch_ask(conn, params), AdminAuth.admin_identity(conn))
    )
  catch
    {:restart, to} -> redirect(conn, to: to)
  end

  # POST /admin/people/ban — user_id, reason, q (the search, to go back to)
  # (round 19: its look-up of who the id is now reads the database — a busy
  # one "try again", never a crash page)
  def ban(conn, params), do: guarded(conn, back_to(params), fn -> do_ban(conn, params) end)

  defp do_ban(conn, params) do
    back = back_to(params)

    with id when is_integer(id) <- int(params["user_id"]),
         reason when is_binary(reason) <- params["reason"],
         # (round 66: the in-ride warning is drawn with the page — a ride
         # started since isn't ended from a form that never warned; back to
         # the page, now warning. A page from before has no "ride": as then)
         # (the account the ban will reach: a gone one's, the one made again
         # with its sign-in — owner, 2026-12-18; round 16: a ride ended
         # from a form that never warned)
         :ok <-
           if(params["ride"] == "0" and Moderation.in_ride?(now_id(id)), do: :ride, else: :ok) do
      # (their own open reports, up to the newest the page showed: dismissed
      # with the ban when ticked — owner, 2026-12-18)
      case Moderation.ban(id, reason, AdminAuth.admin_identity(conn),
             dismiss_sent: dismiss_upto(params)
           ) do
        :ok -> redirect(conn, to: back <> "done=banned")
        {:error, why} -> redirect(conn, to: back <> "error=" <> Atom.to_string(why))
      end
    else
      :ride -> redirect(conn, to: back <> "error=ride")
      _ -> redirect(conn, to: back <> "error=reason")
    end
  end

  # the box ticked: the newest of their open reports the page showed
  defp dismiss_upto(%{"dismiss_sent" => "1"} = params), do: int(params["dismiss_upto"])
  defp dismiss_upto(_), do: nil

  defp now_id(id) do
    case Hoodride.Reports.now_of(id) do
      {:live, now} -> now
      _ -> id
    end
  end

  # POST /admin/people/unban — user_id, q
  def unban(conn, params), do: guarded(conn, back_to(params), fn -> do_unban(conn, params) end)

  defp do_unban(conn, params) do
    back = back_to(params)

    case int(params["user_id"]) do
      id when is_integer(id) ->
        # (the ban the page showed — an old page never lifts a newer one;
        # nothing lifted: the page as it is now, no "lifted")
        case Moderation.unban(id, AdminAuth.admin_identity(conn), int(params["ban_at"])) do
          :ok -> redirect(conn, to: back <> "done=unbanned")
          :none -> redirect(conn, to: plain(back))
        end

      _ ->
        redirect(conn, to: "/admin/people")
    end
  end

  # POST /admin/people/reports — user_id, what ("off" | "on"), q: their
  # reporting turned off, or on again (owner, 2026-12-12; Hoodride.Reports)
  def reports_switch(conn, params),
    do: guarded(conn, back_to(params), fn -> do_reports_switch(conn, params) end)

  defp do_reports_switch(conn, params) do
    back = back_to(params)
    by = AdminAuth.admin_identity(conn)

    case {int(params["user_id"]), params["what"]} do
      {id, "off"} when is_integer(id) ->
        if Hoodride.Reports.stop_reports(id, by, dismiss_upto(params)) == :ok,
          do: redirect(conn, to: back <> "done=reports_off"),
          else: redirect(conn, to: plain(back))

      {id, "on"} when is_integer(id) ->
        if Hoodride.Reports.allow_reports(id, by) == :ok,
          do: redirect(conn, to: back <> "done=reports_on"),
          else: redirect(conn, to: plain(back))

      _ ->
        redirect(conn, to: "/admin/people")
    end
  end

  # who reported whom, as rider or driver when it was sent (owner,
  # 2026-12-12): "Cy (rider) reported Bo (driver)"; a role not known — a
  # report from before roles were noted, or a ride that couldn't say
  # (Reports.role): the reporter's name alone
  defp who_reported(lang, r, name) do
    roles = %{"rider" => I18n.t(lang, "rider"), "driver" => I18n.t(lang, "driver")}

    case {roles[r[:reporter_role]], roles[r[:target_role]]} do
      {by_role, of_role} when is_binary(by_role) and is_binary(of_role) ->
        fill(I18n.t(lang, "{reporter} ({reporter_role}) reported {name} ({target_role})"),
          # (names isolated — a right-to-left page drew a name's own "!" on the
          # wrong side: W3C's <bdi> for user names, round 63)
          reporter:
            avatar_mini(r[:reporter_photo], person_name(lang, r.reporter)) <>
              name_html(lang, r.reporter),
          reporter_role: e(by_role),
          name: name_html(lang, name),
          target_role: e(of_role)
        )

      _ ->
        avatar_mini(r[:reporter_photo], person_name(lang, r.reporter)) <>
          name_html(lang, r.reporter)
    end
  end

  # the database refusing: "try again" on the page it came from — never a
  # crash page (as Ban's own: round 8)
  defp guarded(conn, back, fun) do
    fun.()
  rescue
    e ->
      if Hoodride.Repo.down?(e),
        do: redirect(conn, to: back <> "error=failed"),
        else: reraise(e, __STACKTRACE__)
  end

  # the page the form came from again: Reports, or People on the same
  # search — "/admin/people?q=…&"
  # (nothing to say: the page's own address, no trailing "?" or "&" —
  # "/admin/people?q=Bo&" left the separator hanging: round 63)
  defp plain(back), do: String.trim_trailing(back, "&") |> String.trim_trailing("?")

  # (`shown`: how many rows the list showed — admin.js sends it with a save:
  # the page drawn again with as many, never back to the first batch —
  # owner, 2026-12-19)
  defp back_to(%{"from" => "reports"} = params), do: "/admin/reports?" <> place(params)

  defp back_to(params) do
    case people_query(text(params["q"]), people_view(params)) do
      query when query == %{} -> "/admin/people?" <> place(params)
      query -> "/admin/people?" <> URI.encode_query(query) <> "&" <> place(params)
    end
  end

  # (next batch, owner OK 2026-12-20) People's filters — the approvals
  # history: All, Approved, Rejected; anything else: All
  defp people_view(%{"view" => v}) when v in ["approved", "rejected"], do: v
  defp people_view(_), do: nil

  defp view_filter("approved"), do: :approved
  defp view_filter("rejected"), do: :rejected
  defp view_filter(_), do: nil

  # (review round N6 — gettext's msgctxt) words for groups of people, their
  # own — never the Activity entry's "Approved" (one thing done) beside
  # them: in Spanish "Todos | Aprobados | Rechazados"
  defp people_views(lang),
    do: [
      {nil, I18n.tc(lang, "people filter", "All")},
      {"approved", I18n.tc(lang, "people filter", "Approved")},
      {"rejected", I18n.tc(lang, "people filter", "Rejected")}
    ]

  defp people_query(q, view) do
    %{}
    |> then(&if(q == "", do: &1, else: Map.put(&1, "q", q)))
    |> then(&if(view, do: Map.put(&1, "view", view), else: &1))
  end

  # (the filter carried by a form: the search, and each save's way back)
  defp view_field(nil), do: ""
  defp view_field(view), do: ~s(<input type="hidden" name="view" value="#{e(view)}">)

  # GET /admin/appeals
  def appeals(conn, params) do
    lang = HoodrideWeb.Lang.pick(conn)
    send_admin(conn, lang, "/admin/appeals", appeals_page(lang, batch_ask(conn, params)))
  catch
    {:restart, to} -> redirect(conn, to: to)
  end

  # POST /admin/appeals/decide — id, decision ("lift" | "keep")
  def decide(conn, params),
    do: guarded(conn, "/admin/appeals?" <> place(params), fn -> do_decide(conn, params) end)

  defp do_decide(conn, params) do
    with id when is_integer(id) <- int(params["id"]),
         decision when decision in ["lift", "keep"] <- params["decision"] do
      what = if decision == "lift", do: :lift, else: :keep

      # (decided already — another admin, an old page: nothing said done;
      # review round 2)
      case Moderation.decide(id, what, AdminAuth.admin_identity(conn)) do
        :ok ->
          redirect(conn,
            to:
              "/admin/appeals?" <>
                place(params) <> "done=" <> if(what == :lift, do: "lifted", else: "kept")
          )

        :none ->
          redirect(conn, to: plain("/admin/appeals?" <> place(params)))
      end
    else
      _ -> redirect(conn, to: plain("/admin/appeals?" <> place(params)))
    end
  end

  # GET /admin/approvals — who asked (Hoodride.Approvals)
  def approvals(conn, params) do
    lang = HoodrideWeb.Lang.pick(conn)

    send_admin(
      conn,
      lang,
      "/admin/approvals",
      approvals_page(lang, batch_ask(conn, params)) <> undo_offer(lang, params, conn)
    )
  catch
    {:restart, to} -> redirect(conn, to: to)
  end

  # POST /admin/approvals/approve — user_id (also from People)
  # (from People: every way back to People, its place kept — round 32: a
  # busy database, or no one to approve, still went to Approvals)
  def approve(conn, params),
    do: guarded(conn, approve_back(params), fn -> do_approve(conn, params) end)

  # what the Approve's page saw: the person's decision count (digits, one
  # the database can hold — round C1, OWASP: a range checked before use);
  # anything else — empty, past it, a list or a map (cleanup batch) —
  # matches nothing: refused, never an error page; missing (a page from
  # before it): unchecked
  defp seen(nil), do: []

  # (round D8 — OWASP's allow-list: digits only, never a sign)
  defp seen(v) when is_binary(v) do
    with true <- v =~ ~r/\A[0-9]{1,19}\z/,
         n when n <= 9_223_372_036_854_775_807 <- String.to_integer(v) do
      [seen: n]
    else
      _ -> [seen: :none]
    end
  end

  defp seen(_), do: [seen: :none]

  defp approve_back(%{"from" => "people"} = params), do: back_to(params)
  defp approve_back(params), do: "/admin/approvals?" <> place(params)

  defp do_approve(conn, params) do
    case int(params["user_id"]) do
      id when is_integer(id) ->
        from_people = params["from"] == "people"

        # (no Undo offered from People: nothing kept for one — round N5)
        opts = [undo: not from_people] ++ seen(params["seen"])

        case Hoodride.Approvals.approve(id, AdminAuth.admin_identity(conn), opts) do
          # (from People: back there, its place kept — round 31: a long
          # list left for Approvals)
          :ok when from_people -> redirect(conn, to: back_to(params) <> "done=approved")
          # (round B6: whom — the page it lands on offers the Undo for that
          # approval)
          :ok -> redirect(conn, to: approve_back(params) <> "done=approved&who=#{id}")
          :none -> redirect(conn, to: plain(approve_back(params)))
          # (rejected meanwhile by another admin: said, the turn-down kept —
          # cleanup batch, optimistic offline lock)
          :rejected -> redirect(conn, to: approve_back(params) <> "error=rejected")
          # (cleanup batch: another admin approved them first — said as it is)
          :already -> redirect(conn, to: approve_back(params) <> "done=already")
        end

      _ ->
        redirect(conn, to: plain(approve_back(params)))
    end
  end

  # POST /admin/approvals/take-back — user_id (owner, 2026-12-19: Approve's
  # undo — from Approvals' greyed row, or People: back where it came from)
  def take_back(conn, params),
    do: guarded(conn, approve_back(params), fn -> do_take_back(conn, params) end)

  # (round B6 — Flutter/Material 3: an action's message stays until acted on;
  # Fowler's optimistic offline lock) the Undo for the approval just made,
  # with its stamp: offered only while that approval, this admin's, stands —
  # the greyed row takes it (admin.js); taken back only if still that one
  defp undo_offer(lang, %{"done" => "approved", "who" => who}, conn) do
    with id when is_integer(id) <- int(who),
         %{approved_at: at, approved_by: by} when is_integer(at) <- Hoodride.Accounts.get_user(id),
         true <- by == AdminAuth.admin_identity(conn) do
      ~s(<template class="admin-undo" data-user="#{id}"><form method="post" action="/admin/approvals/take-back" class="admin-undo-form">#{csrf()}<input type="hidden" name="user_id" value="#{id}"><input type="hidden" name="undo" value="1"><input type="hidden" name="at" value="#{at}"><button type="submit" class="admin-link">#{e(I18n.t(lang, "Undo"))}</button></form></template>)
    else
      _ -> ""
    end
  end

  defp undo_offer(_lang, _params, _conn), do: ""

  defp do_take_back(conn, params) do
    undo = params["undo"] == "1"
    at = int(params["at"])

    with id when is_integer(id) <- int(params["user_id"]),
         :ok <-
           Hoodride.Approvals.take_back(id, AdminAuth.admin_identity(conn),
             undo: undo,
             at: if(is_integer(at), do: at)
           ) do
      redirect(conn, to: approve_back(params) <> "done=taken_back")
    else
      # (round B4: nothing taken back — approved since by another admin,
      # turned down, the Undo's moment past: said, never a silent row still
      # reading "Approved." — NN/g heuristic 9)
      :none -> redirect(conn, to: approve_back(params) <> "error=changed")
      _ -> redirect(conn, to: plain(approve_back(params)))
    end
  end

  # POST /admin/approvals/reject — user_id, reason (optional)
  def reject(conn, params),
    do: guarded(conn, approvals_back(params), fn -> do_reject(conn, params) end)

  defp approvals_back(params), do: "/admin/approvals?" <> place(params)

  defp do_reject(conn, params) do
    reason = if is_binary(params["reason"]), do: params["reason"], else: nil

    with id when is_integer(id) <- int(params["user_id"]),
         :ok <- Hoodride.Approvals.reject(id, reason, AdminAuth.admin_identity(conn)) do
      redirect(conn, to: approvals_back(params) <> "done=rejected")
    else
      {:error, :reason} -> redirect(conn, to: approvals_back(params) <> "error=reason")
      {:error, :text} -> redirect(conn, to: approvals_back(params) <> "error=text")
      _ -> redirect(conn, to: plain(approvals_back(params)))
    end
  end

  # GET /admin/reports
  def reports(conn, params) do
    lang = HoodrideWeb.Lang.pick(conn)
    send_admin(conn, lang, "/admin/reports", reports_page(lang, batch_ask(conn, params)))
  catch
    {:restart, to} -> redirect(conn, to: to)
  end

  # POST /admin/reports/dismiss — user_id (the person reported)
  def dismiss(conn, params),
    do: guarded(conn, "/admin/reports?" <> place(params), fn -> do_dismiss(conn, params) end)

  defp do_dismiss(conn, params) do
    case int(params["user_id"]) do
      id when is_integer(id) ->
        case Hoodride.Reports.dismiss(id, AdminAuth.admin_identity(conn), int(params["upto"])) do
          :ok -> redirect(conn, to: "/admin/reports?" <> place(params) <> "done=dismissed")
          :none -> redirect(conn, to: plain("/admin/reports?" <> place(params)))
        end

      _ ->
        redirect(conn, to: plain("/admin/reports?" <> place(params)))
    end
  end

  # ===== The pages =====

  defp people_page(lang, q, params, me) do
    note =
      case params do
        %{"done" => "banned"} ->
          ok(I18n.short(I18n.t(lang, "Banned.")))

        %{"done" => "unbanned"} ->
          ok(I18n.short(I18n.t(lang, "Ban lifted.")))

        %{"done" => "reports_off"} ->
          ok(I18n.short(I18n.t(lang, "Reporting turned off.")))

        %{"done" => "reports_on"} ->
          ok(I18n.short(I18n.t(lang, "Reporting turned back on.")))

        %{"done" => "approved"} ->
          ok(I18n.short(I18n.t(lang, "Approved.")))

        # (cleanup batch: another admin approved them first)
        %{"done" => "already"} ->
          ok(I18n.short(I18n.t(lang, "Already approved.")))

        %{"done" => "taken_back"} ->
          ok(I18n.short(I18n.t(lang, "Approval taken back.")))

        %{"error" => "changed"} ->
          failed(I18n.t(lang, "Nothing was taken back."))

        # (cleanup batch: another admin's turn-down came first)
        %{"error" => "rejected"} ->
          failed_row(I18n.t(lang, "Not approved — they were rejected meanwhile."))

        %{"error" => "reason"} ->
          failed(I18n.t(lang, "Write the reason — they'll see it."))

        # (a reason over the limit: round 47)
        %{"error" => "long"} ->
          failed(I18n.t(lang, "That reason is too long."))

        # (a reason written, with a control character in it: round 41)
        %{"error" => "text"} ->
          failed(I18n.t(lang, "Couldn't use that text — check it and save again."))

        %{"error" => "admin"} ->
          failed(I18n.t(lang, "Admins can't be banned — remove them as admin first."))

        %{"error" => "not_found"} ->
          failed(I18n.t(lang, "That account is gone."))

        %{"error" => "failed"} ->
          failed(I18n.t(lang, "Couldn't save right now — try again in a moment."))

        # (banned meanwhile by another admin: the click did nothing — round 7)
        %{"error" => "banned"} ->
          failed(I18n.t(lang, "Already banned — their ban stays as it is."))

        # (in a ride since the page was drawn: not banned — round 66)
        %{"error" => "ride"} ->
          failed(I18n.t(lang, "In a ride now — banning ends it."))

        _ ->
          ""
      end

    # (owner, 2026-12-19: everyone A→Z, or those by that name — a batch at
    # a time, the next as the admin nears the bottom)
    last = uncursor(params["after"], :people)
    view = people_view(params)

    {found, next} =
      Moderation.people_page(
        q,
        last,
        batch(params),
        view_filter(view),
        person_name(lang, "Neighbor")
      )

    results =
      case found do
        # (nothing after a place — the rest gone meanwhile: an empty list,
        # the page's Show more taken away — round 30: "No one…" left it dead)
        [] when last != nil ->
          if params["_batch"],
            do: ~s(<ul class="admin-people" data-paged></ul>),
            else: throw({:restart, start_of("/admin/people", people_query(q, view), params)})

        # (a filter with no one in it, nothing searched: said as that —
        # never "by that name" for a name never typed: review round N7)
        [] when q == "" and view != nil ->
          ~s(<p class="admin-muted">#{e(I18n.short(I18n.t(lang, "Nothing yet.")))}</p>)

        [] ->
          ~s(<p class="admin-muted">#{e(I18n.short(I18n.t(lang, "No one by that name.")))}</p>)

        found ->
          # (read once for the page, never per row — round 29: up to
          # Limits.admin_list_shown_max rows a page now)
          ctx = %{
            me: me,
            sent: Hoodride.Reports.sent_open(),
            admins: MapSet.new(Hoodride.Admin.identities()),
            approvals: Hoodride.Approvals.mode(),
            view: view
          }

          query = people_query(q, view)

          ~s(<ul class="admin-people" data-paged>#{Enum.map_join(found, &person(lang, &1, q, ctx))}</ul>) <>
            more_link(lang, "/admin/people", query, next)
      end

    """
    <section class="admin-card admin-wide">
      <h2>#{e(I18n.t(lang, "People"))}</h2>
      #{view_switch(lang, "/admin/people", people_views(lang), view)}
      #{note}
      <form method="get" action="/admin/people" class="admin-search" id="people-search" data-wait-ms="#{Limits.admin_search_wait_ms()}">#{view_field(view)}
        <input type="search" name="q" class="admin-input" data-keep value="#{e(q)}" maxlength="#{Hoodride.Limits.people_search_chars()}" placeholder="#{e(I18n.t(lang, "Search by name"))}" aria-label="#{e(I18n.t(lang, "Search by name"))}" autocomplete="off">
        <button type="submit" class="admin-button">#{e(I18n.t(lang, "Search"))}</button>
      </form>
      #{results}
    </section>
    """
  end

  defp person(lang, p, q, %{sent: sent, admins: admins, approvals: approvals} = ctx) do
    # (your own row: no Ban, no Stop their reports — as no Remove on the
    # Admins page, owner 2026-12-29; an admin's ban is refused anyway)
    own? = ctx.me == "#{p.provider}:#{p.provider_id}"

    status =
      if(p.banned, do: ~s(<span class="admin-tag">#{e(I18n.t(lang, "Banned"))}</span>), else: "") <>
        if(p.reports_off and not p.banned,
          do: ~s( <span class="admin-tag">#{e(I18n.t(lang, "Can't report"))}</span>),
          else: ""
        ) <>
        if(p[:rejected],
          do: ~s( <span class="admin-tag">#{e(I18n.t(lang, "Rejected"))}</span>),
          else: ""
        )

    # (turned down: why, as a ban's reason — next batch, owner OK 2026-12-20)
    rejected_why =
      if p[:rejected] and is_binary(p[:reject_reason]),
        do:
          ~s(<p class="admin-muted admin-reason">#{e(I18n.t(lang, "Reason"))}: <bdi>#{e(p.reject_reason)}</bdi></p>),
        else: ""

    # (their reporting off, or on again — someone who misuses it: owner,
    # 2026-12-12; not for a banned account, which can't report at all)
    reports_switch =
      if p.banned or (own? and not p.reports_off) do
        ""
      else
        {what, label} =
          if p.reports_off,
            do: {"on", I18n.t(lang, "Allow reports again")},
            else: {"off", I18n.t(lang, "Stop their reports")}

        """
        <form method="post" action="/admin/people/reports">
          #{csrf()}
          <input type="hidden" name="user_id" value="#{p.id}">
          <input type="hidden" name="what" value="#{what}">
          <input type="hidden" name="q" value="#{e(q)}">#{view_field(ctx[:view])}
          #{if what == "off", do: dismiss_sent_box(lang, sent[p.id], true, "stop-#{p.id}"), else: ""}
          <button type="submit" class="admin-link">#{e(label)}</button>
        </form>
        """
      end

    action =
      cond do
        own? and not p.banned ->
          ""

        p.banned ->
          """
          <p class="admin-muted admin-reason">#{e(I18n.t(lang, "Reason"))}: <bdi>#{e(p.reason)}</bdi></p>
          <details class="admin-confirm" id="unban-fold-#{p.id}">
            <summary class="admin-link">#{e(I18n.t(lang, "Lift ban"))}</summary>
            <form method="post" action="/admin/people/unban" class="admin-form">
              #{csrf()}
              <input type="hidden" name="user_id" value="#{p.id}">
              <input type="hidden" name="ban_at" value="#{p.banned_at}">
              <input type="hidden" name="q" value="#{e(q)}">#{view_field(ctx[:view])}
              <button type="submit" class="admin-button">#{fill(I18n.t(lang, "Lift the ban on {name}"), name: name_html(lang, p.name))}</button>
              #{fold_cancel(lang)}
            </form>
          </details>
          """

        true ->
          ride =
            if Moderation.in_ride?(p.id),
              do: warn(I18n.t(lang, "In a ride now — banning ends it.")),
              else: ""

          """
          <details class="admin-confirm admin-ban" id="ban-fold-#{p.id}">
            <summary class="admin-link">#{e(I18n.t(lang, "Ban"))}</summary>
            <form method="post" action="/admin/people/ban" class="admin-form">
              #{csrf()}
              <input type="hidden" name="user_id" value="#{p.id}">
              <input type="hidden" name="q" value="#{e(q)}">#{view_field(ctx[:view])}
              <input type="hidden" name="ride" value="#{if ride == "", do: 0, else: 1}">
              #{ride}
              <label>#{e(I18n.t(lang, "Reason — they'll see it"))}
                <textarea name="reason" id="ban-reason-#{p.id}" class="admin-input" rows="3" required maxlength="#{Limits.ban_reason_chars()}"></textarea>
              </label>
              <p class="admin-muted">#{e(I18n.t(lang, "Don't name who reported them."))}</p>
              #{dismiss_sent_box(lang, sent[p.id], false, "ban-#{p.id}")}
              <button type="submit" class="admin-button admin-danger">#{fill(I18n.t(lang, "Ban {name}"), name: name_html(lang, p.name))}</button>
              #{fold_cancel(lang)}
            </form>
          </details>
          """
      end

    approve =
      if not p.banned and approvals != "off" and not p.approved and
           not MapSet.member?(admins, "#{p.provider}:#{p.provider_id}") do
        """
        <form method="post" action="/admin/approvals/approve">
          #{csrf()}
          <input type="hidden" name="user_id" value="#{p.id}">
          <input type="hidden" name="from" value="people">
          <input type="hidden" name="seen" value="#{p.decision_version}">
          <input type="hidden" name="q" value="#{e(q)}">#{view_field(ctx[:view])}
          <button type="submit" class="admin-link">#{e(I18n.t(lang, "Approve"))}</button>
        </form>
        """
      else
        # (owner, 2026-12-19: Approve's undo — an account an admin approved,
        # approvals on: one tap, as Approve; it can be approved again)
        if not p.banned and approvals != "off" and p.approved and
             not MapSet.member?(admins, "#{p.provider}:#{p.provider_id}") do
          # (round B4: it stops them at once where approvals are on — their
          # request, their car: a confirm, as Reject's — NN/g)
          """
          <details class="admin-confirm" id="takeback-fold-#{p.id}">
            <summary class="admin-link">#{e(I18n.t(lang, "Take back approval"))}</summary>
            <form method="post" action="/admin/approvals/take-back" class="admin-form">
              #{csrf()}
              <input type="hidden" name="user_id" value="#{p.id}">
              <input type="hidden" name="from" value="people">
              <input type="hidden" name="q" value="#{e(q)}">#{view_field(ctx[:view])}
              <button type="submit" class="admin-button admin-danger">#{fill(I18n.t(lang, "Take back approval: {name}"), name: name_html(lang, p.name))}</button>
              #{fold_cancel(lang)}
            </form>
          </details>
          """
        else
          ""
        end
      end

    action = approve <> action <> reports_switch

    """
    <li class="admin-person">
      #{avatar(p.photo, person_name(lang, p.name))}
      <div class="admin-person-text"><strong>#{name_html(lang, p.name)}</strong> #{status}<span>#{fill(I18n.t(lang, "Joined {date}"), date: date(p.joined))}</span>#{rejected_why}</div>
      <div class="admin-person-action">#{action}</div>
    </li>
    """
  end

  defp approvals_page(lang, params) do
    note =
      case params do
        %{"done" => "approved"} ->
          ok(I18n.short(I18n.t(lang, "Approved.")))

        # (cleanup batch: another admin approved them first)
        %{"done" => "already"} ->
          ok(I18n.short(I18n.t(lang, "Already approved.")))

        %{"done" => "taken_back"} ->
          ok(I18n.short(I18n.t(lang, "Approval taken back.")))

        %{"error" => "changed"} ->
          failed(I18n.t(lang, "Nothing was taken back."))

        # (cleanup batch: another admin's turn-down came first)
        %{"error" => "rejected"} ->
          failed_row(I18n.t(lang, "Not approved — they were rejected meanwhile."))

        %{"done" => "rejected"} ->
          ok(I18n.short(I18n.t(lang, "Rejected.")))

        %{"error" => "reason"} ->
          failed(I18n.t(lang, "That reason is too long."))

        %{"error" => "text"} ->
          failed(I18n.t(lang, "Couldn't use that text — check it and save again."))

        %{"error" => "failed"} ->
          failed(I18n.t(lang, "Couldn't save right now — try again in a moment."))

        _ ->
          ""
      end

    # (the marker before what it covers — the "off" note and the list:
    # round 66; AdminLists.marker/1)
    bar = HoodrideWeb.AdminLists.bar(lang, "approvals")

    off =
      if Hoodride.Approvals.mode() == "off",
        do:
          ~s(<p class="admin-muted">#{e(I18n.t(lang, "Approvals are off — turn them on at Home."))}</p>),
        else: ""

    # (owner, 2026-12-19: a batch at a time, oldest first — the queue's
    # order)
    last = uncursor(params["after"], :at)
    {list, next} = Hoodride.Approvals.waiting_page(last, batch(params))

    rows =
      case list do
        [] when last != nil ->
          if params["_batch"],
            do: ~s(<ul class="admin-people" data-paged></ul>),
            else: throw({:restart, start_of("/admin/approvals", %{}, params)})

        [] ->
          ~s(<p class="admin-muted" data-empty>#{e(I18n.short(I18n.t(lang, "No one is waiting.")))}</p>)

        list ->
          items =
            Enum.map_join(list, fn p ->
              """
              <li class="admin-person">
                #{avatar(p.photo, person_name(lang, p.name))}
                <div class="admin-person-text"><strong>#{name_html(lang, p.name)}</strong><span>#{fill(I18n.t(lang, "Joined {date}"), date: date(p.joined))}</span><span>#{fill(I18n.t(lang, "Asked {date}"), date: date(p.applied_at))}</span></div>
                <div class="admin-person-action admin-decide">
                  <form method="post" action="/admin/approvals/approve">
                    #{csrf()}
                    <input type="hidden" name="user_id" value="#{p.id}">
                    <input type="hidden" name="seen" value="#{p.decision_version}">
                    <button type="submit" class="admin-button">#{e(I18n.t(lang, "Approve"))}</button>
                  </form>
                  <details class="admin-confirm" id="reject-fold-#{p.id}">
                    <summary class="admin-link">#{e(I18n.t(lang, "Reject"))}</summary>
                    <form method="post" action="/admin/approvals/reject" class="admin-form">
                      #{csrf()}
                      <input type="hidden" name="user_id" value="#{p.id}">
                      <label>#{e(I18n.t(lang, "Reason (optional) — they'll see it"))}
                        <textarea name="reason" id="reject-reason-#{p.id}" class="admin-input" rows="2" maxlength="#{Limits.reject_reason_chars()}"></textarea>
                      </label>
                      <button type="submit" class="admin-button admin-danger">#{fill(I18n.t(lang, "Reject {name}"), name: name_html(lang, p.name))}</button>
                      #{fold_cancel(lang)}
                    </form>
                  </details>
                </div>
              </li>
              """
            end)

          ~s(<ul class="admin-people" data-paged>#{items}</ul>) <>
            more_link(lang, "/admin/approvals", %{}, next)
      end

    """
    <section class="admin-card admin-wide">
      <h2>#{e(I18n.t(lang, "Approvals"))}</h2>
      #{bar}#{note}#{off}
      #{rows}
    </section>
    """
  end

  # the chat the reporter's phone sent with the report, each message
  # checked by the server's mark (Hoodride.Reports) — folded: a line saying
  # how many, opened to read; whose each one is, when (owner, 2026-12-16)
  defp report_chat(_lang, %{chat: []}, _target), do: ""

  # (its report's id on it: the fold opened stays open after a save — that
  # one, never another in its place: round 10)
  defp report_chat(lang, %{id: r_id, chat: msgs, reporter: reporter} = r, {target, target_photo})
       when is_integer(r_id) do
    line = fn m ->
      # (the reporter's lines marked: two people of one first name — or
      # a name changed after — told apart; round 6. Each with their small
      # avatar, as in the chat: owner, 2026-12-18)
      whose =
        if m.mine,
          do:
            avatar_mini(r[:reporter_photo], person_name(lang, reporter)) <>
              fill(I18n.t(lang, "{name} (reporter)"), name: name_html(lang, reporter)),
          else: avatar_mini(target_photo, person_name(lang, target)) <> name_html(lang, target)

      ~s(<li><strong>#{whose}</strong> · #{clock(m.ts)}<p dir="auto">#{e(m.text)}</p></li>)
    end

    # (ended chats with them, then the current one: where each next chat
    # began, said between them — owner, 2026-12-17/18; each message's chat:
    # its `part`, nil the current one)
    # (the line is a list item too: the next chat's numbers go on, never
    # skipping one — `value` on its first: round 12)
    {lines, _, _} =
      Enum.reduce(msgs, {"", :none, 0}, fn m, {acc, prev, n} ->
        part = Map.get(m, :part)
        li = line.(m)

        li =
          if prev != :none and part != prev,
            do:
              ~s(<li class="admin-chat-break">#{e(I18n.t(lang, "A new chat started here"))}</li>) <>
                String.replace(li, "<li>", ~s(<li value="#{n + 1}">), global: false),
            else: li

        {acc <> li, part, n + 1}
      end)

    count =
      fill(I18n.t(lang, "Messages sent with it: {count}"), count: Integer.to_string(length(msgs)))

    ~s(<details class="admin-report-chat" id="report-chat-#{r_id}" data-report="#{r_id}"><summary class="admin-link">#{count}</summary><ol>#{lines}</ol></details>)
  end

  defp report_chat(_lang, _r, _target), do: ""

  # a message's time: the day and the minute, UTC
  defp clock(seconds) do
    t = DateTime.from_unix!(seconds)

    ~s(<time datetime="#{DateTime.to_iso8601(t)}" data-clock>#{Calendar.strftime(t, "%Y-%m-%d %H:%M")} UTC</time>)
  end

  defp reason_label(lang, "harassment"), do: I18n.t(lang, "Harassment")
  defp reason_label(lang, "unsafe_driving"), do: I18n.t(lang, "Unsafe driving")
  defp reason_label(lang, "payment"), do: I18n.t(lang, "Payment problem")
  defp reason_label(lang, "scam"), do: I18n.t(lang, "Scam or spam")
  defp reason_label(lang, "fake_profile"), do: I18n.t(lang, "Fake profile")
  defp reason_label(lang, "offensive"), do: I18n.t(lang, "Offensive name or photo")
  defp reason_label(lang, _), do: I18n.t(lang, "Something else")

  # (next batch, owner OK 2026-12-20) the Reports view switch — Open, the
  # list to work through; Resolved, what was decided (read-only)
  defp reports_views(lang),
    do: [{nil, I18n.t(lang, "Open")}, {"resolved", I18n.t(lang, "Resolved")}]

  defp reports_page(lang, %{"view" => "resolved"} = params) do
    last = uncursor(params["after"], :at)
    {list, next} = Hoodride.Reports.resolved_page(last, batch(params))
    names = names_of(Enum.map(list, & &1.decided_by))

    rows =
      case list do
        [] when last != nil ->
          if params["_batch"],
            do: ~s(<ul class="admin-people" data-paged></ul>),
            else: throw({:restart, "/admin/reports?view=resolved"})

        [] ->
          ~s(<p class="admin-muted" data-empty>#{e(I18n.short(I18n.t(lang, "No resolved reports.")))}</p>)

        list ->
          items =
            Enum.map_join(list, fn g ->
              reports =
                Enum.map_join(g.reports, fn r ->
                  by = r.reporter_name || I18n.t(lang, "No account")

                  """
                  <li><strong>#{e(reason_label(lang, r.reason))}</strong> · #{name_html(lang, by)} · #{date(r.at)}#{if r.details, do: ~s(<p dir="auto">#{e(r.details)}</p>), else: ""}</li>
                  """
                end)

              decision =
                if g.decision == "banned",
                  do: I18n.t(lang, "Banned"),
                  # (review round N2 — gettext's plural forms: a card of one
                  # report says so in languages that mark it; English the same)
                  # (round N5: with no number shown, the singular only for
                  # ONE — 21 is Russian's "one" category)
                  else:
                    I18n.tn(
                      lang,
                      "Dismissed",
                      "Dismissed",
                      if(length(g.reports) == 1, do: 1, else: 2)
                    )

              who = Map.get(names, g.decided_by) || I18n.t(lang, "No account")
              name = g.name || I18n.t(lang, "Deleted account")

              """
              <li class="admin-person admin-appeal admin-history">
                #{avatar(g.photo, person_name(lang, name))}
                <div class="admin-person-text">
                  <strong>#{name_html(lang, name)}</strong>#{deleted_tag(lang, g)}
                  <span><span class="admin-tag">#{e(decision)}</span> · #{name_html(lang, who)} · #{date(g.decided_at)}</span>
                  <span>#{reported_by(lang, g.reporters)}</span>
                  <ul class="admin-reports">#{reports}</ul>
                </div>
              </li>
              """
            end)

          ~s(<ul class="admin-people" data-paged>#{items}</ul>) <>
            more_link(lang, "/admin/reports", %{"view" => "resolved"}, next)
      end

    """
    <section class="admin-card admin-wide">
      <h2>#{e(I18n.t(lang, "Reports"))}</h2>
      #{view_switch(lang, "/admin/reports", reports_views(lang), "resolved")}
      #{rows}
    </section>
    """
  end

  defp reports_page(lang, params) do
    note =
      case params do
        %{"done" => "dismissed"} ->
          ok(I18n.short(I18n.t(lang, "Dismissed.")))

        %{"done" => "banned"} ->
          ok(I18n.short(I18n.t(lang, "Banned.")))

        %{"error" => "reason"} ->
          failed(I18n.t(lang, "Write the reason — they'll see it."))

        # (a reason over the limit: round 47)
        %{"error" => "long"} ->
          failed(I18n.t(lang, "That reason is too long."))

        # (a reason written, with a control character in it: round 41)
        %{"error" => "text"} ->
          failed(I18n.t(lang, "Couldn't use that text — check it and save again."))

        %{"error" => "not_found"} ->
          failed(I18n.t(lang, "That account is gone."))

        %{"error" => "admin"} ->
          failed(I18n.t(lang, "Admins can't be banned — remove them as admin first."))

        %{"error" => "failed"} ->
          failed(I18n.t(lang, "Couldn't save right now — try again in a moment."))

        # (banned meanwhile by another admin: the click did nothing — round 7)
        %{"error" => "banned"} ->
          failed(I18n.t(lang, "Already banned — their ban stays as it is."))

        # (in a ride since the page was drawn: not banned — round 66)
        %{"error" => "ride"} ->
          failed(I18n.t(lang, "In a ride now — banning ends it."))

        _ ->
          ""
      end

    # (the marker before the list — round 66; AdminLists.marker/1)
    bar = HoodrideWeb.AdminLists.bar(lang, "reports")

    # (owner, 2026-12-19: a batch at a time, the next as the admin nears the
    # bottom — the order kept: the most people first, then the longest
    # waiting)
    last = uncursor(params["after"], :reports)
    {list, next} = Hoodride.Reports.open_page(last, batch(params))

    rows =
      case list do
        [] when last != nil ->
          if params["_batch"],
            do: ~s(<ul class="admin-people" data-paged></ul>),
            else: throw({:restart, start_of("/admin/reports", %{}, params)})

        [] ->
          ~s(<p class="admin-muted" data-empty>#{e(I18n.short(I18n.t(lang, "No reports waiting.")))}</p>)

        list ->
          sent = Hoodride.Reports.sent_open()

          items =
            Enum.map_join(list, fn t ->
              reports =
                Enum.map_join(t.reports, fn r ->
                  """
                  <li><strong>#{e(reason_label(lang, r.reason))}</strong> · #{who_reported(lang, r, t.name)} · #{date(r.at)}#{if r.details, do: ~s(<p dir="auto">#{e(r.details)}</p>), else: ""}#{report_chat(lang, r, {t.name, t.photo})}#{before_deletion(lang, r)}#{reporter_now(lang, r)}</li>
                  """
                end)

              ride =
                if not t.deleted and Moderation.in_ride?(t.target_id),
                  do: warn(I18n.t(lang, "In a ride now — banning ends it.")),
                  else: ""

              # (banned already: said, no Ban form — banning again replaced
              # the reason and closed a waiting appeal unseen: round 6)
              ban_or_banned =
                if t.banned,
                  do: ~s(<span class="admin-tag">#{e(I18n.t(lang, "Banned"))}</span>),
                  else: """
                  <details class="admin-confirm admin-ban" id="ban-fold-r#{hd(t.reports).id}">
                    <summary class="admin-link">#{e(I18n.t(lang, "Ban"))}</summary>
                    <form method="post" action="/admin/people/ban" class="admin-form">
                      #{csrf()}
                      <input type="hidden" name="user_id" value="#{t.target_id}">
                      <input type="hidden" name="from" value="reports">
                      <input type="hidden" name="ride" value="#{if ride == "", do: 0, else: 1}">
                      #{ride}
                      <label>#{e(I18n.t(lang, "Reason — they'll see it"))}
                        <textarea name="reason" id="ban-reason-#{t.target_id}" class="admin-input" rows="3" required maxlength="#{Limits.ban_reason_chars()}"></textarea>
                      </label>
                      <p class="admin-muted">#{e(I18n.t(lang, "Don't name who reported them."))}</p>
                      #{if t.deleted, do: "", else: dismiss_sent_box(lang, sent[t.target_id], false, "ban-#{t.target_id}")}
                      <button type="submit" class="admin-button admin-danger">#{fill(I18n.t(lang, "Ban {name}"), name: name_html(lang, t.name))}</button>
                      #{fold_cancel(lang)}
                    </form>
                  </details>
                  """

              """
              <li class="admin-person admin-appeal">
                #{avatar(t.photo, person_name(lang, t.name))}
                <div class="admin-person-text">
                  <strong>#{name_html(lang, t.name)}</strong>#{deleted_tag(lang, t)}
                  <span>#{reported_by(lang, t.reporters)}</span>
                  <ul class="admin-reports">#{reports}</ul>
                </div>
                <div class="admin-person-action admin-decide">
                  #{ban_or_banned}
                  <details class="admin-confirm" id="dismiss-fold-r#{hd(t.reports).id}">
                    <summary class="admin-link">#{e(I18n.t(lang, "Dismiss"))}</summary>
                    <form method="post" action="/admin/reports/dismiss" class="admin-form">
                      #{csrf()}
                      <input type="hidden" name="user_id" value="#{t.target_id}">
                      <input type="hidden" name="upto" value="#{t.upto}">
                      <button type="submit" class="admin-button">#{fill(I18n.t(lang, "Dismiss reports: {name}"), name: name_html(lang, t.name))}</button>
                      #{fold_cancel(lang)}
                    </form>
                  </details>
                </div>
              </li>
              """
            end)

          ~s(<ul class="admin-people" data-paged>#{items}</ul>) <>
            more_link(lang, "/admin/reports", %{}, next)
      end

    """
    <section class="admin-card admin-wide">
      <h2>#{e(I18n.t(lang, "Reports"))}</h2>
      #{view_switch(lang, "/admin/reports", reports_views(lang), nil)}
      #{bar}#{note}
      #{rows}
    </section>
    """
  end

  # (next batch, owner OK 2026-12-20) the Appeals view switch
  defp appeals_views(lang),
    do: [{nil, I18n.t(lang, "Waiting")}, {"decided", I18n.t(lang, "Decided")}]

  defp appeals_page(lang, %{"view" => "decided"} = params) do
    last = uncursor(params["after"], :at)
    {list, next} = Moderation.decided_appeals_page(last, batch(params))
    names = names_of(Enum.map(list, & &1.decided_by))

    rows =
      case list do
        [] when last != nil ->
          if params["_batch"],
            do: ~s(<ul class="admin-people" data-paged></ul>),
            else: throw({:restart, "/admin/appeals?view=decided"})

        [] ->
          ~s(<p class="admin-muted" data-empty>#{e(I18n.short(I18n.t(lang, "No decided appeals.")))}</p>)

        list ->
          items =
            Enum.map_join(list, fn a ->
              decision =
                if a.decision == "lifted",
                  do: I18n.t(lang, "Ban lifted"),
                  else: I18n.t(lang, "Ban kept")

              who = Map.get(names, a.decided_by) || I18n.t(lang, "No account")

              """
              <li class="admin-person admin-appeal admin-history">
                #{avatar(a.photo, person_name(lang, a.name))}
                <div class="admin-person-text">
                  <strong>#{name_html(lang, a.name)}</strong>
                  <span><span class="admin-tag">#{e(decision)}</span> · #{name_html(lang, who)} · #{date(a.decided_at)}</span>
                  <p dir="auto">#{e(a.message)}</p>
                </div>
              </li>
              """
            end)

          ~s(<ul class="admin-people" data-paged>#{items}</ul>) <>
            more_link(lang, "/admin/appeals", %{"view" => "decided"}, next)
      end

    """
    <section class="admin-card admin-wide">
      <h2>#{e(I18n.t(lang, "Appeals"))}</h2>
      #{view_switch(lang, "/admin/appeals", appeals_views(lang), "decided")}
      #{rows}
    </section>
    """
  end

  defp appeals_page(lang, params) do
    note =
      case params do
        %{"done" => "lifted"} ->
          ok(I18n.short(I18n.t(lang, "Ban lifted.")))

        %{"done" => "kept"} ->
          ok(I18n.short(I18n.t(lang, "Ban kept.")))

        %{"error" => "failed"} ->
          failed(I18n.t(lang, "Couldn't save right now — try again in a moment."))

        _ ->
          ""
      end

    # (the marker before the list — round 66; AdminLists.marker/1)
    bar = HoodrideWeb.AdminLists.bar(lang, "appeals")

    # (owner, 2026-12-19: a batch at a time, oldest first)
    last = uncursor(params["after"], :at)
    {list, next} = Moderation.waiting_appeals_page(last, batch(params))

    rows =
      case list do
        [] when last != nil ->
          if params["_batch"],
            do: ~s(<ul class="admin-people" data-paged></ul>),
            else: throw({:restart, start_of("/admin/appeals", %{}, params)})

        [] ->
          ~s(<p class="admin-muted" data-empty>#{e(I18n.short(I18n.t(lang, "No appeals waiting.")))}</p>)

        list ->
          items =
            Enum.map_join(list, fn a ->
              """
              <li class="admin-person admin-appeal">
                #{avatar(a.photo, person_name(lang, a.name))}
                <div class="admin-person-text">
                  <strong>#{name_html(lang, a.name)}</strong>
                  <span>#{fill(I18n.t(lang, "Banned {date}"), date: date(a.banned_at))}</span>
                  <p><span class="admin-muted">#{e(I18n.t(lang, "Reason"))}:</span> <bdi>#{e(a.reason)}</bdi></p>
                  <p><span class="admin-muted">#{e(I18n.t(lang, "Their appeal"))}:</span> <bdi>#{e(a.message)}</bdi></p>
                </div>
                <div class="admin-person-action admin-decide">
                  <details class="admin-confirm" id="lift-fold-#{a.id}" name="appeal-#{a.id}">
                    <summary class="admin-link">#{e(I18n.t(lang, "Lift ban"))}</summary>
                    <form method="post" action="/admin/appeals/decide" class="admin-form">
                      #{csrf()}
                      <input type="hidden" name="id" value="#{a.id}">
                      <input type="hidden" name="decision" value="lift">
                      <button type="submit" class="admin-button">#{fill(I18n.t(lang, "Lift the ban on {name}"), name: name_html(lang, a.name))}</button>
                      #{fold_cancel(lang)}
                    </form>
                  </details>
                  <details class="admin-confirm" id="keep-fold-#{a.id}" name="appeal-#{a.id}">
                    <summary class="admin-link">#{e(I18n.t(lang, "Keep ban"))}</summary>
                    <form method="post" action="/admin/appeals/decide" class="admin-form">
                      #{csrf()}
                      <input type="hidden" name="id" value="#{a.id}">
                      <input type="hidden" name="decision" value="keep">
                      <button type="submit" class="admin-button admin-danger">#{fill(I18n.t(lang, "Keep the ban on {name}"), name: name_html(lang, a.name))}</button>
                      #{fold_cancel(lang)}
                    </form>
                  </details>
                </div>
              </li>
              """
            end)

          ~s(<ul class="admin-people" data-paged>#{items}</ul>) <>
            more_link(lang, "/admin/appeals", %{}, next)
      end

    """
    <section class="admin-card admin-wide">
      <h2>#{e(I18n.t(lang, "Appeals"))}</h2>
      #{view_switch(lang, "/admin/appeals", appeals_views(lang), nil)}
      #{bar}#{note}
      #{rows}
    </section>
    """
  end

  # a form's text field: trimmed text, or "" (anything else: crafted)
  defp text(v) when is_binary(v),
    do: v |> String.trim() |> String.slice(0, Hoodride.Limits.people_search_chars())

  defp text(_), do: ""

  # "Reported by 1 person" / "Reported by 3 people" — never "Reported by: 1",
  # which read as a name or a code (owner, 2026-12-12)
  # (each language's forms for the number — CLDR's, as the app's: Russian
  # has three, Arabic six: round 37)
  # (owner, 2026-12-17) a deleted account's reports: said so — its first
  # name kept, its photo not
  defp deleted_tag(lang, %{deleted: true}),
    do: ~s( <span class="admin-tag">#{e(I18n.t(lang, "Deleted account"))}</span>)

  defp deleted_tag(_lang, _), do: ""

  # …a report about an account the person deleted — they use another now,
  # made with the same sign-in (when it was sent: never guessed — round 16)
  defp before_deletion(lang, %{before_deletion: true}),
    do: ~s(<p class="admin-muted">#{e(I18n.t(lang, "About an account they deleted"))}</p>)

  defp before_deletion(_lang, _), do: ""

  # (owner, 2026-12-18) the report's sender as they are now: banned, or
  # their reporting off — a fact for the admin weighing it, never a verdict
  defp reporter_now(lang, %{reporter_banned: true}),
    do: ~s(<p class="admin-muted">#{e(I18n.t(lang, "Reporter is banned"))}</p>)

  defp reporter_now(lang, %{reporter_off: true}),
    do: ~s(<p class="admin-muted">#{e(I18n.t(lang, "Reporter can't report"))}</p>)

  defp reporter_now(_lang, _), do: ""

  # (owner, 2026-12-18) Ban's and Stop's offer: the open reports they sent,
  # how many — up to the newest this page shows (`Reports.sent_open/0`); a
  # Stop ticked (their reports are why), a Ban not (a banned person can
  # still be a real victim). None open: nothing offered
  # (`key`: the form and whom it's about, the box's id — round 24: Firefox's
  # reopened tab or restored session puts state back by id, else by place on
  # the page: another person's form; the ban reasons' ids the same)
  defp dismiss_sent_box(_lang, nil, _checked, _key), do: ""

  defp dismiss_sent_box(lang, {n, upto}, checked, key) do
    words =
      fill(I18n.t(lang, "Also dismiss their open reports about others ({count})"),
        count: Integer.to_string(n)
      )

    # (round 19: the newest id in a hidden field of its own, the box's value
    # fixed — admin.js finds a box again after a swap by name and value: an
    # id that changed meanwhile lost the admin's tick or untick. Round 20: no
    # autocomplete="off" — Safari's back/forward cache resets such a box to
    # its default on return: an untick came back ticked)
    ~s(<input type="hidden" name="dismiss_upto" value="#{upto}"><label class="admin-choice"><input type="checkbox" name="dismiss_sent" id="dismiss-#{key}" value="1"#{if checked, do: " checked", else: ""}> #{words}</label>)
  end

  defp reported_by(lang, n),
    do: e(I18n.tn(lang, "Reported by {count} person", "Reported by {count} people", n))
end
