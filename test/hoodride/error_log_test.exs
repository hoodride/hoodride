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

  test "a path it can't write: said in the log, the app still starts (never a crash at start)", %{dir: dir} do
    File.mkdir_p!(dir)
    blocker = Path.join(dir, "a-file")
    File.write!(blocker, "")
    # a folder where a file is: can't be made
    Application.put_env(:hoodride, :error_log, Path.join([blocker, "sub", "errors.log"]))
    log = capture_log(fn -> assert :ok = ErrorLog.attach() end)
    assert log =~ "error log: can't write"
  end
end
