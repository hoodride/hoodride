defmodule HoodrideWeb.AdmissionJoinTest do
  @moduledoc """
  Memory short (Hoodride.Admission): a NEW person's connection is answered
  "busy" at every join — with a window to come back in — and closed (an
  open connection holds memory too). It's never registered: it doesn't
  count toward the backstop, and doesn't fence the account's other device.
  Someone still around gets in as always. (Refused at the join, not the
  connect: a browser hides why a connection was refused — WHATWG — so the
  app could never tell "busy" from "no signal".)
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint HoodrideWeb.Endpoint

  alias Hoodride.Admission

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Hoodride.Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Hoodride.Repo, {:shared, self()})
    Hoodride.TestHelpers.scrub_live_state()
    on_exit(fn -> Admission.reset() end)
    :ok
  end

  defp user(key) do
    {:ok, u} =
      Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: key, name: key})

    u
  end

  defp connect_as(u) do
    {:ok, socket} =
      connect(HoodrideWeb.UserSocket, %{},
        connect_info: %{session: Hoodride.TestHelpers.session_for(u.id)}
      )

    socket
  end

  test "memory short: someone new is told busy at both joins, with a window, and closed" do
    Admission.force(true)
    u = user("aj-new")
    socket = connect_as(u)

    assert {:error, %{reason: "busy", retry_min_ms: min, retry_max_ms: max}} =
             join(socket, "world", %{})

    assert {min, max} == Admission.retry_window()
    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}

    assert {:error, %{reason: "busy"}} = join(socket, "user:#{u.id}", %{v: 4})
    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}

    # never counted, never registered as the account's device
    assert Registry.lookup(Hoodride.SocketStamps, u.id) == []
    assert Registry.lookup(Hoodride.UserChannels, u.id) == []
    refute Hoodride.Geo.connected?(u.id)
  end

  test "memory short: a new connection that never joins is closed after the usual deadline" do
    saved = Hoodride.TestHelpers.save_env([:join_deadline_ms])
    on_exit(fn -> Hoodride.TestHelpers.restore_env(saved) end)
    Application.put_env(:hoodride, :join_deadline_ms, 50)
    Admission.force(true)
    _socket = connect_as(user("aj-idle"))
    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}, 1_000
  end

  test "memory short: someone back within the grace joins as always" do
    Admission.force(true)
    u = user("aj-back")
    Hoodride.Geo.user_disconnected(u.id)
    socket = connect_as(u)
    assert {:ok, _, _} = join(socket, "world", %{})
    assert {:ok, _, _} = join(socket, "user:#{u.id}", %{v: 4})
    refute_received %Phoenix.Socket.Broadcast{event: "disconnect"}
  end

  test "memory fine: nothing changes" do
    u = user("aj-fine")
    socket = connect_as(u)
    assert {:ok, _, _} = join(socket, "world", %{})
    assert {:ok, _, _} = join(socket, "user:#{u.id}", %{v: 4})
  end

  test "it turns on while someone is connected: they're not touched" do
    u = user("aj-on")
    socket = connect_as(u)
    assert {:ok, _, _} = join(socket, "world", %{})
    Admission.force(true)
    # (their own user channel, joined after: let in — the decision was made
    # at connect, before it turned on; a refusal is only ever decided there)
    assert {:ok, _, _} = join(socket, "user:#{u.id}", %{v: 4})
    refute_received %Phoenix.Socket.Broadcast{event: "disconnect"}
  end

  # Phoenix stops the channel process after a refused join and calls its
  # terminate/2 (Phoenix.Channel.Server: {:error, reply} → {:stop,
  # :shutdown}) — the user channel's "gone: start the grace" ran for someone
  # who was never on: told busy once, they were "back within the grace" at
  # the next try and let in (journey memorybusy, 2026-12-01). Called
  # directly: Phoenix hands back no pid for a refused join to wait on.
  test "a refused join never starts a grace (the next try is still someone new)" do
    Admission.force(true)
    u = user("aj-again")
    refused = %Phoenix.Socket{joined: false, assigns: %{user_id: u.id, busy: true}}
    HoodrideWeb.UserChannel.terminate(:shutdown, refused)
    assert Hoodride.Geo.grace_since(u.id) == nil
    assert Admission.refuse?(u.id)

    # one that did join: gone, the grace starts as always
    joined = %Phoenix.Socket{joined: true, assigns: %{user_id: u.id}}
    HoodrideWeb.UserChannel.terminate(:shutdown, joined)
    assert Hoodride.Geo.grace_since(u.id) != nil
  end
end
