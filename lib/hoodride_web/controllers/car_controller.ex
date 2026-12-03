defmodule HoodrideWeb.CarController do
  @moduledoc """
  "Your car" (ARCHITECTURE.md): GET /api/car — your own car AND payment
  methods ("Payment I accept", owner 2026-12-02 — Hoodride.Payments), for
  Settings and the go-online check; POST /api/car — save the car; POST
  /api/payments — save the payment methods. Read only when asked (opening
  Settings, going online), never on the busy paths. Who else sees it is the
  name lookup's business (WorldChannel `reveal`, rides, /api/state): riders
  only.
  """
  use HoodrideWeb, :controller

  alias Hoodride.Accounts

  def show(%{assigns: %{current_user: %{id: id}}} = conn, _params) do
    case Accounts.driving_profile(id) do
      {:ok, profile} -> json(conn, profile)
      {:error, :unavailable} -> busy(conn)
    end
  end

  def show(conn, _params), do: unauthenticated(conn)

  # JSON only, its fields only from it — never the address
  def update(%{assigns: %{current_user: %{id: id}}} = conn, _params) do
    if HoodrideWeb.JsonBody.json?(conn),
      do: save(conn, id, HoodrideWeb.JsonBody.object(conn)),
      else: HoodrideWeb.JsonBody.refuse(conn)
  end

  def update(conn, _params), do: unauthenticated(conn)

  defp save(conn, id, car) do
    case Accounts.set_car(id, car) do
      {:ok, car} ->
        json(conn, %{car: car})

      {:error, :invalid, fields} ->
        conn |> put_status(400) |> json(%{error: "invalid", fields: fields})

      {:error, :unavailable} ->
        busy(conn)
    end
  end

  # POST /api/payments {"payments": [...]}: JSON only, its one field only —
  # never the address. Refused: which tags and why (the app says so beside
  # each), or "count"/"bad" — nothing changes
  def payments(%{assigns: %{current_user: %{id: id}}} = conn, _params) do
    if HoodrideWeb.JsonBody.json?(conn),
      do: save_payments(conn, id, Map.get(HoodrideWeb.JsonBody.object(conn), "payments")),
      else: HoodrideWeb.JsonBody.refuse(conn)
  end

  def payments(conn, _params), do: unauthenticated(conn)

  defp save_payments(conn, id, tags) do
    case Accounts.set_payments(id, tags) do
      {:ok, kept} ->
        json(conn, %{payments: kept})

      {:error, :invalid, which} when is_list(which) ->
        tags = for {i, why} <- which, do: %{index: i, why: why}
        conn |> put_status(400) |> json(%{error: "invalid", tags: tags})

      {:error, :invalid, why} ->
        conn |> put_status(400) |> json(%{error: Atom.to_string(why)})

      {:error, :unavailable} ->
        busy(conn)
    end
  end

  defp unauthenticated(conn), do: conn |> put_status(401) |> json(%{error: "unauthenticated"})

  # the database couldn't answer: try again (the app says so)
  defp busy(conn), do: conn |> put_status(503) |> json(%{error: "busy"})
end
