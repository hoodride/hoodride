defmodule HoodrideWeb.SessionGate do
  @moduledoc """
  Checked FIRST in every channel join (before HoodrideWeb.JoinBudget):

    1. still signed in? The sign-in this socket was made from must still
       exist (Hoodride.SessionTokens). Phoenix subscribes a socket to its
       account's "disconnect" topic only AFTER connect/3 returns, so a
       socket that connected while a sign-out (or an account deletion) ran
       can miss that message — it is refused here at its first join, with
       `signed_out`, and closed. (Before, a connection pass made during a
       sign-out stayed valid for a day: server review, 2026-11-08.) Not
       known (not in memory, the database not answering): `busy`, as in 3
       — never `signed_out` (sign-in review, 2026-12-05).
    2. a socket that lost the session (Hoodride.SessionStamp: an automatic
       reconnect while a newer choice exists) is refused with
       `session_moved` and closed. Its app shows "Use here".
    3. memory short when it connected, and someone new (Hoodride.Admission):
       `busy`, with `retry_min_ms`/`retry_max_ms` — the app comes back at a
       random moment in that window — and closed: an open connection holds
       memory too.

  Closed by the server too, because Phoenix's client re-tries a refused join
  while its socket is open — an old app or a script would otherwise keep
  asking. Refused here, it spends no join budget and joins nothing.
  """

  @spec check(Phoenix.Socket.t()) :: :ok | {:error, map}
  def check(%Phoenix.Socket{assigns: assigns} = socket) do
    sign_in = HoodrideWeb.Auth.sign_in_state(assigns.user_id, assigns[:token_hash])

    cond do
      sign_in == :out ->
        refuse(socket, "signed_out")

      # the sign-in couldn't be checked (the database didn't answer): as
      # "busy" below — the app comes back later; never "signed_out" (it
      # said so: sign-in review, 2026-12-05)
      sign_in == :unavailable ->
        {min, max} = Hoodride.Admission.retry_window()
        refuse(socket, "busy", %{retry_min_ms: min, retry_max_ms: max})

      assigns[:moved] == true ->
        refuse(socket, "session_moved")

      assigns[:busy] == true ->
        {min, max} = Hoodride.Admission.retry_window()
        refuse(socket, "busy", %{retry_min_ms: min, retry_max_ms: max})

      true ->
        :ok
    end
  end

  defp refuse(socket, reason, extra \\ %{}) do
    # the transport writes this join's reply first, then reads this
    send(socket.transport_pid, %Phoenix.Socket.Broadcast{
      topic: "user_socket:#{socket.assigns.user_id}",
      event: "disconnect",
      payload: %{}
    })

    {:error, Map.put(extra, :reason, reason)}
  end
end
