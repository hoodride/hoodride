defmodule HoodrideWeb.DashboardBackPage do
  @moduledoc """
  "← Admin" in the server dashboard's menu: back to the admin panel in one
  tap (owner, 2026-12-11 — the dashboard felt apart from the panel).
  LiveDashboard has no "back to my app" link of its own; its documented
  way to add to its menu is a page of ours (`Phoenix.LiveDashboard.PageBuilder`,
  the router's `additional_pages`) — this one only sends you to /admin.
  """
  use Phoenix.LiveDashboard.PageBuilder

  @impl true
  def menu_link(_session, _capabilities), do: {:ok, "← Admin"}

  @impl true
  def mount(_params, _session, socket), do: {:ok, Phoenix.LiveView.redirect(socket, to: "/admin")}

  @impl true
  def render(assigns) do
    ~H"""
    <p><a href="/admin">← Admin</a></p>
    """
  end
end
