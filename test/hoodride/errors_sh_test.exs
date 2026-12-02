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
      System.cmd("bash", ["deploy/errors.sh"],
        env: [{"HOODRIDE_LOG_FILE", path}, {"HOODRIDE_HOST", "nobody@invalid.invalid"}],
        stderr_to_stdout: true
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
end
