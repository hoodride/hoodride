defmodule HoodrideWeb.AdminBrandController do
  @moduledoc """
  The admin's Look card (admin batch 2 — owner, 2026-12-11): the app's
  name and color (Hoodride.Brand), its logo and the link preview's
  picture (Hoodride.BrandFiles — drawn at each size in the admin's browser,
  admin.js, and sent as one form; checked here by their bytes), the
  preview's line; each back to the app's own. Admins only (the router's
  :admin_only). The pictures come as a multipart form read only on their
  own routes (:admin_upload, Limits.brand_upload_bytes) — the token in the
  x-csrf-token header (Phoenix's protect_from_forgery reads it there).
  """
  use HoodrideWeb, :controller

  # a save the database refuses: "try again" on Home — never a crash page
  # (round 9); pages (GET) as before
  def action(conn, _opts) do
    apply(__MODULE__, action_name(conn), [conn, conn.params])
  rescue
    e ->
      cond do
        conn.method != "POST" or not Hoodride.Repo.down?(e) ->
          reraise(e, __STACKTRACE__)

        # (the logo and preview uploads are fetch()es: a refusal they read —
        # a redirect, followed, read as "saved": round 10)
        action_name(conn) in [:logo, :preview, :icon] ->
          # (when to try again: 2 or 3 s, as every "busy" — round 43)
          conn
          |> put_resp_header("retry-after", HoodrideWeb.CurrentUser.retry_after())
          |> put_status(503)
          |> json(%{error: "busy"})

        true ->
          redirect(conn, to: "/admin?error=failed")
      end
  end

  alias Hoodride.{Brand, BrandFiles}
  alias HoodrideWeb.AdminAuth

  # POST /admin/look/name
  def name(conn, %{"name" => name}) when is_binary(name) do
    case Brand.save_name(name, AdminAuth.admin_identity(conn)) do
      :ok -> saved(conn)
      _ -> redirect(conn, to: "/admin?error=name")
    end
  end

  def name(conn, _params), do: redirect(conn, to: "/admin?error=name")

  # POST /admin/look/accent
  def accent(conn, %{"accent" => hex}) when is_binary(hex) do
    case Brand.save_accent(hex, AdminAuth.admin_identity(conn)) do
      :ok -> saved(conn)
      {:error, why} -> redirect(conn, to: "/admin?error=" <> Atom.to_string(why))
    end
  end

  def accent(conn, _params), do: redirect(conn, to: "/admin?error=color")

  # POST /admin/look/preview-line
  def preview_line(conn, %{"line" => line}) when is_binary(line) do
    case Brand.save_preview_line(line, AdminAuth.admin_identity(conn)) do
      :ok -> saved(conn)
      {:error, :text} -> redirect(conn, to: "/admin?error=text")
      _ -> redirect(conn, to: "/admin?error=line")
    end
  end

  def preview_line(conn, _params), do: redirect(conn, to: "/admin?error=line")

  # POST /admin/look/reset — what: name | accent | logo | preview
  def reset(conn, %{"what" => what}) do
    by = AdminAuth.admin_identity(conn)

    case what do
      "name" -> Brand.reset_name(by)
      "accent" -> Brand.reset_accent(by)
      "logo" -> BrandFiles.reset_logo(by)
      "preview" -> BrandFiles.reset_preview(by)
      "car" -> BrandFiles.reset_icon("car", by)
      "hand" -> BrandFiles.reset_icon("hand", by)
      _ -> :ok
    end

    saved(conn)
  end

  def reset(conn, _params), do: saved(conn)

  # POST /admin/look/logo — i512, i192, i180, i32 (PNG files) → JSON
  def logo(conn, params) do
    files =
      for {k, s} <- [{"i512", 512}, {"i192", 192}, {"i180", 180}, {"i32", 32}],
          into: %{},
          do: {s, bytes(params[k])}

    case BrandFiles.save_logo(files, AdminAuth.admin_identity(conn)) do
      :ok -> json(conn, %{ok: true})
      _ -> conn |> put_status(422) |> json(%{error: "logo"})
    end
  end

  # POST /admin/look/preview — image (1200×630 PNG or JPEG) → JSON
  def preview(conn, params) do
    case BrandFiles.save_preview(bytes(params["image"]), AdminAuth.admin_identity(conn)) do
      :ok -> json(conn, %{ok: true})
      _ -> conn |> put_status(422) |> json(%{error: "preview"})
    end
  end

  # POST /admin/look/icon — kind (car | hand), image (a PNG, its longest
  # side Limits.brand_icon_px) → JSON (next batch, owner OK 2026-12-20)
  def icon(conn, params) do
    kind = params["kind"]
    by = AdminAuth.admin_identity(conn)

    case BrandFiles.save_icon(kind, bytes(params["image"]), by) do
      :ok -> json(conn, %{ok: true})
      _ -> conn |> put_status(422) |> json(%{error: "icon"})
    end
  end

  # an uploaded file's bytes (Plug wrote it to a temporary file), or nil
  # sobelow_skip ["Traversal.FileModule"]
  defp bytes(%Plug.Upload{path: path}) do
    case File.read(path) do
      {:ok, b} -> b
      _ -> nil
    end
  end

  defp bytes(_), do: nil

  # POST /admin/legal — who runs it (Hoodride.Legal): operator, email,
  # country, server_country, privacy_url, terms_url; blank: the default
  def legal(conn, params) do
    fields = Map.take(params, ~w(operator email country server_country privacy_url terms_url))

    case Hoodride.Legal.save(fields, AdminAuth.admin_identity(conn)) do
      :ok ->
        redirect(conn, to: "/admin?saved=legal")

      {:error, :failed} ->
        redirect(conn, to: "/admin?error=failed")

      {:error, f} ->
        redirect(conn, to: "/admin?" <> URI.encode_query(%{"error" => "legal", "which" => f}))
    end
  end

  defp saved(conn), do: redirect(conn, to: "/admin?saved=look")
end
