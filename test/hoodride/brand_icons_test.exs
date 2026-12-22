defmodule Hoodride.BrandIconsTest do
  @moduledoc """
  The admin's own car and raised-hand pictures (next batch, owner OK
  2026-12-20 — Hoodride.BrandFiles): one upload each, drawn in the admin's
  browser with its shape kept — the longest side Limits.brand_icon_px, the
  other at least half that — a see-through PNG. The server takes one only
  if its BYTES say so (signature + IHDR: OWASP's file-upload rules), within
  Limits.brand_icon_bytes; kept under the app's own name, its version in
  the settings and the address. Separate from the logo: neither changes the
  other.
  """
  use Hoodride.DataCase, async: false

  alias Hoodride.{Admin, BrandFiles, Limits, Repo}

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

  @px 192

  # a PNG's signature and IHDR — what's checked — then padding
  defp png(w, h, pad \\ 100),
    do:
      <<137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, "IHDR", w::32, h::32, 8, 6, 0, 0, 0>> <>
        :binary.copy(<<0>>, pad)

  defp jpeg(w, h),
    do:
      <<0xFF, 0xD8, 0xFF, 0xE0, 0, 16, "JFIF", 0, 1, 1, 0, 0, 1, 0, 1, 0, 0>> <>
        <<0xFF, 0xC0, 0, 17, 8, h::16, w::16, 3>> <> :binary.copy(<<0>>, 9) <> <<0xFF, 0xD9>>

  test "never set: the app's own" do
    assert BrandFiles.app_icon("car") == nil
    assert BrandFiles.app_icon("hand") == nil
  end

  test "kept: its version in the address, its bytes as sent; recorded" do
    for kind <- ~w(car hand) do
      bytes = png(@px, 120)
      assert BrandFiles.save_icon(kind, bytes, "google:a") == :ok
      assert "/brand/" <> rest = BrandFiles.app_icon(kind)
      assert [name, v] = String.split(rest, "?v=")
      assert name == kind <> ".png"
      assert byte_size(v) == 12
      assert {:exact, path} = BrandFiles.file_for(name, v)
      assert File.read!(path) == bytes
      assert [%{action: "setting", note: note} | _] = Admin.actions()
      assert note == kind <> "_icon"
    end
  end

  test "the shape kept: square, wide or tall up to 2:1" do
    for {w, h} <- [{@px, @px}, {@px, div(@px, 2)}, {div(@px, 2), @px}, {@px, 150}] do
      assert BrandFiles.save_icon("car", png(w, h), "google:a") == :ok, "#{w}×#{h}"
    end
  end

  test "refused, nothing kept: not a PNG, the wrong size, past 2:1, too big" do
    for bad <- [
          "GIF89a" <> :binary.copy(<<0>>, 100),
          jpeg(@px, @px),
          png(@px + 1, @px),
          # (taller than the side: review round N2)
          png(div(@px, 2), @px + 1),
          # (a header whose length isn't IHDR's 13: not a PNG we take)
          <<137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 14, "IHDR", @px::32, @px::32>> <>
            :binary.copy(<<0>>, 100),
          png(100, 100),
          png(@px, div(@px, 2) - 1),
          png(div(@px, 2) - 1, @px),
          png(@px, @px, Limits.brand_icon_bytes()),
          nil
        ] do
      assert BrandFiles.save_icon("car", bad, "google:a") == {:error, :icon}
    end

    assert BrandFiles.save_icon("logo", png(@px, @px), "google:a") == {:error, :icon}
    assert BrandFiles.app_icon("car") == nil
    assert Admin.actions() == []
  end

  # (a browser-made 192 px see-through PNG is at most ~148 KB: never refused)
  test "a 192 px icon as big as PNG can make it: kept" do
    worst = @px * @px * 4 + @px + 10_000
    assert BrandFiles.save_icon("hand", png(@px, @px, worst), "google:a") == :ok
  end

  test "separate from the logo and from each other" do
    :ok = BrandFiles.save_icon("car", png(@px, @px), "google:a")
    assert BrandFiles.icon(192) == "icon-192.png"
    assert BrandFiles.app_icon("hand") == nil

    logo = %{
      512 => png(512, 512),
      192 => png(192, 192),
      180 => png(180, 180),
      32 => png(32, 32)
    }

    car = BrandFiles.app_icon("car")
    :ok = BrandFiles.save_logo(logo, "google:a")
    :ok = BrandFiles.reset_logo("google:a")
    assert BrandFiles.app_icon("car") == car
  end

  test "a new picture replaces the old; the one before still served (a page loaded just before)" do
    :ok = BrandFiles.save_icon("car", png(@px, @px), "google:a")
    "/brand/car.png?v=" <> v1 = BrandFiles.app_icon("car")
    :ok = BrandFiles.save_icon("car", png(@px, 100), "google:a")
    "/brand/car.png?v=" <> v2 = BrandFiles.app_icon("car")
    refute v1 == v2
    assert {:exact, _} = BrandFiles.file_for("car.png", v1)
    :ok = BrandFiles.save_icon("car", png(@px, 110), "google:a")
    # (the third: the first gone — the current and the one before kept)
    assert {:current, _} = BrandFiles.file_for("car.png", v1)
  end

  test "back to the app's own: the setting and its files gone; recorded" do
    :ok = BrandFiles.save_icon("hand", png(@px, @px), "google:a")
    :ok = BrandFiles.reset_icon("hand", "google:b")
    assert BrandFiles.app_icon("hand") == nil
    assert Enum.filter(File.ls!(BrandFiles.dir()), &String.starts_with?(&1, "hand-")) == []
    assert [%{action: "setting", note: "hand_icon", by: "google:b"} | _] = Admin.actions()
  end

  # (review round N1 test gap) a save paused after its file is written,
  # another admin's reset meanwhile: one at a time — afterwards the setting
  # and the files agree (a picture named is there; none named, none left)
  test "a save and a reset at once: the setting and the files always agree" do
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

    saving =
      Task.async(fn ->
        Process.put(:pause, true)
        BrandFiles.save_icon("car", png(@px, @px), "google:a")
      end)

    assert_receive {:paused, pid}, 2_000
    resetting = Task.async(fn -> BrandFiles.reset_icon("car", "google:b") end)
    # (the reset waits its turn — never in between the file and the setting)
    assert Task.yield(resetting, 300) == nil
    send(pid, :go)
    assert :ok = Task.await(saving)
    assert :ok = Task.await(resetting)
    # (the reset came last: back to the app's own, no file of it left)
    assert BrandFiles.app_icon("car") == nil
    assert Enum.filter(File.ls!(BrandFiles.dir()), &String.starts_with?(&1, "car-")) == []
  end

  # (the database restored without the brand folder: the page names the
  # app's own, never a missing file — as the preview, round 59)
  test "its file gone: the app's own" do
    :ok = BrandFiles.save_icon("car", png(@px, @px), "google:a")
    File.rm_rf!(BrandFiles.dir())
    assert BrandFiles.app_icon("car") == nil
  end
end
