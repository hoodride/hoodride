defmodule Hoodride.BrandFilesTest do
  @moduledoc """
  The admin's logo and link-preview picture (admin batch 2, part 8 —
  Hoodride.BrandFiles). The admin's browser draws each size; the server
  takes a picture only if its BYTES say it's a PNG (icons) or a PNG/JPEG
  (the preview) of exactly the size asked, within Limits.brand_file_bytes —
  never what a header or a name says (OWASP's file-upload rules) — and
  keeps it beside the database under its own fixed name, its version in
  the settings. Never set: the app's own icons and preview.
  """
  use Hoodride.DataCase, async: false

  alias Hoodride.{Admin, BrandFiles, Repo}

  setup do
    Repo.delete_all("settings")
    Admin.forget_settings()
    File.rm_rf!(BrandFiles.dir())

    on_exit(fn ->
      Admin.forget_settings()
      File.rm_rf!(BrandFiles.dir())
    end)

    :ok
  end

  # a PNG's signature and IHDR — what's checked — then padding
  def png(w, h, pad \\ 100),
    do:
      <<137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, "IHDR", w::32, h::32, 8, 6, 0, 0, 0>> <>
        :binary.copy(<<0>>, pad)

  # a JPEG: SOI, an APP0, then a baseline frame header (SOF0) with its size
  def jpeg(w, h),
    do:
      <<0xFF, 0xD8, 0xFF, 0xE0, 0, 16, "JFIF", 0, 1, 1, 0, 0, 1, 0, 1, 0, 0>> <>
        <<0xFF, 0xC0, 0, 17, 8, h::16, w::16, 3>> <> :binary.copy(<<0>>, 9) <> <<0xFF, 0xD9>>

  defp icons,
    do: %{512 => png(512, 512), 192 => png(192, 192), 180 => png(180, 180), 32 => png(32, 32)}

  test "never set: the app's own" do
    assert BrandFiles.icon(192) == "icon-192.png"
    assert BrandFiles.icon(180) == "icon-180.png"
    assert BrandFiles.favicon() == nil
    assert BrandFiles.preview() == nil
  end

  test "the logo: every size checked, kept, its version in the addresses; recorded" do
    assert BrandFiles.save_logo(icons(), "google:a") == :ok
    assert "/brand/icon-192.png?v=" <> v = BrandFiles.icon(192)
    assert byte_size(v) == 12
    "/brand/icon-512.png?v=" <> v = BrandFiles.icon(512)

    assert File.read!(Path.join(BrandFiles.dir(), BrandFiles.stored_name("icon-512.png", v))) ==
             png(512, 512)

    assert "/brand/icon-32.png?v=" <> _ = BrandFiles.favicon()
    assert [%{action: "setting", note: "logo"} | _] = Admin.actions()
  end

  test "refused, nothing kept: a size missing, the wrong size, not a PNG, too big" do
    for bad <- [
          Map.delete(icons(), 32),
          Map.put(icons(), 192, png(191, 192)),
          Map.put(icons(), 180, "GIF89a" <> :binary.copy(<<0>>, 100)),
          Map.put(icons(), 512, jpeg(512, 512)),
          Map.put(icons(), 512, png(512, 512, Hoodride.Limits.brand_file_bytes())),
          # (IHDR's length isn't 13: not a PNG we take — round N3)
          Map.put(
            icons(),
            192,
            <<137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 14, "IHDR", 192::32, 192::32>> <>
              :binary.copy(<<0>>, 100)
          )
        ] do
      assert BrandFiles.save_logo(bad, "google:a") == {:error, :logo}
    end

    assert BrandFiles.icon(192) == "icon-192.png"
  end

  # (review round 2) a busy photo's 512 px PNG can't be made smaller than
  # its pixels: 512×512×4 bytes, plus PNG's own overhead — never refused
  test "a 512 px logo as big as PNG can make it: kept" do
    worst = 512 * 512 * 4 + 512 + 10_000
    assert BrandFiles.save_logo(Map.put(icons(), 512, png(512, 512, worst)), "google:a") == :ok
  end

  # (review round 3) two admins saving at once: the second's prune deleted
  # the first's files, then the first's setting named them — every icon 404
  test "two saves at once: the picture the setting names is always there" do
    me = self()
    on_exit(fn -> Application.delete_env(:hoodride, :brand_files_hook) end)

    Application.put_env(:hoodride, :brand_files_hook, fn
      :written ->
        if Process.get(:pause) do
          send(me, {:paused, self()})

          receive do
            :go -> :ok
          after
            3_000 -> :ok
          end
        end

      _ ->
        :ok
    end)

    x = Map.new([512, 192, 180, 32], &{&1, png(&1, &1, 101)})
    y = Map.new([512, 192, 180, 32], &{&1, png(&1, &1, 102)})

    first =
      Task.async(fn ->
        Process.put(:pause, true)
        BrandFiles.save_logo(x, "google:a")
      end)

    assert_receive {:paused, pid}, 2_000
    second = Task.async(fn -> BrandFiles.save_logo(y, "google:b") end)
    _ = Task.yield(second, 300)
    send(pid, :go)
    assert :ok = Task.await(first)
    assert :ok = Task.await(second)
    "/brand/icon-192.png?v=" <> v = BrandFiles.icon(192)
    assert File.regular?(Path.join(BrandFiles.dir(), BrandFiles.stored_name("icon-192.png", v)))
  end

  # (review round 3) reset: the pictures deleted — still served at their
  # own addresses before; a crash's half-written ".new" files tidied
  test "reset deletes the files; leftover half-written files go at the next save" do
    :ok = BrandFiles.save_logo(icons(), "google:a")
    File.write!(Path.join(BrandFiles.dir(), "icon-192-000000000000.png.new"), "x")
    :ok = BrandFiles.save_logo(Map.put(icons(), 32, png(32, 32, 7)), "google:a")
    refute File.exists?(Path.join(BrandFiles.dir(), "icon-192-000000000000.png.new"))
    :ok = BrandFiles.reset_logo("google:a")
    assert File.ls!(BrandFiles.dir()) |> Enum.filter(&String.starts_with?(&1, "icon-")) == []
  end

  test "the preview picture: 1200×630, PNG or JPEG" do
    assert BrandFiles.save_preview(jpeg(1200, 630), "google:a") == :ok
    assert "/brand/preview.jpg?v=" <> _ = BrandFiles.preview()
    assert BrandFiles.save_preview(png(1200, 630), "google:a") == :ok
    assert "/brand/preview.png?v=" <> _ = BrandFiles.preview()
    assert BrandFiles.save_preview(png(1200, 600), "google:a") == {:error, :preview}
    assert BrandFiles.save_preview("<svg/>", "google:a") == {:error, :preview}
  end

  # (round 38: the JPEG check's other ways, untested — only a right-size
  # one was)
  test "the preview picture, JPEG: the wrong size, too big, cut off — refused; the size read from the frame, not a table before it" do
    seg = fn m, body -> <<0xFF, m, byte_size(body) + 2::16>> <> body end
    sof = fn m, w, h -> seg.(m, <<8, h::16, w::16, 3>> <> :binary.copy(<<0>>, 9)) end
    soi = <<0xFF, 0xD8>>
    eoi = <<0xFF, 0xD9>>

    assert BrandFiles.save_preview(jpeg(1200, 600), "google:a") == {:error, :preview}
    assert BrandFiles.save_preview(jpeg(630, 1200), "google:a") == {:error, :preview}

    too_big = jpeg(1200, 630) <> :binary.copy(<<0>>, Hoodride.Limits.brand_file_bytes())
    assert BrandFiles.save_preview(too_big, "google:a") == {:error, :preview}

    # a segment saying it's longer than what's left: no frame found
    assert BrandFiles.save_preview(soi <> <<0xFF, 0xE1, 0x40, 0x00>> <> "Exif", "google:a") ==
             {:error, :preview}

    # a Huffman table (0xC4 — in the frame markers' range, but not one)
    # whose bytes read as 1200 × 630, before the real frame, 800 × 600:
    # the real frame's size counts
    dht = seg.(0xC4, <<8, 630::16, 1200::16, 3>> <> :binary.copy(<<0>>, 9))

    assert BrandFiles.save_preview(soi <> dht <> sof.(0xC0, 800, 600) <> eoi, "google:a") ==
             {:error, :preview}

    # …and the other way: the table skipped, the real 1200 × 630 frame read
    assert BrandFiles.save_preview(soi <> dht <> sof.(0xC0, 1200, 630) <> eoi, "google:a") == :ok
    # (a progressive JPEG — SOF2 — is a frame too)
    assert BrandFiles.save_preview(soi <> sof.(0xC2, 1200, 630) <> eoi, "google:a") == :ok
    # (round 39) JPG (0xC8) and DAC (0xCC), in the frame range but not
    # frames: skipped as the table is — their bytes never read as the size
    for m <- [0xC8, 0xCC] do
      not_frame = seg.(m, <<8, 630::16, 1200::16, 3>> <> :binary.copy(<<0>>, 9))

      assert BrandFiles.save_preview(soi <> not_frame <> sof.(0xC0, 800, 600) <> eoi, "google:a") ==
               {:error, :preview}
    end

    # a segment whose length is under 2 (its own two bytes): no frame read
    assert BrandFiles.save_preview(
             soi <> <<0xFF, 0xE1, 0, 1>> <> sof.(0xC0, 1200, 630) <> eoi,
             "google:a"
           ) ==
             {:error, :preview}

    # no frame before the picture's data (SOS) or its end: refused
    assert BrandFiles.save_preview(
             soi <> seg.(0xDA, <<1, 2, 3>>) <> sof.(0xC0, 1200, 630) <> eoi,
             "google:a"
           ) ==
             {:error, :preview}
  end

  test "back to the app's own: the setting gone" do
    :ok = BrandFiles.save_logo(icons(), "google:a")
    :ok = BrandFiles.reset_logo("google:a")
    assert BrandFiles.icon(192) == "icon-192.png"
  end

  test "a file asked for by name: only the fixed ones" do
    assert BrandFiles.file_name("icon-192.png")
    assert BrandFiles.file_name("preview.jpg")
    refute BrandFiles.file_name("../../hoodride.db")
    refute BrandFiles.file_name("icon-192.png/..")
    refute BrandFiles.file_name("x.svg")
  end

  # (coverage audit, round 37)
  test "the preview picture: back to the app's own — the setting and its files gone" do
    :ok = BrandFiles.save_preview(png(1200, 630), "google:a")
    assert BrandFiles.preview() =~ "/brand/preview.png?v="
    :ok = BrandFiles.reset_preview("google:a")
    assert BrandFiles.preview() == nil
    refute File.exists?(Path.join(BrandFiles.dir(), "preview.png"))
    assert [%{action: "setting", note: "preview_image"} | _] = Admin.actions()
  end

  test "not files at all: refused" do
    assert BrandFiles.save_logo(nil, "google:a") == {:error, :logo}
    assert BrandFiles.save_preview(nil, "google:a") == {:error, :preview}
  end
end
