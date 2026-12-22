defmodule HoodrideWeb.BrandController do
  @moduledoc """
  GET /brand/:name — the admin's logo sizes and link-preview picture
  (Hoodride.BrandFiles): only its fixed names, from its own folder, by
  versioned address: an address naming a version still kept (the current
  one, or the one before it) is kept a year — its bytes never change, a new
  picture is a new address; any other address gets the current picture,
  "no-cache".
  Public: the browser tab, the home screen and link previews ask for them
  before anyone signs in.
  """
  use HoodrideWeb, :controller

  alias Hoodride.BrandFiles

  # sobelow_skip ["Traversal.FileModule", "XSS.ContentType", "XSS.SendResp"]
  def show(conn, %{"name" => name} = params) do
    # (a file gone between the look and the read — another admin's save or
    # reset: the app's own, not a 404: round 4)
    with {which, path} <- BrandFiles.file_for(name, params["v"]) || own(name),
         {which, path, {:ok, bytes}} <- read_or_own(name, which, path) do
      conn
      # (a picture's type alone: no "charset", which only text has — round 38)
      |> put_resp_content_type(type(path), nil)
      |> put_resp_header("cache-control", cache(which))
      |> put_resp_header("x-content-type-options", "nosniff")
      |> send_resp(200, bytes)
    else
      _ -> send_resp(conn, 404, "")
    end
  end

  # a picture whose file is gone (the database restored without the brand
  # folder, say): the app's own, asked for fresh — never a 404 for every
  # icon (round 3)
  @own %{
    # (an admin's logo gone: the car alone — never "HOOD RIDE" lettered on
    # an install that may be renamed: round 59)
    "icon-512.png" => "icon-plain-512.png",
    "icon-192.png" => "icon-plain-192.png",
    "icon-180.png" => "icon-plain-180.png",
    "icon-32.png" => "icon-plain-192.png",
    "preview.png" => "og.png",
    "preview.jpg" => "og.png",
    # (the admin's car or raised hand gone: the app's own)
    "car.png" => "car.png",
    "hand.png" => "hand.svg"
  }
  defp own(name) do
    case @own[name] do
      nil -> nil
      file -> {:current, Application.app_dir(:hoodride, Path.join("priv/static", file))}
    end
  end

  defp read_or_own(name, which, path) do
    case read(name, path) do
      {:ok, bytes} ->
        {which, path, {:ok, bytes}}

      _ ->
        with {:current, own} <- own(name),
             {:ok, bytes} <- read(name, own),
             do: {:current, own, {:ok, bytes}}
    end
  end

  # A picture's bytes: read from disk once, then from memory — an open
  # address, unbudgeted: every ask read the whole file (each up to
  # Limits.brand_file_bytes), a made-up ?v= past Cloudflare's cache each
  # time (round 45; the project's rule for open pages: no disk read per
  # request). A version's file never changes (its version in its name), so
  # its path is its key. In an ETS table (not persistent_term: two versions
  # on disk, asked in turn, would replace it at every ask — each a pass over
  # every process). Bounded: only the eight names, only paths on disk when
  # read (the current, the one before — BrandFiles' pruning — and the app's
  # own); at a name's next new path its entries whose file is gone are
  # dropped — until then one may outlive its file (a preview gone from PNG
  # to JPEG keeps its PNG's), never more than a few times
  # Limits.brand_file_bytes in all.
  @table :brand_bytes

  @doc "The pictures' bytes' table (Application.start)."
  def init_table do
    Hoodride.ETS.new(@table, [:named_table, :public, :set, read_concurrency: true])
    :ok
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp read(name, path) do
    case :ets.lookup(@table, {name, path}) do
      [{_, bytes}] ->
        {:ok, bytes}

      [] ->
        with {:ok, bytes} <- File.read(path) do
          for {{^name, other}, _} <- :ets.match_object(@table, {{name, :_}, :_}),
              not File.regular?(other),
              do: :ets.delete(@table, {name, other})

          :ets.insert(@table, {{name, path}, bytes})
          {:ok, bytes}
        end
    end
  end

  defp type(path) do
    case Path.extname(path) do
      ".jpg" -> "image/jpeg"
      # (the app's own raised hand, when the admin's is gone)
      ".svg" -> "image/svg+xml"
      _ -> "image/png"
    end
  end

  # that version's own bytes: a year; anything else: asked fresh each time
  defp cache(:exact), do: "public, max-age=31536000, immutable"
  defp cache(:current), do: "no-cache"
end
