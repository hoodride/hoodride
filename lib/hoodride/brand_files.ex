defmodule Hoodride.BrandFiles do
  @moduledoc """
  The admin's logo and link-preview picture (admin batch 2 — owner,
  2026-12-11; the admin's Look card). No image library: the admin's
  browser draws each size from the picture they pick (admin.js, a canvas)
  — the logo at 512, 192 and 180 px (home screens: the web manifest,
  Apple's touch icon) and 32 (the browser tab), the preview at 1200×630
  (Open Graph's recommended size) — and sends them in one form.

  The server keeps a picture only if its BYTES say it's a PNG (the icons)
  or a PNG or JPEG (the preview) of exactly the size asked, within
  Limits.brand_file_bytes — never what a header or a file name says
  (OWASP's File Upload Cheat Sheet: check the content, the size, store
  under the app's own names). Kept beside the database (`:brand_dir`)
  under the app's own names WITH their version (stored_name/2), written
  whole then moved into place; the version — the start of the files'
  SHA-256 — goes in the settings, and in every address (`?v=`), so a
  phone's saved copy is replaced when the picture is, and an address
  only ever names its own bytes. Never set (or reset): the app's own
  icons and preview.

  The admin's own car and raised-hand pictures (next batch, owner OK
  2026-12-20) the same way: one each, drawn in the admin's browser with
  its shape kept — the longest side Limits.brand_icon_px, the other at
  least half of it — a see-through PNG within Limits.brand_icon_bytes;
  shown wherever the app shows its car or ✋ (the app's own: car.png,
  hand.svg). Separate from the logo: a logo may hold words — never the car.

  Served by HoodrideWeb.BrandController (only these names).
  """
  alias Hoodride.{Admin, Limits}

  @sizes [512, 192, 180, 32]
  @names ~w(icon-512.png icon-192.png icon-180.png icon-32.png preview.png preview.jpg car.png hand.png)
  @app_icons ~w(car hand)

  @doc "The logo's sizes in pixels (square) — admin.js draws each (the page's data-sizes)."
  def sizes, do: @sizes

  @doc """
  The size an iPhone puts on its home screen (the page's apple-touch-icon),
  drawn on white: iOS shows see-through as black — a wide or see-through
  logo came out on black bars (round 40). The others keep see-through.
  """
  def opaque_size, do: 180

  @doc "Where the files live."
  def dir, do: Application.fetch_env!(:hoodride, :brand_dir)

  @doc "A name that may be served (the fixed ones), or nil."
  def file_name(name) when name in @names, do: name
  def file_name(_), do: nil

  @doc "The admin's logo at `size`, by its version (`Admin.setting(\"logo\")`)."
  def icon_at(v, size) when is_binary(v) and size in @sizes, do: "/brand/icon-#{size}.png?v=" <> v

  @doc """
  The icon of `size` px: the admin's (versioned) or the app's own — Hood
  Ride's, "HOOD RIDE" lettered under the car, while the app keeps its own
  name; renamed without a logo, the car alone (icon-plain-*: owner,
  2026-12-12 — round 59).
  """
  def icon(size) when size in @sizes do
    case Admin.setting("logo") do
      nil when size != 32 ->
        if Hoodride.Brand.own_name?(), do: "icon-#{size}.png", else: "icon-plain-#{size}.png"

      # (no 32 px file of the app's own — its tab icon is favicon.ico: the
      # car alone at 192, as a gone logo's 32 — round 63)
      nil ->
        "icon-plain-192.png"

      v ->
        icon_at(v, size)
    end
  end

  @doc """
  The version file `name` is served under now (its `?v=`), or nil (not
  set). An address naming a version file still kept (this one, or the one
  before — prune/2 keeps it) is kept a year, its bytes never changing; a
  made-up one gets the current picture, asked for fresh each time (review
  round 1: a year-long copy under any address outlived a picture changed
  back).
  """
  def current_version("icon-" <> _), do: Admin.setting("logo")

  def current_version("preview." <> kind) do
    case Admin.setting("preview_image") do
      ^kind <> ":" <> v -> v
      _ -> nil
    end
  end

  def current_version(name) when name in ["car.png", "hand.png"],
    do: Admin.setting(Path.basename(name, ".png") <> "_icon")

  def current_version(_), do: nil

  @doc "The tab icon, when the admin set a logo (else the app's favicon.ico)."
  def favicon do
    if v = Admin.setting("logo"), do: "/brand/icon-32.png?v=" <> v
  end

  @doc """
  The preview picture's address (versioned), or nil (the app's own) — nil
  too when its file is gone (the database restored without the brand
  folder): its address served Hood Ride's banner on a renamed install; the
  page's own choice instead (PageController — round 59).
  """
  def preview do
    with {name, v} <- preview_file(Admin.setting("preview_image")),
         true <- File.regular?(Path.join(dir(), stored_name(name, v))) do
      "/brand/" <> name <> "?v=" <> v
    else
      _ -> nil
    end
  end

  @doc "The admin's preview picture's size in bytes, or nil (the app's own, or its file gone)."
  def preview_bytes do
    with {name, v} <- preview_file(Admin.setting("preview_image")),
         {:ok, %{size: size}} <- File.stat(Path.join(dir(), stored_name(name, v))) do
      size
    else
      _ -> nil
    end
  end

  defp preview_file("png:" <> v), do: {"preview.png", v}
  defp preview_file("jpg:" <> v), do: {"preview.jpg", v}
  defp preview_file(_), do: nil

  @doc """
  Saves the logo — `%{512 => png, 192 => png, 180 => png, 32 => png}` —
  every size checked first → :ok | {:error, :logo}. Recorded.
  """
  def save_logo(files, by) when is_map(files) and is_binary(by) do
    if Enum.all?(@sizes, &png_of?(files[&1], &1, &1)) do
      v = version(Enum.map(@sizes, &files[&1]))

      one_at_a_time(fn ->
        old = Admin.setting("logo")
        for s <- @sizes, do: :ok = put(stored_name("icon-#{s}.png", v), files[s])
        hook(:written)
        # (the setting and its record: both or neither — round 10)
        :ok = Admin.save_setting("logo", v, by, "logo")
        for s <- @sizes, do: prune("icon-#{s}.png", [v, old])
      end)

      :ok
    else
      {:error, :logo}
    end
  end

  def save_logo(_files, _by), do: {:error, :logo}

  @doc "Back to the app's own icons (their files deleted — round 3)."
  def reset_logo(by) do
    one_at_a_time(fn ->
      :ok = Admin.save_setting("logo", nil, by, "logo")
      for s <- @sizes, do: prune("icon-#{s}.png", [])
    end)

    :ok
  end

  @doc """
  The admin's own car or raised-hand picture (`kind`: "car" | "hand"): its
  address (versioned), or nil — the app's own. Nil too when its file is
  gone (the database restored without the brand folder — as preview/0).
  """
  def app_icon(kind) when kind in @app_icons do
    name = kind <> ".png"

    with v when is_binary(v) <- current_version(name),
         true <- File.regular?(Path.join(dir(), stored_name(name, v))) do
      "/brand/" <> name <> "?v=" <> v
    else
      _ -> nil
    end
  end

  @doc """
  The admin's own car or raised hand's width and height, read from its PNG
  (cleanup batch — web.dev: an image's own size on its tag, so its box is
  kept before it loads), or nil — none set, or unreadable.
  """
  def app_icon_size(kind) when kind in @app_icons do
    name = kind <> ".png"

    with v when is_binary(v) <- current_version(name),
         {:ok, f} <- :file.open(Path.join(dir(), stored_name(name, v)), [:read, :binary, :raw]),
         {:ok, head} <- read_and_close(f, 24),
         <<137, 80, 78, 71, 13, 10, 26, 10, 13::32, "IHDR", w::32, h::32>> <- head do
      {w, h}
    else
      _ -> nil
    end
  end

  defp read_and_close(f, n) do
    head = :file.read(f, n)
    :file.close(f)
    head
  end

  @doc """
  Saves the car or raised-hand picture → :ok | {:error, :icon}: a PNG, by
  its bytes, its longest side Limits.brand_icon_px and the other at least
  half of it, within Limits.brand_icon_bytes. Recorded.
  """
  def save_icon(kind, bytes, by) when kind in @app_icons and is_binary(bytes) and is_binary(by) do
    if app_icon_png?(bytes) do
      name = kind <> ".png"
      v = version([bytes])

      one_at_a_time(fn ->
        old = current_version(name)
        :ok = put(stored_name(name, v), bytes)
        hook(:written)
        :ok = Admin.save_setting(kind <> "_icon", v, by, kind <> "_icon")
        prune(name, [v, old])
      end)

      :ok
    else
      {:error, :icon}
    end
  end

  def save_icon(_kind, _bytes, _by), do: {:error, :icon}

  @doc "Back to the app's own car or raised hand (its files deleted)."
  def reset_icon(kind, by) when kind in @app_icons do
    one_at_a_time(fn ->
      :ok = Admin.save_setting(kind <> "_icon", nil, by, kind <> "_icon")
      prune(kind <> ".png", [])
    end)

    :ok
  end

  # a PNG whose longest side is the icon's, the other at least half of it
  defp app_icon_png?(
         <<137, 80, 78, 71, 13, 10, 26, 10, 13::32, "IHDR", w::32, h::32, _::binary>> = b
       ) do
    px = Limits.brand_icon_px()

    max(w, h) == px and min(w, h) * 2 >= px and byte_size(b) <= Limits.brand_icon_bytes()
  end

  defp app_icon_png?(_), do: false

  @doc "Saves the preview picture (1200×630 PNG or JPEG) → :ok | {:error, :preview}."
  def save_preview(bytes, by) when is_binary(bytes) and is_binary(by) do
    kind =
      cond do
        png_of?(bytes, Limits.preview_width(), Limits.preview_height()) -> "png"
        jpeg_of?(bytes, Limits.preview_width(), Limits.preview_height()) -> "jpg"
        true -> nil
      end

    if kind do
      v = version([bytes])

      one_at_a_time(fn ->
        old = Admin.setting("preview_image")
        :ok = put(stored_name("preview." <> kind, v), bytes)
        hook(:written)
        :ok = Admin.save_setting("preview_image", kind <> ":" <> v, by, "preview_image")
        # (both kinds: a PNG after a JPEG leaves no old JPEG — round 3)
        for k <- ["png", "jpg"],
            do: prune("preview." <> k, [k == kind && v, version_of_kind(old, k)])
      end)

      :ok
    else
      {:error, :preview}
    end
  end

  def save_preview(_bytes, _by), do: {:error, :preview}

  @doc "Back to the app's own preview picture (its files deleted — round 3)."
  def reset_preview(by) do
    one_at_a_time(fn ->
      :ok = Admin.save_setting("preview_image", nil, by, "preview_image")
      for k <- ["png", "jpg"], do: prune("preview." <> k, [])
    end)

    :ok
  end

  defp version_of_kind(setting, kind) when is_binary(setting) do
    case String.split(setting, ":", parts: 2) do
      [^kind, v] -> v
      _ -> nil
    end
  end

  defp version_of_kind(_, _), do: nil

  # Saves and resets one at a time (two admins at once: each one's prune
  # deleted the other's files, and the setting then named a picture gone —
  # round 3)
  defp one_at_a_time(fun), do: :global.trans({{__MODULE__, :save}, self()}, fun, [node()])

  # (tests: a pause once the files are written, before the setting)
  defp hook(step) do
    if hook = Application.get_env(:hoodride, :brand_files_hook), do: hook.(step)
  end

  defp version(parts),
    do: :crypto.hash(:sha256, parts) |> Base.encode16(case: :lower) |> binary_part(0, 12)

  @doc """
  Where `name`'s version `v` is kept: the version in the file's own name
  (icon-192-0123456789ab.png) — an address `?v=` names its own bytes,
  never another version's (review round 2: under one fixed name, a phone
  asking mid-save, or a database restored to an older version, got the
  newer picture under the older address — kept a year).
  """
  def stored_name(name, v) do
    ext = Path.extname(name)
    Path.basename(name, ext) <> "-" <> v <> ext
  end

  @doc """
  The file for `/brand/name?v=`: `{:exact, path}` — that version's own
  bytes (kept a year); `{:current, path}` — no such version (an old or
  made-up address): the current picture, asked for fresh each time; or
  nil.
  """
  def file_for(name, v) do
    with name when is_binary(name) <- file_name(name) do
      exact =
        (is_binary(v) and Regex.match?(~r/\A[0-9a-f]{12}\z/, v)) &&
          Path.join(dir(), stored_name(name, v))

      cur = current_version(name)

      cond do
        exact && File.regular?(exact) ->
          {:exact, exact}

        cur && File.regular?(Path.join(dir(), stored_name(name, cur))) ->
          {:current, Path.join(dir(), stored_name(name, cur))}

        true ->
          nil
      end
    end
  end

  # older versions deleted — the current and the one before kept (a page
  # loaded just before a change still finds its picture)
  # sobelow_skip ["Traversal.FileModule"]
  defp prune(name, keep) do
    ext = Path.extname(name)
    base = Path.basename(name, ext)
    # (and whatever the setting names now — never a current picture)
    kept = for v <- [current_version(name) | keep], is_binary(v), do: stored_name(name, v)

    for f <- (File.exists?(dir()) && File.ls!(dir())) || [],
        String.starts_with?(f, base <> "-"),
        # (a half-written ".new" left by a crash goes too — round 3)
        String.ends_with?(f, ext) or String.ends_with?(f, ext <> ".new"),
        f not in kept,
        do: File.rm(Path.join(dir(), f))

    :ok
  end

  # written whole, then moved into place: a reader never sees half a file
  # sobelow_skip ["Traversal.FileModule"]
  defp put(name, bytes) do
    File.mkdir_p!(dir())
    tmp = Path.join(dir(), name <> ".new")
    File.write!(tmp, bytes)
    File.rename!(tmp, Path.join(dir(), name))
    :ok
  end

  # PNG: its signature, then the IHDR chunk — its length always 13 (the PNG
  # spec; review round N2) — with its width and height
  defp png_of?(
         <<137, 80, 78, 71, 13, 10, 26, 10, 13::32, "IHDR", w::32, h::32, _::binary>> = b,
         w,
         h
       ),
       do: byte_size(b) <= Limits.brand_file_bytes()

  defp png_of?(_bytes, _w, _h), do: false

  # JPEG: SOI, then segments until a frame header (SOF0–SOF15 but the DHT,
  # JPG and DAC markers) holding the height and width
  defp jpeg_of?(<<0xFF, 0xD8, rest::binary>> = b, w, h) do
    byte_size(b) <= Limits.brand_file_bytes() and jpeg_size(rest) == {w, h}
  end

  defp jpeg_of?(_bytes, _w, _h), do: false

  defp jpeg_size(<<0xFF, m, _len::16, _p, h::16, w::16, _::binary>>)
       when m in 0xC0..0xCF and m not in [0xC4, 0xC8, 0xCC],
       do: {w, h}

  defp jpeg_size(<<0xFF, m, len::16, rest::binary>>)
       when m not in [0xD8, 0xD9, 0xDA] and len >= 2 do
    skip = len - 2

    case rest do
      <<_::binary-size(^skip), more::binary>> -> jpeg_size(more)
      _ -> nil
    end
  end

  defp jpeg_size(_), do: nil
end
