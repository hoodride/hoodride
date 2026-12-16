defmodule HoodrideWeb.BannedGate do
  @moduledoc """
  (And, with approvals "Everyone" on, a session told "waiting": the same,
  its waiting screen only — 403 `{"error": "approval"}`.)

  A banned account's session (admin batch 2 — Hoodride.Moderation;
  HoodrideWeb.Auth.sign_in/2 marks it) reaches only what its banned screen
  needs: its state (the reason, its appeal), the appeal itself, deleting
  the account, signing out, its own photo — and the app's own reports
  (CSP, errors) and health check. Anything else: 403 `{"error": "banned"}` — the map's
  connection pass, chats, blocks, the car… The server refuses, not only
  the screen.

  The mark is the session's (signed and encrypted: it can't be made up or
  taken off). A ban lifted meanwhile: /api/state reads the account, sees
  it, and takes the mark off (AuthController.state).
  """
  @behaviour Plug
  import Plug.Conn

  @open MapSet.new([
          "/api/state",
          "/api/me",
          "/api/appeal",
          "/api/apply",
          "/api/logout",
          "/api/account/delete",
          "/api/health",
          "/api/csp-report",
          "/api/client-error",
          "/api/dev_login"
        ])

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    cond do
      conn.assigns[:current_user] == nil ->
        conn

      # applying to drive: the waiting screen's, never the banned one's (a
      # crafted apply queued them for when the ban was lifted: round 40)
      conn.request_path == "/api/apply" and get_session(conn, :banned) == true ->
        refuse(conn, "banned")

      MapSet.member?(@open, conn.request_path) ->
        conn

      # its own photo (the screen shows it): no one else's (review round 1)
      conn.request_path == conn.assigns.current_user[:photo] ->
        conn

      get_session(conn, :banned) == true ->
        refuse(conn, "banned")

      # approvals "Everyone" (Hoodride.Approvals): told "waiting"
      # (AuthController) — its screen only, while the setting stands; never
      # checked yet for this generation (a session that skipped /api/state
      # — review round 2): the account read once, the answer noted
      Hoodride.Approvals.mode() == "everyone" ->
        everyone(conn)

      true ->
        conn
    end
  end

  defp everyone(conn) do
    epoch = Hoodride.Approvals.epoch()

    cond do
      get_session(conn, :approval_pending) == true ->
        refuse(conn, "approval")

      get_session(conn, :approval_ok) == epoch ->
        conn

      true ->
        id = conn.assigns.current_user.id

        case standing(id) do
          # (when to try again: 2 or 3 s, as every "busy" — round 43)
          :unavailable ->
            conn
            |> put_resp_content_type("application/json")
            |> put_resp_header("retry-after", HoodrideWeb.CurrentUser.retry_after())
            |> send_resp(503, ~s({"error":"busy"}))
            |> halt()

          # (approved on the account: noted; an admin: passed, never
          # noted — a removed admin is checked again: round 3)
          :approved ->
            put_session(conn, :approval_ok, epoch)

          # (and its reading handed on for this request — conn.assigns,
          # Plug's way: the connection pass uses it rather than asking the
          # database again; a busy moment between the two was a crash page —
          # rounds 48, 49)
          :admin ->
            assign(conn, :gate_standing, :admin)

          :no ->
            # (in a ride: never cut — not noted, checked again after)
            if Hoodride.Rides.ride_id_of_user(id) != nil,
              do: assign(conn, :gate_standing, :ride),
              else: conn |> put_session(:approval_pending, true) |> refuse("approval")
        end
    end
  end

  # the account read, and (an admin?) the admins list — either not
  # answering: :unavailable, "busy" (round 4: an admin's request crashed)
  defp standing(id) do
    acct = Hoodride.Accounts.get_user(id)

    cond do
      acct != nil and Hoodride.Approvals.approved_on_account?(acct) -> :approved
      acct != nil and Hoodride.Approvals.approved?(acct) -> :admin
      true -> :no
    end
  rescue
    e -> if Hoodride.Repo.down?(e), do: :unavailable, else: reraise(e, __STACKTRACE__)
  end

  defp refuse(conn, why) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(403, ~s({"error":"#{why}"}))
    |> halt()
  end
end
