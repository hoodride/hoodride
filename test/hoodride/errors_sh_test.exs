defmodule Hoodride.ErrorsShTest do
  @moduledoc """
  deploy/errors.sh groups what went wrong, most frequent first. A load
  report's facts (loadcheck.js: `[how: …; net: …; after 3s]`) differ phone to
  phone: grouped on the whole line, ten identical reports showed as ten lines
  of 1 (review 2026-12-01). They're grouped without the facts, and the facts
  are listed on their own. Run for real (bash) on a log file
  (HOODRIDE_LOG_FILE) — never the server.
  """
  use ExUnit.Case, async: true

  @tag :tmp_dir
  test "load reports grouped without their facts; the facts listed on their own", %{tmp_dir: dir} do
    line = fn facts ->
      "12:00:00.000 [warning] client error: LoadError: file missing: bowser.js (reloading, try 1) " <>
        "[#{facts}] where=start build=abc123 browser=chrome/android"
    end

    log =
      Enum.join(
        [
          line.("how: failed; sw: no; online: yes; net: ?/4g; after 0s"),
          line.("how: failed; sw: yes; online: yes; net: cellular/3g; after 2s"),
          line.("how: failed; sw: no; online: yes; net: ?/4g; after 0s"),
          "12:00:01.000 [warning] repair: online without a channel"
        ],
        "\n"
      )

    path = Path.join(dir, "log.txt")
    File.write!(path, log <> "\n")

    {out, code} =
      Hoodride.TestHelpers.bash_capture(["deploy/errors.sh"],
        env: [{"HOODRIDE_LOG_FILE", path}, {"HOODRIDE_HOST", "nobody@invalid.invalid"}]
      )

    assert code == 1, out
    # the three as one
    assert out =~
             ~r/^\s*3 client error: LoadError: file missing: bowser\.js \(reloading, try 1\) where=start browser=chrome\/android$/m

    # their facts, grouped too
    assert out =~ ~r/^\s*2 how: failed; sw: no; online: yes; net: \?\/4g; after 0s$/m
    assert out =~ ~r/^\s*1 how: failed; sw: yes; online: yes; net: cellular\/3g; after 2s$/m
    assert out =~ ~r/^\s*1 repair: online without a channel$/m
  end

  # (round D4) Cloudflare's check opening and closing: constant lines,
  # grouped without their [how: …] facts (Microsoft CA2254, Serilog's
  # templates) — the reasons and how long counted under "the details"
  @tag :tmp_dir
  test "Cloudflare's check paused / answered again: grouped; reasons and durations under the details",
       %{tmp_dir: dir} do
    paused =
      "turnstile: Cloudflare's check paused — sign-ins refused at once until it answers again"

    back = "turnstile: Cloudflare's check answered again — sign-ins checked as before"

    log =
      Enum.join(
        [
          "12:00:00.000 [warning] #{paused} [how: 500]",
          "12:05:00.000 [warning] #{paused} [how: 500]",
          "12:09:00.000 [warning] #{paused} [how: timeout]",
          "12:01:00.000 [warning] #{back} [how: out 42 s]",
          "12:06:00.000 [warning] #{back} [how: out 7 s]"
        ],
        "\n"
      )

    path = Path.join(dir, "log.txt")
    File.write!(path, log <> "\n")

    {out, code} =
      Hoodride.TestHelpers.bash_capture(["deploy/errors.sh"],
        env: [{"HOODRIDE_LOG_FILE", path}, {"HOODRIDE_HOST", "nobody@invalid.invalid"}]
      )

    assert code == 1, out
    assert out =~ ~r/^\s*3 #{Regex.escape(paused)}$/m, out
    assert out =~ ~r/^\s*2 #{Regex.escape(back)}$/m, out
    assert out =~ ~r/^the details \(count, details\):$/m, out
    assert out =~ ~r/^\s*2 how: 500$/m, out
    assert out =~ ~r/^\s*1 how: timeout$/m, out
    assert out =~ ~r/^\s*1 how: out 42 s$/m, out
  end

  # (admin panel review round 4, 2026-12-10) the admin's error log file not
  # writable: the Download has nothing — said by the app at start, and it
  # must reach this report
  @tag :tmp_dir
  test "the error log file can't be written: reported", %{tmp_dir: dir} do
    path = Path.join(dir, "log.txt")

    File.write!(
      path,
      "12:00:00.000 [warning] error log: can't write /var/lib/hoodride/errors.log (:eacces) — the admin's Download has nothing
"
    )

    {out, code} =
      Hoodride.TestHelpers.bash_capture(["deploy/errors.sh"],
        env: [{"HOODRIDE_LOG_FILE", path}, {"HOODRIDE_HOST", "nobody@invalid.invalid"}]
      )

    assert code == 1, out
    assert out =~ "error log: can't write"
  end

  # (round AX3 review, 2026-12-07) the daily delete of expired sign-ins (the
  # privacy page: "deleted within a day") failing went unseen: its warnings
  # matched none of the patterns. The REAL lines, as the app logs them (the
  # start-up one: BootResilienceTest — it sets a shared setting)
  @tag :tmp_dir
  test "expired sign-ins not deleted (refused, or a clock jump): reported", %{tmp_dir: dir} do
    import ExUnit.CaptureLog
    clock = {1_000_000, 0}

    logged =
      capture_log(fn ->
        Hoodride.TokenPrune.pass(clock, clock, fn -> {:error, "database or disk is full"} end)
        Hoodride.TokenPrune.pass(clock, {1_000_000 + 3_600, 60}, fn -> {:ok, 0} end)
      end)

    lines =
      Regex.scan(~r/\[warning\] (.*expired sign-ins.*)$/m, logged, capture: :all_but_first)
      |> List.flatten()

    assert length(lines) == 2, logged

    path = Path.join(dir, "log.txt")

    File.write!(
      path,
      Enum.map_join(lines, "
", &"12:00:00.000 [warning] #{&1}") <> "
"
    )

    {out, code} =
      Hoodride.TestHelpers.bash_capture(["deploy/errors.sh"],
        env: [{"HOODRIDE_LOG_FILE", path}, {"HOODRIDE_HOST", "nobody@invalid.invalid"}]
      )

    assert code == 1, out
    for line <- lines, do: assert(out =~ line, "not reported: #{line}
#{out}")
  end

  # (round AY3 review, 2026-12-07) Cloudflare's check down — GOOGLE_SETUP.md
  # says this shows here, and it didn't. (2026-12-20) Down: sign-ins
  # refused; many failed checks: one warning. The lines as TurnstileTest
  # pins them
  for line <- [
        "turnstile: Cloudflare's check unavailable (503) — sign-ins refused (said once a minute)",
        "turnstile: 50 checks failed in 10 min — scripts may be trying to sign in (refused; per-address limits apply)"
      ] do
    @tag :tmp_dir
    test "Turnstile: #{String.slice(line, 11, 30)}…: reported", %{tmp_dir: dir} do
      line = unquote(line)
      path = Path.join(dir, "log.txt")
      File.write!(path, "12:00:00.000 [warning] #{line}\n")

      {out, code} =
        Hoodride.TestHelpers.bash_capture(["deploy/errors.sh"],
          env: [{"HOODRIDE_LOG_FILE", path}, {"HOODRIDE_HOST", "nobody@invalid.invalid"}]
        )

      assert code == 1, out
      assert out =~ line
    end
  end

  # (owner, 2026-12-06 — round 12) the daily removal of old database copies
  # (hoodride-copies-prune: the privacy page's 14 days) logs to its own unit,
  # not hoodride's: a failing run or a timer switched off went unseen. The
  # same SSH login also asks systemd for both, and a line here counts as
  # something wrong. Its own lines RUN, systemctl a stand-in answering only
  # the exact questions
  describe "the copies cleanup" do
    setup do
      [_, check] = Regex.run(~r/^CLEANUP_CHECK='(.*?)'$/ms, File.read!("deploy/errors.sh"))
      %{check: check}
    end

    # systemd as a stand-in answering only the exact questions: the timer on
    # (enabled AND running — round 13: one stopped by hand stays "enabled"
    # till a reboot, no runs), the daily run failed. Run as the script does:
    # { …; true; }; STDOUT only, what the ssh $( ) captures (round 13: a line
    # sent to stderr was never reported)
    defp ask(check, on, failed) do
      fake = """
      systemctl() {
        case "$*" in
          "is-enabled --quiet hoodride-copies-prune.timer") return #{if on, do: 0, else: 1} ;;
          "is-active --quiet hoodride-copies-prune.timer") return #{if on, do: 0, else: 3} ;;
          "is-failed --quiet hoodride-copies-prune.service") return #{if failed, do: 0, else: 1} ;;
          *) echo "asked: $*"; return 0 ;;
        esac
      }
      """

      Hoodride.TestHelpers.bash_capture(["-c", fake <> "{ " <> check <> "; true; } 2>/dev/null"],
        stderr: false
      )
    end

    test "on and well: says nothing; off or failed: says which", %{check: check} do
      assert {"", 0} = ask(check, true, false)

      assert {out, 0} = ask(check, false, false)
      assert out =~ "copies cleanup: the daily removal of old database copies is not on"
      refute out =~ "asked:"

      assert {out, 0} = ask(check, true, true)
      assert out =~ "copies cleanup: its last run failed"
      assert out =~ "until a daily run goes well"
    end

    test "enabled but stopped by hand — or switched off but still running — counts as off", %{
      check: check
    } do
      fake = """
      systemctl() {
        case "$*" in
          "is-enabled --quiet hoodride-copies-prune.timer") return 0 ;;
          "is-active --quiet hoodride-copies-prune.timer") return 3 ;;
          *) return 1 ;;
        esac
      }
      """

      {out, 0} = System.cmd("bash", ["-c", fake <> "{ " <> check <> "; true; }"])
      assert out =~ "copies cleanup: the daily removal of old database copies is not on"

      # and the other half (round 14): switched off, still running till a reboot
      fake =
        String.replace(fake, ["return 0 ;;
", "return 3 ;;"], fn
          "return 0 ;;
" -> "return 1 ;;
"
          "return 3 ;;" -> "return 0 ;;"
        end)

      {out, 0} = System.cmd("bash", ["-c", fake <> "{ " <> check <> "; true; }"])
      assert out =~ "copies cleanup: the daily removal of old database copies is not on"
    end

    # what the check REALLY prints (both lines) fed to errors.sh — round 13:
    # a hand-written line here let the two drift apart (a prefix on the echo,
    # and errors.sh said "nothing went wrong")
    test "asked over the same login, after the log — and both lines reported", %{check: check} do
      e = File.read!("deploy/errors.sh")

      assert e =~
               ~s(journalctl -u hoodride --since $since_q -o cat --no-pager && { $CLEANUP_CHECK; true; }"\); then)

      assert [_] = Regex.scan(~r/\$\(ssh /, e)

      {printed, 0} = ask(check, false, true)
      path = Path.join(System.tmp_dir!(), "hr_errors_#{System.unique_integer([:positive])}.txt")
      File.write!(path, printed)
      on_exit(fn -> File.rm(path) end)

      {out, code} =
        System.cmd("bash", ["deploy/errors.sh"],
          env: [{"HOODRIDE_LOG_FILE", path}, {"HOODRIDE_HOST", "nobody@invalid.invalid"}],
          stderr_to_stdout: true
        )

      assert code == 1, out
      assert out =~ ~r/^\s*1 copies cleanup: the daily removal of old database copies is not on/m
      assert out =~ ~r/^\s*1 copies cleanup: its last run failed/m
    end
  end
end
