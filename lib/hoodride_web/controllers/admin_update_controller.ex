defmodule HoodrideWeb.AdminUpdateController do
  @moduledoc """
  The admin panel's Updates tab (wizard part 2, owner 2026-12-25): the
  running version, Check for updates (GitHub's newest release), Update —
  the newest only (an older one: the server's terminal) — and the update's
  steps, live, for every admin. Admins only (the router's :admin_only).

  Update asks, never runs (Hoodride.Updates.request/0 — systemd starts the
  root-owned updater); it needs this admin session's Google confirmation
  to be recent (Phoenix's "sudo mode", as removing an admin) and is
  recorded in Activity. The page asks /admin/update/status every second
  while one runs (admin.js) — the app restarts part way: then it keeps
  asking, saying so, and never takes an error page for the result.
  """
  use HoodrideWeb, :controller

  alias Hoodride.{Admin, I18n, Updates}
  alias HoodrideWeb.AdminAuth

  import HoodrideWeb.AdminPage,
    only: [send_admin: 4, failed: 1, ok: 1, fill: 2, csrf: 0, e: 1]

  # a save the database refuses (the Activity entry): "try again" on Home,
  # never a crash page — as the panel's other forms (AdminController)
  def action(conn, _opts) do
    apply(__MODULE__, action_name(conn), [conn, conn.params])
  rescue
    e ->
      if conn.method == "POST" and Hoodride.Repo.down?(e),
        do: redirect(conn, to: "/admin?error=failed"),
        else: reraise(e, __STACKTRACE__)
  end

  # GET /admin/update
  def page(conn, params) do
    lang = HoodrideWeb.Lang.pick(conn)
    send_admin(conn, lang, "/admin/update", body(lang, params))
  end

  # POST /admin/update/check — GitHub asked now; the answer on the page
  def check(conn, _params) do
    case Updates.check() do
      {:ok, _} -> redirect(conn, to: "/admin/update?checked=1")
      :error -> redirect(conn, to: "/admin/update?error=check")
    end
  end

  # POST /admin/update/start — sudo mode first (a Google confirmation in
  # the last 10 minutes, else this page asking for one), never while one
  # runs, never where updates aren't set up or the version is the admin's
  # own build
  def start(conn, params) do
    # (round P1) the last run, read BEFORE asking: the updater begins within
    # milliseconds — read after, the page took the new run for the old one
    status = Updates.status()

    cond do
      not Updates.set_up?() ->
        redirect(conn, to: "/admin/update?error=setup")

      status && status.state == "running" ->
        redirect(conn, to: "/admin/update")

      # (round P11) its status unreadable — a run's progress unknown: never
      # a second asked on top of what may be one
      status == nil and Updates.unreadable?() ->
        redirect(conn, to: "/admin/update")

      # (round P1) the admin's own build: never asked (the updater would
      # refuse it — the page says so)
      not Updates.released?() ->
        redirect(conn, to: "/admin/update")

      not AdminAuth.sudo?(conn) ->
        conn
        |> put_session(:admin_return, "/admin/update?confirmed=1")
        |> put_session(:admin_return_at, System.os_time(:second))
        |> redirect(to: "/admin/update?confirm=1")

      true ->
        # (round P1) the newest asked again now — the updater installs the
        # newest when it runs, so the Activity note names that, not an old
        # check's; and recorded FIRST (OWASP: the attempt logged — a
        # database refusing stops it here, nothing asked of the server)
        newest =
          case Updates.check_now() do
            {:ok, v} -> v
            :error -> nil
          end

        # (the 80-item check, C5 — reproduced: "Update to X" from an older
        # check installed Y, released since: the updater installs the
        # newest) a newer one than the version tapped: shown, nothing asked
        tapped = params["version"]

        if is_binary(tapped) and is_binary(newest) and tapped != newest do
          redirect(conn, to: "/admin/update?newer=1")
        else
          asked(conn, newest)
        end
    end
  end

  # the newest known: asked of the server, unless a run began meanwhile
  defp asked(conn, newest) do
    # (round P2 — CWE-367: the time between check and act kept short)
    # the GitHub check took a while: another admin's update may have
    # begun meanwhile — never a second asked on top of it
    now = Updates.status()

    # (the run before — or none: the page waits for a NEW one)
    before = if now, do: now.id, else: "none"

    cond do
      now && now.state == "running" ->
        redirect(conn, to: "/admin/update")

      # (round P11) its status unreadable meanwhile — never a second asked
      is_nil(now) and Updates.unreadable?() ->
        redirect(conn, to: "/admin/update")

      true ->
        # (round P6) another admin's request for the same next run, its
        # run not begun yet: nothing more asked — this admin waits on it too
        case Updates.claim(before) do
          :already ->
            redirect(conn, to: waiting_on(before))

          {:ok, claim} ->
            ask(conn, AdminAuth.admin_identity(conn), newest, before, claim)
        end
    end
  end

  # the Activity note, then the request — the claim let go on every way out
  # but a request made (round P7 — CWE-772: a database refusing the note
  # raised past it, and every press for a minute asked nothing)
  defp ask(conn, by, newest, before, claim) do
    Admin.record!(by, "update", nil, newest)

    case Updates.request() do
      :ok ->
        redirect(conn, to: waiting_on(before))

      {:error, _} ->
        Updates.unclaim(claim)
        # (round P2 — facts: the attempt's outcome recorded too)
        Admin.record!(by, "update_not_started", nil, newest)
        redirect(conn, to: "/admin/update?error=request")
    end
  catch
    kind, reason ->
      Updates.unclaim(claim)
      :erlang.raise(kind, reason, __STACKTRACE__)
  end

  # (the 80-item check, C3 — reproduced: the status deleted by hand, then a
  # ?started= page reloaded or restored by the browser: "Starting the
  # update…", then a false "didn't start") the page after Update: the run
  # before, and when Update was tapped (the server's clock, ms) — the wait
  # counted from the tap, never from a reload
  defp waiting_on(before),
    do:
      "/admin/update?started=" <>
        before <> "&at=" <> Integer.to_string(System.os_time(:millisecond))

  # what's left of the time a run has to begin, from the tap — none: no wait
  # (a link without its time, older, or from ahead of this clock)
  defp wait_left(params) do
    with at when is_binary(at) <- params["at"],
         {at, ""} <- Integer.parse(at),
         ago = System.os_time(:millisecond) - at,
         true <- ago >= 0,
         left = Hoodride.Limits.admin_update_start_ms() - ago,
         true <- left > 0 do
      left
    else
      _ -> nil
    end
  end

  # GET /admin/update/card — this page again, for its own script (round P2:
  # the :admin_watch scope — the page drawing itself again isn't the admin
  # using it)
  def card(conn, params), do: page(conn, params)

  # GET /admin/update/status — the updater's last run, for the page's
  # script (null: none yet), and the version answering now
  def status(conn, _params) do
    # (round P11: an unreadable status said as such — its script asks on)
    json(conn, %{
      status: Updates.status(),
      unreadable: Updates.unreadable?(),
      running: Updates.running()
    })
  end

  defp body(lang, params) do
    status = Updates.status()
    running = Updates.running()
    running? = status != nil and status.state == "running"
    # (round P11) a status there that can't be read: watched like a run, no
    # Update offered, the fact said — and where to look (round P12: on every
    # card, hidden — its script shows it when a watched run's status turns
    # unreadable, never only on a fresh load)
    unreadable? = status == nil and Updates.unreadable?()
    # (round P1) the run before the request, as Update read it — "none", or
    # a run's id; anything else isn't one
    started = params["started"]
    left = wait_left(params)

    started =
      if is_binary(started) and started =~ ~r/\A(none|\d{1,20}-\d{1,10})\z/ and left != nil,
        do: started

    # (round P2) still WAITING for the asked-for run only while the last run
    # is the one before (or none): a newer one there is that run — running
    # (watched as any) or already over (nothing to wait for)
    started =
      cond do
        started == nil -> nil
        status == nil -> started
        started != "none" and status.id == started -> started
        true -> nil
      end

    started? = started != nil
    busy? = running? or started? or unreadable?
    # (the 80-item check, C4 — reproduced: "tap Update again" said with no
    # Update to tap) offered: set up, released, nothing going, a newer one
    offered? = Updates.set_up?() and Updates.released?() and not busy? and newer(running) != nil

    note =
      case params do
        # (round P14 — facts: GitHub may have answered — a 404, a limit, a tag
        # not ours — never "couldn't reach")
        %{"error" => "check"} ->
          failed(I18n.t(lang, "Couldn't get the newest version from GitHub — try again later."))

        # (precommit, WCAG 3.3.1: a refused tap said as its result — the
        # corner's note too — never only the card's standing note)
        %{"error" => "setup"} ->
          failed(
            I18n.t(
              lang,
              "Updates aren't set up on this server — run sudo bash deploy/setup.sh there once."
            )
          )

        %{"error" => "request"} ->
          failed(I18n.t(lang, "Couldn't start the update — try again."))

        %{"confirmed" => "1"} ->
          if offered?, do: ok(I18n.t(lang, "Confirmed — tap Update again.")), else: ""

        # (the 80-item check, C5) a newer one out than the version tapped
        %{"newer" => "1"} ->
          # (review of 2026.12.6: with an Update to tap, as "Confirmed" —
          # never beside another admin's run begun meanwhile)
          case offered? && newer(running) do
            v when v in [nil, false] ->
              ""

            v ->
              # (as ok/1, the version in a <bdi>: fill/2 escapes the words)
              ~s(<p class="admin-ok" role="status">) <>
                fill(I18n.t(lang, "{version} is out now — tap Update again."),
                  version: "<bdi>#{e(v)}</bdi>"
                ) <> "</p>"
          end

        %{"confirm" => "1"} ->
          if offered?, do: confirm_first(lang), else: ""

        _ ->
          ""
      end

    """
    <section class="admin-card admin-wide" id="update"#{watch(status, running? or unreadable?, started, left)}>
      <h2>#{e(I18n.t(lang, "Updates"))}</h2>
      #{note}
      <p>#{fill(I18n.t(lang, "Running: {version}"), version: ~s(<bdi id="update-running">#{e(running)}</bdi>))}</p>
      #{cond do
      not Updates.set_up?() -> if params["error"] == "setup", do: "", else: not_set_up(lang)
      not Updates.released?() -> ~s(<p class="admin-note" id="update-built">#{e(I18n.t(lang, "This version wasn't installed by an update: it was built on the server, or installed before updates existed. Update it once with deploy/deploy.sh on the server."))}</p>)
      true -> actions(lang, running, busy?)
    end}
      #{~s(<p class="admin-note" id="update-unreadable"#{if unreadable?, do: "", else: " hidden"}>#{e(I18n.t(lang, "The update's progress can't be read right now — still asking."))} #{e(I18n.t(lang, "On the server: journalctl -u hoodride-update"))}</p>)}
      #{steps(lang, status, started?)}
    </section>
    """
  end

  # the page's script watches: a run going (or just asked for — the one
  # before named, so a NEW one is waited for), and what to say meanwhile
  # (C3: data-start-ms what's left of the start time — counted from the tap)
  defp watch(status, running?, started, left) do
    if running? or started != nil do
      before = if started not in [nil, "none"], do: started, else: ""

      # (data-shown: the run as this page shows it — its script loads the
      # page again only when the run has moved on)
      shown = if status, do: Enum.join([status.id, status.step, status.state], " "), else: ""

      ~s( data-watch data-before="#{e(before)}" data-shown="#{e(shown)}" data-every-ms="#{Hoodride.Limits.admin_update_poll_ms()}" data-max-ms="#{Hoodride.Limits.admin_update_poll_max_ms()}" data-start-ms="#{left || Hoodride.Limits.admin_update_start_ms()}")
    else
      ""
    end
  end

  # the last check's newest, when newer than the running version — else nil
  defp newer(running) do
    case Updates.last_check() do
      {{:ok, newest}, _at} -> if Updates.newer?(newest, running), do: newest
      _ -> nil
    end
  end

  # (the 80-item check, C15 — reproduced: "This is the newest version."
  # stood for weeks after one check. Ubuntu's update-manager: "was up to date
  # when the last check occurred"; Windows Update: "Last checked") when
  defp checked(lang, at) do
    t = DateTime.from_unix!(at)

    ~s(<p class="admin-muted" id="update-checked">) <>
      fill(I18n.t(lang, "Last checked {time}"),
        time:
          ~s(<time datetime="#{DateTime.to_iso8601(t)}" data-clock>#{Calendar.strftime(t, "%Y-%m-%d %H:%M")} UTC</time>)
      ) <> "</p>"
  end

  # Check for updates, its answer, and Update (only to a NEWER release)
  defp actions(lang, running, busy?) do
    answer =
      case Updates.last_check() do
        {{:ok, newest}, at} ->
          if Updates.newer?(newest, running) do
            ~s(<p id="update-newest">#{fill(I18n.t(lang, "Newest release: {version}"), version: "<bdi>#{e(newest)}</bdi>")}</p>) <>
              if busy?,
                do: "",
                else: """
                <form method="post" action="/admin/update/start" class="admin-form">
                  #{csrf()}
                  <input type="hidden" name="version" value="#{e(newest)}">
                  <p class="admin-muted">#{e(I18n.t(lang, "The app restarts during the update; people are reconnected by themselves."))}</p>
                  <button type="submit" class="admin-button" id="update-start">#{fill(I18n.t(lang, "Update to {version}"), version: "<bdi>#{e(newest)}</bdi>")}</button>
                </form>
                """
          else
            ~s(<p id="update-newest">#{e(I18n.t(lang, "This is the newest version."))}</p>)
          end <> checked(lang, at)

        _ ->
          ""
      end

    check =
      if busy?,
        do: "",
        else: """
        <form method="post" action="/admin/update/check" class="admin-form">
          #{csrf()}
          <button type="submit" class="admin-link" id="update-check">#{e(I18n.t(lang, "Check for updates"))}</button>
        </form>
        """

    answer <> check
  end

  # the last run's steps, each marked done / now / stopped / to do, and
  # its result; asked for and not begun yet: "Starting…"
  defp steps(lang, status, started?) do
    # (round P2) signed out meanwhile — the admin session idle or over its
    # time during a long update (a restart alone keeps it: AdminAuth): said,
    # and the page stops asking
    # (the 80-item check, C9 — RFC 9110: a 500 is the server answering,
    # its own failure; the tunnel's 502/530 relays no answer)
    waiting =
      ~s(<p class="admin-muted" id="update-waiting"#{if started?, do: "", else: " hidden"}>#{e(I18n.t(lang, "Starting the update…"))}</p>) <>
        ~s(<p class="admin-note" id="update-restarting" hidden>#{e(I18n.t(lang, "No answer from the server — still asking."))}</p>) <>
        ~s(<p class="admin-note" id="update-error" hidden>#{e(I18n.t(lang, "The server answered with an error — still asking."))}</p>) <>
        ~s(<p class="admin-note" id="update-nostart" hidden>#{e(I18n.t(lang, "The update didn't start. On the server: systemctl status hoodride-update"))}</p>) <>
        ~s(<p class="admin-note" id="update-signedout" hidden>#{e(I18n.t(lang, "Signed out of the admin panel — sign in again to see the update."))} <a href="/admin/update">#{e(I18n.t(lang, "Sign in with Google"))}</a></p>)

    case status do
      nil ->
        waiting

      # (round P8 — a new run asked: the one before's steps and ending
      # cleared, never shown beside "Starting…" as if this one's — MAAS,
      # Oozie, NUnit: a new operation clears the last one's status)
      %{} when started? ->
        waiting

      %{} = s ->
        at = Enum.find_index(Updates.steps(), &(&1 == s.step)) || 0

        # (round P5) the newest not known yet (still asking GitHub, or it
        # ended there): the first step alone — no step named without its
        # version; (C11) asking the app first: that step alone
        steps =
          cond do
            s.step == "answers" -> ["answers"]
            s.to == "" -> ["check"]
            true -> Updates.steps()
          end

        items =
          steps
          |> Enum.with_index()
          |> Enum.map_join(fn {step, i} ->
            mark =
              cond do
                i < at -> "done"
                i > at -> "todo"
                s.state == "running" -> "now"
                s.state in ["done", "newest"] -> "done"
                true -> "stopped"
              end

            ~s(<li data-step="#{step}" class="update-#{mark}">#{e(step_label(lang, step, s))}</li>)
          end)

        # (a run that found nothing to do: its one step — no list of steps not taken)
        list =
          if s.state in ["newest", "built_here"],
            do: "",
            else: ~s(<ol class="admin-steps" id="update-steps">#{items}</ol>)

        # (never .admin-ok: admin.js takes that for a save's passing "Saved." —
        # a toast, removed from the page; this result stays)
        list <>
          ~s(<p id="update-result" class="#{if s.state in ["done", "newest"], do: "update-ok", else: "admin-note"}"#{if s.state == "running", do: " hidden", else: ""}>#{e(result(lang, s))}</p>) <>
          waiting
    end
  end

  defp step_label(lang, step, s) do
    v = s.to

    case step do
      "answers" -> I18n.t(lang, "Checking the app answers")
      "check" -> I18n.t(lang, "Finding the newest version")
      "download" -> sub(I18n.t(lang, "Downloading {version}"), version: v)
      "verify" -> I18n.t(lang, "Checking its signature")
      "settings" -> I18n.t(lang, "System settings")
      "install" -> sub(I18n.t(lang, "Installing {version}"), version: v)
      "copy" -> I18n.t(lang, "Copying the database")
      "changes" -> I18n.t(lang, "Database changes")
      "start" -> sub(I18n.t(lang, "Starting {version}"), version: v)
      "health" -> I18n.t(lang, "Checking it answers")
    end
  end

  # facts, not reasons (owner): what happened, and where to read more
  defp result(lang, s) do
    case s.state do
      "running" ->
        ""

      "done" ->
        sub(I18n.short(I18n.t(lang, "Updated to {version}.")), version: s.to)

      "newest" ->
        # (round P15 — update screens tie "up to date" to its check: Launchpad
        # 35009, GNOME Software 1298; this stays on the page — a later check
        # may find a newer one — so said as of that run, in the past tense)
        sub(I18n.short(I18n.t(lang, "No update: {version} was the newest version.")),
          version: s.from
        )

      # (round P5 — one rule for every way a rollback ends: what became of
      # the new version, by the step it ended at — its database changes
      # failed / it didn't start / it didn't answer — then what was done.
      # Each a whole sentence of its own, translated whole; facts, in the
      # past tense: true whatever came after)
      state when state in ["switched_back", "down", "not_stopped", "left_stopped"] ->
        Enum.join([what_became(lang, s), what_was_done(lang, s)], " ")

      "built_here" ->
        I18n.t(
          lang,
          "Not updated: this version wasn't installed by an update — update it once with deploy/deploy.sh on the server."
        )

      # (round P1) cut off part way — a reboot, a power cut, a kill
      "interrupted" ->
        I18n.t(
          lang,
          "The update was stopped part way. On the server: journalctl -u hoodride-update"
        )

      "failed" ->
        sub(
          I18n.t(
            lang,
            "Not updated — stopped at: {step}. On the server: journalctl -u hoodride-update"
          ),
          step: step_label(lang, s.step, s)
        )
    end
  end

  # what became of the new version, by the step the run ended at
  defp what_became(lang, s) do
    case s.step do
      "changes" -> sub(I18n.t(lang, "{new}'s database changes failed."), new: s.to)
      "start" -> sub(I18n.t(lang, "{new} didn't start."), new: s.to)
      _ -> sub(I18n.t(lang, "{new} didn't answer."), new: s.to)
    end
  end

  # what was done then (switch.sh's ending — AWS ECS: each its own state)
  defp what_was_done(lang, s) do
    on_server = I18n.t(lang, "On the server: journalctl -u hoodride-update")

    case s.state do
      "switched_back" ->
        sub(I18n.t(lang, "Switched back to {old}."), old: s.from)

      "down" ->
        sub(I18n.t(lang, "Switched back to {old}, which didn't answer."), old: s.from) <>
          " " <> on_server

      "not_stopped" ->
        I18n.t(lang, "The app couldn't be stopped, so nothing was switched back.") <>
          " " <> on_server

      "left_stopped" ->
        I18n.t(lang, "The app was left stopped.") <> " " <> on_server
    end
  end

  # plain text's slots filled (escaped once, where it's put in the page)
  defp sub(text, slots) do
    Enum.reduce(slots, text, fn {k, v}, acc -> String.replace(acc, "{#{k}}", v) end)
  end

  defp not_set_up(lang) do
    ~s(<p class="admin-note" id="update-setup">#{e(I18n.t(lang, "Updates aren't set up on this server — run sudo bash deploy/setup.sh there once."))}</p>)
  end

  # no recent Google confirmation: asked for one (a link — `form-action`
  # doesn't apply to links: AdminController.confirm_first)
  defp confirm_first(lang) do
    """
    #{failed(I18n.t(lang, "Confirm it's you with Google, then tap Update again."))}
    <p data-asks><a class="admin-button" href="/auth/google?admin=1">#{e(I18n.t(lang, "Continue with Google"))}</a></p>
    """
  end
end
