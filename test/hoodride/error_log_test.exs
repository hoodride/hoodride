defmodule Hoodride.ErrorLogTest do
  # the admin's error log (Hoodride.ErrorLog): Erlang's own file handler
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog
  require Logger

  alias Hoodride.ErrorLog

  setup do
    dir = Path.join(System.tmp_dir!(), "hoodride-errlog-#{System.unique_integer([:positive])}")

    on_exit(fn ->
      :logger.remove_handler(:hoodride_error_file)
      Application.delete_env(:hoodride, :error_log)
      File.rm_rf(dir)
    end)

    %{dir: dir}
  end

  test "warnings and errors go to the file; the download has them, info doesn't", %{dir: dir} do
    Application.put_env(:hoodride, :error_log, Path.join(dir, "errors.log"))
    assert :ok = ErrorLog.attach()
    # (the tests' own level is warning: info let through here, so it's the
    # handler's level that keeps it out of the file)
    level = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: level) end)
    Logger.info("an ordinary line")
    Logger.warning("a warning line")
    Logger.error("an error line")
    :ok = :logger_std_h.filesync(:hoodride_error_file)

    text = ErrorLog.read()
    assert text =~ "Hood Ride error log — build"
    assert text =~ "[warning] a warning line"
    assert text =~ "[error] an error line"
    refute text =~ "an ordinary line"
  end

  test "the older files first, the current one last", %{dir: dir} do
    path = Path.join(dir, "errors.log")
    File.mkdir_p!(dir)
    File.write!(path <> ".1", "oldest\n")
    File.write!(path <> ".0", "older\n")
    File.write!(path, "newest\n")
    Application.put_env(:hoodride, :error_log, path)
    text = ErrorLog.read()
    assert text =~ ~r/oldest\nolder\nnewest/
  end

  test "a path it can't write: said in the log, the app still starts (never a crash at start)", %{
    dir: dir
  } do
    File.mkdir_p!(dir)
    blocker = Path.join(dir, "a-file")
    File.write!(blocker, "")
    # a folder where a file is: can't be made
    Application.put_env(:hoodride, :error_log, Path.join([blocker, "sub", "errors.log"]))
    log = capture_log(fn -> assert :ok = ErrorLog.attach() end)
    assert log =~ "error log: can't write"
  end

  # (privacy review round 19) the privacy policy: error logs kept 14 days.
  # The file rotates by size only — on a quiet server a line stayed for
  # months. The daily pass drops lines older than Limits.error_log_keep_days
  # LESS the day between passes (round 20: by whole days, a line lived ~16
  # days), by the line's own time (a line with no time of its own goes with
  # the line before it); a rotated file left empty is deleted.
  test "lines older than the keep time less a day dropped; newer ones and their continuations kept",
       %{dir: dir} do
    File.mkdir_p!(dir)
    path = Path.join(dir, "errors.log")
    Application.put_env(:hoodride, :error_log, path)
    now = ~N[2026-12-11 12:00:00]
    edge = NaiveDateTime.add(now, -(Hoodride.Limits.error_log_keep_days() - 1) * 86_400)
    stamp = &(&1 |> NaiveDateTime.to_string() |> String.slice(0, 19))
    old = stamp.(NaiveDateTime.add(edge, -1))
    kept = stamp.(NaiveDateTime.add(edge, 1))
    new = stamp.(now)

    File.write!(path <> ".0", "#{old}.000 [warning] ancient\n  its stack line\n")

    File.write!(
      path,
      "#{old}.000 [error] old one\n  old stack\n" <>
        "#{kept}.000 [warning] just inside\n" <>
        "#{new}.000 [error] new one\n  new stack\n"
    )

    # (an older file still holding a newer line: kept, that line in it)
    File.write!(path <> ".1", "#{old}.000 [warning] older still\n#{kept}.000 [warning] in .1\n")
    assert ErrorLog.prune(now) == :ok
    refute File.exists?(path <> ".0")
    assert File.read!(path <> ".1") == "#{kept}.000 [warning] in .1\n"

    assert File.read!(path) ==
             "#{kept}.000 [warning] just inside\n" <>
               "#{new}.000 [error] new one\n  new stack\n"
  end

  # (round 20) a file it can't rewrite: said in the log once the handler is
  # back — the old lines would stay, against the privacy policy — and never
  # emptied (written beside it, then put in its place)
  test "a file it can't rewrite: said, and left as it was", %{dir: dir} do
    File.mkdir_p!(dir)
    path = Path.join(dir, "errors.log")
    Application.put_env(:hoodride, :error_log, path)
    text = "2020-01-01 10:00:00.000 [error] ancient\n2026-12-11 11:00:00.000 [error] new\n"
    File.write!(path, text)
    # (where its new copy goes: taken by a folder — the write fails)
    File.mkdir_p!(path <> ".new")
    log = capture_log(fn -> assert ErrorLog.prune(~N[2026-12-11 12:00:00]) == :ok end)
    assert log =~ "error log: old lines not dropped"
    assert File.read!(path) == text
  end

  test "the file still written after the daily pass", %{dir: dir} do
    Application.put_env(:hoodride, :error_log, Path.join(dir, "errors.log"))
    assert :ok = ErrorLog.attach()
    assert ErrorLog.prune() == :ok
    assert {:ok, _} = :logger.get_handler_config(:hoodride_error_file)
    capture_log(fn -> Logger.warning("after the pass") end)
    :ok = :logger_std_h.filesync(:hoodride_error_file)
    assert ErrorLog.read() =~ "[warning] after the pass"
  end

  test "no file configured: nothing to do" do
    Application.delete_env(:hoodride, :error_log)
    assert ErrorLog.prune(~N[2026-12-11 12:00:00]) == :ok
  end
end
