defmodule Hoodride.DeployRollbackTest do
  @moduledoc """
  A deploy that fails after its database changes (owner, 2026-11-11,
  reproduced by hand first): the old version came back onto the changed
  database and failed every sign-in — and passed the deploy's check. Now:
  the database is copied before the new version starts (deploy/db_copy.sh),
  put back when it fails, and a version that can't read the database
  refuses to start (Hoodride.SchemaCheck).
  """
  use ExUnit.Case

  @script "deploy/db_copy.sh"
  @tag_a "20261111-090000"
  @tag_b "20261111-100000"

  setup do
    root = Path.join(System.tmp_dir!(), "hr_rollback_#{System.unique_integer([:positive])}")
    dir = Path.join(root, "db")
    copies = Path.join(root, "copies")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(root) end)

    # (the 80-item check, B5) the app's state as systemctl says it: the
    # file app_state beside it, else "inactive"; sc_fails: systemctl fails
    app_sc = Path.join(root, "app_sc.sh")

    File.write!(app_sc, """
    #!/bin/bash
    [ "$*" = "show -p ActiveState --value hoodride" ] || exit 9
    [ -e "#{slash(root)}/sc_fails" ] && exit 1
    cat "#{slash(root)}/app_state" 2>/dev/null || echo inactive
    """)

    File.chmod!(app_sc, 0o755)
    %{root: root, dir: dir, copies: copies, app_sc: app_sc}
  end

  defp sh(ctx, args, more_env \\ []) do
    env = [
      {"HOODRIDE_DB_DIR", slash(ctx.dir)},
      {"HOODRIDE_DB_COPIES", slash(ctx.copies)},
      {"HOODRIDE_SYSTEMCTL", slash(ctx.app_sc)} | more_env
    ]

    Hoodride.TestHelpers.bash_capture([@script | args], env: env)
  end

  defp slash(path), do: String.replace(path, "\\", "/")

  # C:/Users/… as WSL sees it: /mnt/c/Users/…
  defp wsl_path(path) do
    [drive, rest] = path |> slash() |> String.split(":/", parts: 2)
    "/mnt/" <> String.downcase(drive) <> "/" <> rest
  end

  defp db(ctx, f \\ "hoodride.db"), do: Path.join(ctx.dir, f)

  # (round B15) tunnel_restart.sh leaves "activating" alone: for a
  # Type=simple unit that's only a crash's restart waiting, no old process
  # left. A unit that starts slowly would make it a running old tunnel
  # never restarted — so the unit must stay simple
  test "the tunnel's unit stays a simple service (tunnel_restart.sh relies on it)" do
    unit = File.read!(Path.expand("../../deploy/cloudflared.service", __DIR__))
    type = Regex.run(~r/^Type=(\S+)/m, unit, capture: :all_but_first)
    assert type in [nil, ["simple"], ["exec"]], "Type=#{inspect(type)}"
    refute unit =~ ~r/^ExecStart(Pre|Post)=/m
  end

  describe "db_copy.sh" do
    test "snapshot, then a change, then restore: exactly the bytes before; the scratch index dropped",
         ctx do
      File.write!(db(ctx), "before")
      File.write!(db(ctx, "hoodride.db-wal"), "wal before")
      File.write!(db(ctx, "hoodride.db-shm"), "index")
      assert {_, 0} = sh(ctx, ["snapshot", @tag_a])

      # the new version's changes
      File.write!(db(ctx), "after — a column gone")
      File.write!(db(ctx, "hoodride.db-wal"), "wal after")

      assert {out, 0} = sh(ctx, ["restore", @tag_a])
      assert out =~ "put back"
      assert File.read!(db(ctx)) == "before"
      assert File.read!(db(ctx, "hoodride.db-wal")) == "wal before"
      refute File.exists?(db(ctx, "hoodride.db-shm"))
    end

    test "the very first deploy (no database yet): putting it back means no database again",
         ctx do
      assert {_, 0} = sh(ctx, ["snapshot", @tag_a])
      File.write!(db(ctx), "made by the new version")
      assert {_, 0} = sh(ctx, ["restore", @tag_a])
      refute File.exists?(db(ctx))
    end

    test "a copy that never finished is never put back: an error, the database untouched", ctx do
      File.write!(db(ctx), "live")
      File.mkdir_p!(Path.join(ctx.copies, @tag_a))
      File.write!(Path.join([ctx.copies, @tag_a, "hoodride.db"]), "half")
      assert {out, code} = sh(ctx, ["restore", @tag_a])
      assert code != 0 and out =~ "no finished copy"
      assert File.read!(db(ctx)) == "live"
    end

    # (the 80-item check, A37 — reproduced: the free space measured on the
    # copies folder's PARENT — copies on a disk of their own were refused
    # for a full parent, or allowed onto a full copies disk) the copies
    # folder itself measured once it exists (else the parent, before the
    # first copy makes it)
    test "the free space measured where the copy goes", ctx do
      File.write!(db(ctx), "before")
      stub = Path.join(ctx.root, "dfstub")
      File.mkdir_p!(stub)
      log = Path.join(ctx.root, "df.log")

      File.write!(Path.join(stub, "df"), """
      #!/bin/bash
      echo "${@: -1}" >> "#{slash(log)}"
      printf 'Avail\\n999999999\\n'
      """)

      File.chmod!(Path.join(stub, "df"), 0o755)

      run = fn tag ->
        Hoodride.TestHelpers.bash_capture(
          [
            "-c",
            ~s|PATH="$(cd "$0" && pwd):$PATH"; exec bash #{@script} "$@"|,
            slash(stub),
            "snapshot",
            tag
          ],
          env: [
            {"HOODRIDE_DB_DIR", slash(ctx.dir)},
            {"HOODRIDE_DB_COPIES", slash(ctx.copies)}
          ]
        )
      end

      # no copies folder yet: its parent
      assert {_, 0} = run.(@tag_a)
      # there now: the folder itself
      assert {_, 0} = run.(@tag_b)

      assert File.read!(log) |> String.split("\n", trim: true) ==
               [slash(ctx.root), slash(ctx.copies)]
    end

    # (the 80-item check, B3) an EMPTY list beside a copied database — a
    # cut before the list reached disk (a copy made before the fix): not
    # "no database at all", refused — never the live database deleted
    test "an empty finished list beside a copied database: refused, the database untouched",
         ctx do
      File.write!(db(ctx), "before")
      assert {_, 0} = sh(ctx, ["snapshot", @tag_a])
      File.write!(Path.join([ctx.copies, @tag_a, "complete"]), "")
      File.write!(db(ctx), "live")

      assert {out, code} = sh(ctx, ["restore", @tag_a])
      assert code != 0
      assert out =~ "copy #{@tag_a} holds database files its finished list doesn't name"
      assert File.read!(db(ctx)) == "live"
    end

    # (round P26 — as `zfs rollback` refuses to go past newer snapshots
    # without -r) a settled copy — the app answered after it, its writes
    # since are in the live database — is never put back unasked: refused,
    # the database untouched; `restore --settled` puts it back on purpose
    test "a settled copy is refused unless asked for with --settled: the database untouched",
         ctx do
      File.write!(db(ctx), "before")
      assert {_, 0} = sh(ctx, ["snapshot", @tag_a])
      assert {_, 0} = sh(ctx, ["settle", @tag_a])
      File.write!(db(ctx), "written since")

      assert {out, code} = sh(ctx, ["restore", @tag_a])
      assert code != 0
      assert out =~ "settled"
      assert out =~ "restore --settled #{@tag_a}"
      assert File.read!(db(ctx)) == "written since"

      assert {out, 0} = sh(ctx, ["restore", "--settled", @tag_a])
      assert out =~ "put back"
      assert File.read!(db(ctx)) == "before"
    end

    # (the 80-item check, B5 — reproduced: a restore while the app still ran
    # said "put back", exit 0, and the app's writes after it were lost.
    # GitLab's restore: stop the processes that use the database first and
    # check they're down; SQLite howtocorrupt §2: never replace a database
    # file under open connections. As migrate.sh (round B6): only an
    # explicit "inactive" or "failed" counts as stopped; no answer, not)
    test "never put back while the app runs: refused, the database untouched", ctx do
      File.write!(db(ctx), "before")
      assert {_, 0} = sh(ctx, ["snapshot", @tag_a])
      File.write!(db(ctx), "written by the running app")

      for state <- ["active", "activating", "deactivating", "reloading"] do
        File.write!(Path.join(ctx.root, "app_state"), state <> "\n")
        assert {out, code} = sh(ctx, ["restore", @tag_a])
        assert code != 0, "#{state}: #{out}"
        assert out =~ "the app is #{state} — stop it first: sudo systemctl stop hoodride"
        assert out =~ "Nothing put back"
        assert File.read!(db(ctx)) == "written by the running app"
        assert File.exists?(Path.join([ctx.copies, @tag_a, "unsettled"]))
      end

      # systemctl itself failing: not known to be stopped — refused too
      File.rm!(Path.join(ctx.root, "app_state"))
      File.write!(Path.join(ctx.root, "sc_fails"), "")
      assert {out, code} = sh(ctx, ["restore", @tag_a])
      assert code != 0 and out =~ "couldn't tell whether the app is stopped"
      assert File.read!(db(ctx)) == "written by the running app"

      # --settled is no way around it
      File.rm!(Path.join(ctx.root, "sc_fails"))
      File.write!(Path.join(ctx.root, "app_state"), "active\n")
      assert {_, code} = sh(ctx, ["restore", "--settled", @tag_a])
      assert code != 0
      assert File.read!(db(ctx)) == "written by the running app"

      # stopped ("inactive", or "failed" after a crash): put back
      for state <- ["failed", "inactive"] do
        File.write!(db(ctx), "written by the running app")
        File.touch!(Path.join([ctx.copies, @tag_a, "unsettled"]))
        File.write!(Path.join(ctx.root, "app_state"), state <> "\n")
        assert {out, 0} = sh(ctx, ["restore", @tag_a])
        assert out =~ "put back", "#{state}: #{out}"
        assert File.read!(db(ctx)) == "before"
      end
    end

    # (round P27 — idempotent: refused only when something would be lost)
    # put back once, then asked again (the runbook's step 4 begun again):
    # nothing to do, said so, success — the database untouched
    test "a copy already put back, asked again: already as it was — success, nothing changed",
         ctx do
      File.write!(db(ctx), "before")
      assert {_, 0} = sh(ctx, ["snapshot", @tag_a])
      File.write!(db(ctx), "after")
      assert {_, 0} = sh(ctx, ["restore", @tag_a])
      assert {out, 0} = sh(ctx, ["restore", @tag_a])
      assert out =~ "already as it was before #{@tag_a}"
      assert File.read!(db(ctx)) == "before"
    end

    # …but written to since (or a -wal the copy hasn't): refused, the fact
    # said — never a reason it can't know
    test "a copy put back, then written to: refused, saying it's settled — not why", ctx do
      File.write!(db(ctx), "before")
      assert {_, 0} = sh(ctx, ["snapshot", @tag_a])
      assert {_, 0} = sh(ctx, ["restore", @tag_a])
      File.write!(db(ctx, "hoodride.db-wal"), "written since")
      assert {out, code} = sh(ctx, ["restore", @tag_a])
      assert code != 0
      assert out =~ "copy #{@tag_a} is settled — no longer marked as the way back"
      refute out =~ "answered"
      assert File.read!(db(ctx, "hoodride.db-wal")) == "written since"
    end

    # (the 80-item check, B1 — reproduced: putting back killed between its
    # renames left the copy's database beside the live -wal — "database disk
    # image is malformed", or worse, a mix that opens. dpkg's way: the
    # operation's state written before it acts, and nothing goes on until
    # it's run again) a mark in the database's folder while the files are
    # renamed — the app's unit refuses to start on it (AssertPathExists=!),
    # a copy refuses to be made from it; putting back again finishes the job
    # and removes it
    test "putting back cut off between its renames: marked; nothing copied from it; done again: whole",
         ctx do
      File.write!(db(ctx), "copy db")
      File.write!(db(ctx, "hoodride.db-wal"), "copy wal")
      assert {_, 0} = sh(ctx, ["snapshot", @tag_a])
      File.write!(db(ctx), "live db")
      File.write!(db(ctx, "hoodride.db-wal"), "live wal")

      # an `mv` stand-in: the first rename done, then the put-back KILLed
      stub = Path.join(ctx.root, "killmv")
      File.mkdir_p!(stub)

      File.write!(Path.join(stub, "mv"), """
      #!/bin/bash
      n=$(cat "#{slash(ctx.root)}/mv.n" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "#{slash(ctx.root)}/mv.n"
      case "$*" in *.restoring-hoodride.db-wal*) kill -KILL "$PPID"; exit 1 ;; esac
      exec /usr/bin/mv "$@"
      """)

      File.chmod!(Path.join(stub, "mv"), 0o755)

      {_, code} =
        Hoodride.TestHelpers.bash_capture(
          ["-c", ~s|PATH="$(cd "$0" && pwd):$PATH"; exec bash #{@script} "$@"|, slash(stub)] ++
            ["restore", @tag_a],
          env: [
            {"HOODRIDE_DB_DIR", slash(ctx.dir)},
            {"HOODRIDE_DB_COPIES", slash(ctx.copies)},
            {"HOODRIDE_SYSTEMCTL", slash(ctx.app_sc)}
          ]
        )

      assert code != 0
      # the mix: the copy's database beside the live -wal — and the mark
      assert File.read!(db(ctx)) == "copy db"
      assert File.read!(db(ctx, "hoodride.db-wal")) == "live wal"
      assert File.read!(db(ctx, ".putting-back")) =~ @tag_a

      # no copy is ever made of the mix
      assert {out, code} = sh(ctx, ["snapshot", @tag_b])
      assert code != 0
      assert out =~ "putting back copy #{@tag_a} was cut off — put it back again first"
      refute File.exists?(Path.join([ctx.copies, @tag_b, "complete"]))

      # put back again: whole, the mark gone
      assert {out, 0} = sh(ctx, ["restore", @tag_a])
      assert out =~ "put back"
      assert File.read!(db(ctx)) == "copy db"
      assert File.read!(db(ctx, "hoodride.db-wal")) == "copy wal"
      refute File.exists?(db(ctx, ".putting-back"))
    end

    test "the app never starts on a put-back that was cut off (its unit's assert)" do
      unit = File.read!(Path.expand("../../deploy/hoodride.service", __DIR__))
      [unit_section] = Regex.run(~r/\[Unit\](.*?)\n\[/s, unit, capture: :all_but_first)
      assert unit_section =~ ~r{^AssertPathExists=!/var/lib/hoodride/\.putting-back$}m
    end

    # (review of 2026.12.6 — reproduced: the mark removed before it was
    # written again; that failing — a full disk — or killed in between, the
    # half put-back database lost the one thing keeping the app off it) the
    # standard replace: written beside, flushed, renamed over — a mark there
    # stays until the put-back is whole
    test "a cut-off put-back's mark survives a retry that fails, or is killed", ctx do
      File.write!(db(ctx), "copy db")
      assert {_, 0} = sh(ctx, ["snapshot", @tag_a])
      stub = Path.join(ctx.root, "retrystub")
      File.mkdir_p!(stub)

      retry = fn tool, script ->
        for f <- File.ls!(stub), do: File.rm!(Path.join(stub, f))
        File.write!(Path.join(stub, tool), "#!/bin/bash\n" <> script)
        File.chmod!(Path.join(stub, tool), 0o755)

        Hoodride.TestHelpers.bash_capture(
          ["-c", ~s|PATH="$(cd "$0" && pwd):$PATH"; exec bash #{@script} "$@"|, slash(stub)] ++
            ["restore", @tag_a],
          env: [
            {"HOODRIDE_DB_DIR", slash(ctx.dir)},
            {"HOODRIDE_DB_COPIES", slash(ctx.copies)},
            {"HOODRIDE_SYSTEMCTL", slash(ctx.app_sc)}
          ]
        )
      end

      n = slash(Path.join(ctx.root, "retry.n"))

      for {what, tool, script} <- [
            {"the mark's flush refused", "sync",
             ~s|n=$(($(cat "#{n}" 2>/dev/null \|\| echo 0) + 1)); echo "$n" > "#{n}"; [ "$n" != 2 ]\n|},
            {"killed as the mark is touched", "rm",
             ~s|case "$*" in *putting-back*) kill -KILL "$PPID"; exit 1 ;; esac\nexec /usr/bin/rm "$@"\n|}
          ] do
        File.rm(Path.join(ctx.root, "retry.n"))
        # (a put-back cut off half way: a mix, and its mark)
        File.write!(db(ctx), "a mix")
        File.write!(db(ctx, ".putting-back"), @tag_a <> "\n")
        {out, code} = retry.(tool, script)

        # (finished whole, or the mark still there — never neither)
        if code == 0,
          do: assert(File.read!(db(ctx)) == "copy db", what),
          else: assert(File.read!(db(ctx, ".putting-back")) =~ @tag_a, "#{what}: #{out}")

        refute out =~ "untouched", what
      end

      # …and the next try finishes the job
      assert {_, 0} = sh(ctx, ["restore", @tag_a])
      assert File.read!(db(ctx)) == "copy db"
      refute File.exists?(db(ctx, ".putting-back"))
    end

    # (review of 2026.12.7 — reproduced: a folder where the mark goes, by a
    # mistake by hand, and no put-back could ever finish: `mv` won't replace
    # a folder, the app kept off its database for good) it names no copy:
    # cleared
    test "a folder where the put-back's mark goes: cleared, the put-back done", ctx do
      File.write!(db(ctx), "copy db")
      assert {_, 0} = sh(ctx, ["snapshot", @tag_a])
      File.write!(db(ctx), "live db")
      File.mkdir_p!(db(ctx, ".putting-back/x"))
      assert {out, 0} = sh(ctx, ["restore", @tag_a])
      assert out =~ "database put back"
      assert File.read!(db(ctx)) == "copy db"
      refute File.exists?(db(ctx, ".putting-back"))
    end

    # (test-gap review, 2026-12-29) the unit's path is db_copy.sh's own mark:
    # one renamed without the other, the assert would guard nothing
    test "the unit's assert names the very file db_copy.sh writes" do
      script = File.read!(Path.expand("../../deploy/db_copy.sh", __DIR__))

      [dir] =
        Regex.run(~r/^DIR="\$\{HOODRIDE_DB_DIR:-([^}]+)\}"/m, script, capture: :all_but_first)

      [name] = Regex.run(~r/^MARK="\$DIR\/([^"]+)"/m, script, capture: :all_but_first)
      unit = File.read!(Path.expand("../../deploy/hoodride.service", __DIR__))
      assert unit =~ "\nAssertPathExists=!#{dir}/#{name}\n"
    end

    # (test-gap review — reproduced: a put-back of a settled copy cut off;
    # the next deploy prunes BEFORE its own copy, whose refusal says "put it
    # back again first" — the very copy it named was gone) held, as zfs
    # holds a snapshot in use: neither prune takes it until it's put back
    test "the copy a cut-off put-back needs is never pruned", ctx do
      made = fn tag ->
        dir = Path.join(ctx.copies, tag)
        File.mkdir_p!(dir)
        File.write!(Path.join(dir, "complete"), "hoodride.db\n")
        File.write!(Path.join(dir, "hoodride.db"), "copy " <> tag)
        dir
      end

      File.write!(db(ctx), "a mix")
      [a, b, c] = Enum.map(["20261201-000001", "20261202-000001", "20261203-000001"], made)
      File.write!(db(ctx, ".putting-back"), "20261201-000001\n")

      assert {_, 0} = sh(ctx, ["prune", "1"])
      assert {File.exists?(a), File.exists?(b), File.exists?(c)} == {true, false, true}
      assert {_, 0} = sh(ctx, ["prune-old", "13"], [{"HOODRIDE_NOW", "20261229-000000"}])
      assert {File.exists?(a), File.exists?(c)} == {true, false}

      # put back again — by the very command the refusal gives, though that
      # copy is a settled one (begun already: finished, never refused):
      # whole, the mark gone — and prunable like any other
      assert {out, _} = sh(ctx, ["snapshot", @tag_b])

      assert [cmd] =
               Regex.run(~r/sudo hoodride-db-copy (restore .*)$/m, out, capture: :all_but_first)

      assert {_, 0} = sh(ctx, cmd |> String.trim() |> String.split(" "))
      assert File.read!(db(ctx)) == "copy 20261201-000001"
      refute File.exists?(db(ctx, ".putting-back"))
      assert {_, 0} = sh(ctx, ["prune-old", "13"], [{"HOODRIDE_NOW", "20261229-000000"}])
      refute File.exists?(a)
    end

    # (test-gap review) a mark whose words are junk: still refused, no
    # name made up from them
    test "a put-back's mark holding junk: still refused, naming no copy", ctx do
      File.write!(db(ctx), "a mix")
      File.write!(db(ctx, ".putting-back"), "../../etc; rm -rf /\n")
      assert {out, code} = sh(ctx, ["snapshot", @tag_b])
      assert code != 0

      assert out =~
               "putting back copy TAG was cut off — put it back again first: sudo hoodride-db-copy restore TAG"

      refute File.exists?(Path.join(ctx.copies, @tag_b))
      # (which copy it needs, unknown: none pruned)
      for t <- ["20261201-000001", "20261202-000001"], do: File.mkdir_p!(Path.join(ctx.copies, t))
      assert {_, 0} = sh(ctx, ["prune", "1"])
      assert {_, 0} = sh(ctx, ["prune-old", "13"], [{"HOODRIDE_NOW", "20261229-000000"}])

      for t <- ["20261201-000001", "20261202-000001"],
          do: assert(File.exists?(Path.join(ctx.copies, t)))
    end

    # (test-gap review) put back already, its mark left (cut off right
    # before it went): asked again — done, the mark gone
    test "already as it was, the mark left behind: the mark removed", ctx do
      File.write!(db(ctx), "copy db")
      assert {_, 0} = sh(ctx, ["snapshot", @tag_a])
      File.rm!(Path.join([ctx.copies, @tag_a, "unsettled"]))
      File.write!(db(ctx, ".putting-back"), @tag_a <> "\n")
      assert {out, 0} = sh(ctx, ["restore", @tag_a])
      assert out =~ "already as it was"
      refute File.exists?(db(ctx, ".putting-back"))
      assert {_, 0} = sh(ctx, ["snapshot", @tag_b])
    end

    # (test-gap review) the disk refusing: a `sync` stand-in failing its
    # Nth call — the 2nd is the mark's (nothing live touched yet), the 5th
    # the mark's removal (put back: the copy kept as the way back)
    test "the mark can't be flushed: the database untouched; its removal can't: put back, the copy kept",
         ctx do
      File.write!(db(ctx), "copy db")
      assert {_, 0} = sh(ctx, ["snapshot", @tag_a])
      stub = Path.join(ctx.root, "nosync")
      File.mkdir_p!(stub)

      restore = fn nth ->
        File.write!(Path.join(stub, "n"), "0")

        File.write!(Path.join(stub, "sync"), """
        #!/bin/bash
        n=$(($(cat "#{slash(stub)}/n") + 1)); echo "$n" > "#{slash(stub)}/n"
        [ "$n" != #{nth} ]
        """)

        File.chmod!(Path.join(stub, "sync"), 0o755)

        Hoodride.TestHelpers.bash_capture(
          ["-c", ~s|PATH="$(cd "$0" && pwd):$PATH"; exec bash #{@script} "$@"|, slash(stub)] ++
            ["restore", @tag_a],
          env: [
            {"HOODRIDE_DB_DIR", slash(ctx.dir)},
            {"HOODRIDE_DB_COPIES", slash(ctx.copies)},
            {"HOODRIDE_SYSTEMCTL", slash(ctx.app_sc)}
          ]
        )
      end

      File.write!(db(ctx), "live db")
      assert {out, code} = restore.(2)
      assert code not in [0, 3]
      assert out =~ "couldn't mark the put-back on disk — the database untouched"
      assert File.read!(db(ctx)) == "live db"
      refute File.exists?(db(ctx, ".putting-back"))
      assert File.exists?(Path.join([ctx.copies, @tag_a, "unsettled"]))

      assert {out, 3} = restore.(5)
      assert out =~ "database put back, but couldn't remove"
      assert File.read!(db(ctx)) == "copy db"
      assert File.exists?(Path.join([ctx.copies, @tag_a, "unsettled"]))
    end

    # (round P29 — reproduced with a power cut in WSL: the kernel holds
    # writes ~30 s, the copy's files and its "complete" list came back EMPTY,
    # and restore then "put back" no files — the live database deleted.
    # Standard: the data flushed to disk BEFORE the record that says it's
    # done, the record flushed after.) A `sync` stand-in notes, at each
    # call, what the copy and the database's folder held
    defp sync_log(ctx, args) do
      stub = Path.join(ctx.root, "stub")
      log = Path.join(ctx.root, "sync.log")
      File.mkdir_p!(stub)

      File.write!(Path.join(stub, "sync"), """
      #!/bin/bash
      c="$HR_COPY"
      printf 'args=%s db=%s complete=%s tmp=%s mark=%s staged=%s live=%s\\n' "$*" \
        "$(cat "$c/hoodride.db" 2>/dev/null)" "$([ -e "$c/complete" ] && cat "$c/complete" | tr '\\n' , || echo none)" \
        "$([ -e "$c/complete.tmp" ] && cat "$c/complete.tmp" | tr '\\n' , || echo none)" \
        "$([ -e "$c/unsettled" ] && echo y || echo n)" \
        "$([ -e "$HR_DIR/.restoring-hoodride.db" ] && echo y || echo n)" \
        "$(cat "$HR_DIR/hoodride.db" 2>/dev/null)" >> "$HR_LOG"
      """)

      File.chmod!(Path.join(stub, "sync"), 0o755)

      {out, code} =
        Hoodride.TestHelpers.bash_capture(
          # (the folder as bash names it: a C:/… path breaks PATH at its ":")
          [
            "-c",
            ~s|PATH="$(cd "$0" && pwd):$PATH"; exec bash #{@script} "$@"|,
            slash(stub) | args
          ],
          env: [
            {"HOODRIDE_DB_DIR", slash(ctx.dir)},
            {"HOODRIDE_DB_COPIES", slash(ctx.copies)},
            {"HOODRIDE_SYSTEMCTL", slash(ctx.app_sc)},
            {"HR_COPY", slash(Path.join(ctx.copies, List.last(args)))},
            {"HR_DIR", slash(ctx.dir)},
            {"HR_LOG", slash(log)}
          ]
        )

      calls =
        if File.exists?(log), do: File.read!(log) |> String.split("\n", trim: true), else: []

      File.rm(log)
      {out, code, calls}
    end

    test "the copy is flushed to disk before it's marked finished, and the mark after", ctx do
      File.write!(db(ctx), "before")
      {out, 0, calls} = sync_log(ctx, ["snapshot", @tag_a])
      assert out =~ "database copied"
      # the copy's bytes on disk while "complete" isn't written yet
      assert Enum.any?(calls, &(&1 =~ "db=before complete=none")), inspect(calls)
      # (the 80-item check, B3 — reproduced: a cut between writing
      # "complete" and its flush can leave it EMPTY, and restore then puts
      # back no files: the live database deleted. LWN, the ext4 rename
      # debate: write a temp file, flush it, rename it, flush again) the
      # list on disk under another name before "complete" exists at all
      assert Enum.any?(calls, &(&1 =~ "db=before complete=none tmp=hoodride.db,")),
             inspect(calls)

      # and the finished list itself flushed
      assert List.last(calls) =~ "db=before complete=hoodride.db,", inspect(calls)
    end

    test "putting back: the staged files flushed before the renames, the database before the mark goes",
         ctx do
      File.write!(db(ctx), "before")
      assert {_, 0} = sh(ctx, ["snapshot", @tag_a])
      File.write!(db(ctx), "after")
      {out, 0, calls} = sync_log(ctx, ["restore", @tag_a])
      assert out =~ "put back"
      assert Enum.any?(calls, &(&1 =~ "staged=y live=after")), inspect(calls)
      # put back and flushed while the copy is still marked the way back
      assert Enum.any?(calls, &(&1 =~ "mark=y staged=n live=before")), inspect(calls)
      assert File.read!(db(ctx)) == "before"
    end

    # putting it back failing half-way (a full disk, a missing file): the
    # live database must be exactly as it was — never gone or half-written
    # (an empty one gets created at start and looks like "no accounts")
    test "putting back failing half-way: the database left exactly as it was", ctx do
      File.write!(db(ctx), "live")
      File.write!(db(ctx, "hoodride.db-wal"), "live wal")
      assert {_, 0} = sh(ctx, ["snapshot", @tag_a])
      File.write!(db(ctx), "changed by the new version")
      File.write!(db(ctx, "hoodride.db-wal"), "changed wal")
      # the copy's -wal missing: the second file can't be copied
      File.rm!(Path.join([ctx.copies, @tag_a, "hoodride.db-wal"]))

      assert {_, code} = sh(ctx, ["restore", @tag_a])
      assert code != 0
      assert File.read!(db(ctx)) == "changed by the new version"
      assert File.read!(db(ctx, "hoodride.db-wal")) == "changed wal"

      assert File.ls!(ctx.dir) |> Enum.sort() == ["hoodride.db", "hoodride.db-wal"],
             "a half-finished file left behind"

      # (round P20) not put back: still the way back — its mark kept (the
      # updater names a copy to put back only while it's there)
      assert File.exists?(Path.join([ctx.copies, @tag_a, "unsettled"]))
    end

    # a copy failing half-way must not leave its half behind: copies of
    # failed deploys are never pruned, and they'd fill the disk under the
    # running app
    test "a copy failing half-way leaves nothing behind", ctx do
      File.write!(db(ctx), "live")
      # (its -wal a folder: that file can't be copied)
      File.mkdir_p!(db(ctx, "hoodride.db-wal"))
      assert {_, code} = sh(ctx, ["snapshot", @tag_a])
      assert code != 0
      refute File.exists?(Path.join(ctx.copies, @tag_a))
      assert File.read!(db(ctx)) == "live"
    end

    # not enough room for the copy (and as much again to spare): refused
    # before anything is written — the running app keeps its free space
    test "not enough free disk for the copy: refused before writing anything", ctx do
      File.write!(db(ctx), String.duplicate("x", 10_000))
      assert {out, code} = sh(ctx, ["snapshot", @tag_a], [{"HOODRIDE_DB_FREE_BYTES", "15000"}])
      assert code != 0 and out =~ "free", out
      refute File.exists?(Path.join(ctx.copies, @tag_a))
      # plenty: copied
      assert {_, 0} = sh(ctx, ["snapshot", @tag_a], [{"HOODRIDE_DB_FREE_BYTES", "10000000"}])
    end

    test "only release names: anything else refused (no path in or out of the copies folder)",
         ctx do
      File.write!(db(ctx), "live")

      for bad <- ["../x", "", "20261111", "20261111-090000/../..", "a b"] do
        assert {out, code} = sh(ctx, ["snapshot", bad])
        assert code != 0 and out =~ "not a release name", inspect({bad, out})
      end

      refute File.exists?(ctx.copies)
    end

    test "prune keeps the newest N copies, removes the older ones", ctx do
      File.write!(db(ctx), "x")

      tags = [
        "20261101-000000",
        "20261102-000000",
        "20261103-000000",
        "20261104-000000",
        "20261105-000000"
      ]

      for t <- tags do
        assert {_, 0} = sh(ctx, ["snapshot", t])
        # (each deploy went live)
        assert {_, 0} = sh(ctx, ["settle", t])
      end

      assert {_, 0} = sh(ctx, ["prune", "3"])
      assert Enum.sort(File.ls!(ctx.copies)) == Enum.take(tags, -3)
      assert {_, code} = sh(ctx, ["prune", "0"])
      assert code != 0
    end

    # (round P8 — a pre-upgrade copy rotated out only once its upgrade ended
    # well: FirekeepHQ's marker, instrukt's "nothing deleted after a failed
    # upgrade") a deploy cut off or left down keeps its copy through later
    # deploys' pruning — only age removes it; one put back is settled
    # (round P9) an unsettled copy is neither removed NOR counted: two
    # settled older copies, two unsettled newer — "keep 2" keeps all four
    test "prune: unsettled copies don't count toward the newest N", ctx do
      File.write!(db(ctx), "x")

      for t <- ["20261101-000000", "20261102-000000"] do
        assert {_, 0} = sh(ctx, ["snapshot", t])
        assert {_, 0} = sh(ctx, ["settle", t])
      end

      for t <- ["20261103-000000", "20261104-000000"],
          do: assert({_, 0} = sh(ctx, ["snapshot", t]))

      assert {_, 0} = sh(ctx, ["prune", "2"])
      assert length(File.ls!(ctx.copies)) == 4
    end

    test "prune never rotates out a copy whose deploy didn't end well", ctx do
      File.write!(db(ctx), "before the cut-off update")
      assert {_, 0} = sh(ctx, ["snapshot", "20261101-000000"])
      File.write!(db(ctx), "half changed")

      later = ["20261102-000000", "20261103-000000", "20261104-000000"]

      for t <- later do
        assert {_, 0} = sh(ctx, ["snapshot", t])
        assert {_, 0} = sh(ctx, ["prune", "2"])
      end

      # the cut-off one kept; the later ones (never settled either) kept too
      assert "20261101-000000" in File.ls!(ctx.copies)

      assert File.read!(Path.join([ctx.copies, "20261101-000000", "hoodride.db"])) ==
               "before the cut-off update"

      # put back: settled — rotated out like any other
      assert {_, 0} = sh(ctx, ["restore", "20261102-000000"])
      refute File.exists?(Path.join([ctx.copies, "20261102-000000", "unsettled"]))
      for t <- ["20261103-000000", "20261104-000000"], do: sh(ctx, ["settle", t])
      assert {_, 0} = sh(ctx, ["prune", "2"])

      assert Enum.sort(File.ls!(ctx.copies)) == [
               "20261101-000000",
               "20261103-000000",
               "20261104-000000"
             ]

      # …and age removes it all the same (the privacy page's 14 days)
      assert {_, 0} = sh(ctx, ["prune-old", "13"], [{"HOODRIDE_NOW", "20261116-000000"}])
      refute "20261101-000000" in File.ls!(ctx.copies)
      assert {_, code} = sh(ctx, ["settle", "x"])
      assert code != 0
    end

    # (owner, 2026-12-06 — the privacy page: "we keep a copy of its database
    # for up to 14 days"; Slack's backups: 14 days) by AGE too, not only by
    # count: with no deploy for months, the newest copies stayed for months —
    # accounts deleted meanwhile in them. Run daily by a timer (setup.sh) and
    # at each deploy. The release name is when the copy was made (UTC)
    test "prune-old removes every copy older than N days — finished or not", ctx do
      File.write!(db(ctx), "x")

      for t <- ["20261101-120000", "20261120-120000", "20261122-120001"],
          do: assert({_, 0} = sh(ctx, ["snapshot", t]))

      # a half-made copy (no "complete" list) of an old failed deploy
      File.mkdir_p!(Path.join(ctx.copies, "20261102-000000"))

      now = [{"HOODRIDE_NOW", "20261206-120000"}]
      assert {_, 0} = sh(ctx, ["prune-old", "14"], now)
      # 14 days before 2026-12-06 12:00 is 2026-11-22 12:00: older ones go
      assert Enum.sort(File.ls!(ctx.copies)) == ["20261122-120001"]

      assert {_, code} = sh(ctx, ["prune-old", "0"], now)
      assert code != 0
      assert {_, code} = sh(ctx, ["prune-old", "x"], now)
      assert code != 0
    end

    test "prune-old with no copies yet: nothing to do", ctx do
      assert {_, 0} = sh(ctx, ["prune-old", "14"])
    end

    # (round B11) a fresh server's first deploy prunes BEFORE its first copy
    # (deploy.sh): no copies folder yet — nothing to do, never a failure
    test "prune with no copies yet (a first deploy): nothing to do", ctx do
      refute File.exists?(ctx.copies)
      assert {_, 0} = sh(ctx, ["prune", "2"])
    end

    # (round 11 — two reviewers) the folder EXISTS but holds no copy (every
    # one aged out, or only something else): "found nothing" failed the
    # script — the daily timer shown failed every day until the next deploy
    test "every copy aged out — or none but other names: still fine, both prunes", ctx do
      File.mkdir_p!(ctx.copies)
      now = [{"HOODRIDE_NOW", "20261206-120000"}]
      assert {_, 0} = sh(ctx, ["prune-old", "13"], now)
      assert {_, 0} = sh(ctx, ["prune", "3"])

      File.mkdir_p!(Path.join(ctx.copies, "notatag"))
      assert {_, 0} = sh(ctx, ["prune-old", "13"], now)
      assert {_, 0} = sh(ctx, ["prune", "3"])
      assert File.ls!(ctx.copies) == ["notatag"]
    end

    # (round 12) the line is exactly D days, to the second: the copies above
    # sat 1 s inside it and 2 DAYS outside — "older than D + 1 days" or
    # "compare dates only" passed (a reviewer's mutants), copies living to 15
    test "prune-old: the line is exactly D days, to the second", ctx do
      for t <- ["20261123-115959", "20261123-120000", "20261123-120001"],
          do: File.mkdir_p!(Path.join(ctx.copies, t))

      # (a zone far from UTC: the line must not move with the machine's —
      # round 13. A POSIX zone, not a name: Git Bash has no zone files and
      # quietly took "America/Chicago" for UTC, testing nothing — round 14;
      # so it's checked to have taken effect. The locale: a non-byte one,
      # for good measure — fixed-shape names sort alike either way)
      zone = {"TZ", "CST6CDT"}

      assert {"0600
", 0} =
               System.cmd("bash", ["-c", "date -d '2026-12-06 12:00:00 UTC' +%H%M"], env: [zone])

      env = [{"HOODRIDE_NOW", "20261206-120000"}, zone, {"LC_ALL", "en_US.UTF-8"}]

      assert {out, 0} = sh(ctx, ["prune-old", "13"], env)
      # 13 days + 1 s old goes (and says so); exactly 13 days, or less, stays
      assert Enum.sort(File.ls!(ctx.copies)) == ["20261123-120000", "20261123-120001"]
      assert out =~ "removed database copy 20261123-115959"
    end

    # (round 12) a day count `date` can't hold made a negative year, and the
    # compare then removed a NEW copy (a reviewer, 99999999): at most 4 digits
    test "prune-old refuses a day count too big for a date", ctx do
      File.mkdir_p!(Path.join(ctx.copies, "20271231-000000"))
      # (the smallest count that makes one: 6 digits — round 13)
      assert {_, code} = sh(ctx, ["prune-old", "999999"], [{"HOODRIDE_NOW", "20261206-120000"}])
      assert code != 0
      assert File.ls!(ctx.copies) == ["20271231-000000"]
    end

    # (round 11) the page says "up to 14 days": a copy removed once older than
    # N days, by a run once a day, lives at most N + 1 days — so N is 13, the
    # run on time: no random delay on top, and to the second (round 12:
    # systemd's default lets a timer start up to a minute late, at a spot that
    # moves with each boot). Each deploy prunes alike. (Server off at
    # midnight: the missed run comes at boot — later by that long; docs)
    test "no copy outlives the privacy page's 14 days: older than 13, daily, on time" do
      service = File.read!("deploy/hoodride-copies-prune.service")
      timer = File.read!("deploy/hoodride-copies-prune.timer")

      [_, n] =
        Regex.run(~r/^ExecStart=\/usr\/local\/sbin\/hoodride-db-copy prune-old (\d+)$/m, service)

      assert timer =~ ~r/^OnCalendar=daily$/m
      assert timer =~ ~r/^AccuracySec=1s$/m
      refute timer =~ "RandomizedDelaySec"
      assert String.to_integer(n) + 1 <= 14
      assert File.read!("priv/static/privacy.html") =~ "for up to 14 days"

      assert File.read!("deploy/deploy.sh") =~
               ~r/^sudo \/usr\/local\/sbin\/hoodride-db-copy prune-old #{n}$/m
    end

    # (lines anchored — round 12: a commented-out line passed)
    test "the daily timer: installed and started by setup.sh, missed days run at boot" do
      timer = File.read!("deploy/hoodride-copies-prune.timer")
      setup = File.read!("deploy/setup.sh")

      assert timer =~ ~r/^Persistent=true$/m
      assert setup =~ ~r/^install -m 0644 "\$HERE\/hoodride-copies-prune\.service" /m
      assert setup =~ ~r/^install -m 0644 "\$HERE\/hoodride-copies-prune\.timer" /m
      assert setup =~ ~r/^systemctl enable --now hoodride-copies-prune\.timer/m
    end

    # (round 11) a server set up before the timer existed: deploy.sh says so
    # and stops, else the copies went only at deploys and the page's 14 days
    # broke between them. Its own check lines RUN, systemctl a stand-in that
    # answers only the exact question (round 12: a check asking about the
    # .service — "static", exit 0 — let a deploy run with the timer off).
    # FIRST of the checks (round 12: setup.sh installs the helpers too — one
    # run, not two bounces), so before anything is fetched or built
    test "deploy.sh stops until the daily timer is on, saying how — first" do
      deploy = File.read!("deploy/deploy.sh")
      [check] = Regex.run(~r/^if ! systemctl is-enabled.*?^fi$/ms, deploy)

      {at, _} = :binary.match(deploy, check)
      {helpers, _} = :binary.match(deploy, "for pair in db_copy.sh")
      # (wizard part 1) the release, downloaded or built, comes after
      {fetch, _} = :binary.match(deploy, ~s(NEW="$APP/releases/))
      assert at < helpers and at < fetch

      run = fn enabled ->
        fake = """
        HERE_Q=/home/me/hoodride/deploy
        systemctl() {
          [ "$*" = "is-enabled --quiet hoodride-copies-prune.timer" ] || return 0
          return #{if enabled, do: 0, else: 1}
        }
        """

        System.cmd("bash", ["-c", fake <> check <> "\necho went-on\n"], stderr_to_stdout: true)
      end

      assert {out, 1} = run.(false)
      assert out =~ "isn't on"
      assert out =~ "sudo bash /home/me/hoodride/deploy/setup.sh"
      refute out =~ "went-on"

      assert {out, 0} = run.(true)
      assert out =~ "went-on"
    end
  end

  # switch.sh RUN for real (its own bash, the real db_copy.sh): only the
  # service manager and the health check are stand-ins — a fake systemctl
  # logging each stop/start, whose start of the NEW release "changes the
  # database" (as a migration would), and a health check per release.
  # ("current" is a file holding the path: no symlinks on this machine —
  # the same scenarios were also run in Linux with real symlinks.)
  describe "switch.sh" do
    @old "20261111-080000"
    @new "20261111-090000"

    setup ctx do
      app = Path.join(ctx.root, "app")
      for r <- [@old, @new], do: File.mkdir_p!(Path.join([app, "releases", r]))
      File.write!(Path.join(app, "current"), slash(Path.join([app, "releases", @old])))
      File.write!(db(ctx), "accounts v1\n")

      systemctl = Path.join(ctx.root, "systemctl.sh")

      File.write!(systemctl, """
      #!/bin/bash
      rel="$(basename "$(cat "$FAKE_APP/current")")"
      case "$1" in
        stop) echo "stop" >> "$FAKE_APP/log"; [ -e "$FAKE_APP/stop_fails" ] && exit 1
          # (round P2: the rollback's stop — the second — failing)
          [ -e "$FAKE_APP/second_stop_fails" ] && [ "$(grep -c '^stop$' "$FAKE_APP/log")" -ge 2 ] && exit 1
          echo inactive > "$FAKE_APP/state"
          exit 0 ;;
        start)
          echo "start $rel" >> "$FAKE_APP/log"
          [ -e "$FAKE_APP/start_fails_$rel" ] && exit 1
          echo active > "$FAKE_APP/state"
          [ "$rel" = "#{@new}" ] && echo "changed by the new version" >> "$FAKE_DB/hoodride.db"
          exit 0 ;;
        # (B5: db_copy.sh's restore asks — running until a stop worked)
        show) cat "$FAKE_APP/state" 2>/dev/null || echo active ;;
      esac
      """)

      # (GitHub's Linux: switch.sh runs these stand-ins itself — they must be
      # executable; WSL's /mnt/c shows every file executable, /tmp doesn't)
      File.chmod!(systemctl, 0o755)

      # (round B7 — the release phase, Heroku/Fly/Northflank: the new
      # release's database changes run on their own, no time limit, after
      # the copy and before it starts — a fake changing the database as a
      # migration would)
      migrate = Path.join(ctx.root, "migrate.sh")

      File.write!(migrate, """
      #!/bin/bash
      if [ "$1" = "--stop" ]; then
        echo "migrate stop" >> "$FAKE_APP/log"
        # (round P7: the rollback's stop — once changes began; the stop
        # before anything: first_migrate_stop_fails)
        [ -e "$FAKE_APP/migrate_stop_fails" ] && grep -q '^migrate [0-9]' "$FAKE_APP/log" && exit 1
        [ -e "$FAKE_APP/first_migrate_stop_fails" ] && exit 1
        exit 0
      fi
      rel="$(basename "$1")"
      echo "migrate $rel" >> "$FAKE_APP/log"
      [ -e "$FAKE_APP/migrate_fails" ] && { echo "migrated half" >> "$FAKE_DB/hoodride.db"; printf "boom: no space left on device"; exit 1; }
      echo "migrated by $rel" >> "$FAKE_DB/hoodride.db"
      exit 0
      """)

      File.chmod!(migrate, 0o755)

      dbcopy = Path.join(ctx.root, "dbcopy.sh")

      File.write!(
        dbcopy,
        ~s|#!/bin/bash\n[ "$1" = restore ] && echo "restore" >> "$FAKE_APP/log" && cat "$FAKE_APP/current" > "$FAKE_APP/current_at_restore"\n[ "$1" = restore ] && [ -d "$FAKE_APP/syncstub" ] && export PATH="$(cd "$FAKE_APP/syncstub" && pwd):$PATH"\n[ "$1" = settle ] && echo "settle" >> "$FAKE_APP/log"\nexec bash "#{slash(File.cwd!())}/deploy/db_copy.sh" "$@"\n|
      )

      File.chmod!(dbcopy, 0o755)

      %{app: app, systemctl: systemctl, dbcopy: dbcopy, migrate: migrate}
    end

    # health: a file per release saying it answers; anything else, given
    defp switch(ctx, opts \\ []) do
      rel = ~s[$(basename "$(cat "$FAKE_APP/current")")]
      healthy = Keyword.get(opts, :healthy, ~s([ -e "$FAKE_APP/healthy_#{rel}" ]))
      new = slash(Path.join([ctx.app, "releases", @new]))

      # (wizard part 2) steps: the updater's "::step"/"::result" lines asked for
      steps = if opts[:steps], do: [{"HOODRIDE_STEPS", "1"}], else: []

      System.cmd("bash", ["deploy/switch.sh", new],
        env: switch_env(ctx, healthy) ++ steps,
        stderr_to_stdout: true
      )
    end

    defp switch_env(ctx, healthy) do
      [
        {"HOODRIDE_DB_DIR", slash(ctx.dir)},
        {"HOODRIDE_DB_COPIES", slash(ctx.copies)},
        {"HOODRIDE_APP", slash(ctx.app)},
        {"HOODRIDE_CURRENT_FILE", "1"},
        {"HOODRIDE_SYSTEMCTL", slash(ctx.systemctl)},
        {"HOODRIDE_DBCOPY", slash(ctx.dbcopy)},
        {"HOODRIDE_MIGRATE", slash(ctx.migrate)},
        {"HOODRIDE_HEALTHY", healthy},
        {"HOODRIDE_DEPLOY_LOG", slash(Path.join(ctx.root, "deploy.log"))},
        {"FAKE_APP", slash(ctx.app)},
        {"FAKE_DB", slash(ctx.dir)}
      ]
    end

    defp healthy!(ctx, rel), do: File.write!(Path.join(ctx.app, "healthy_" <> rel), "")
    defp live(ctx), do: ctx.app |> Path.join("current") |> File.read!() |> Path.basename()

    defp log(ctx) do
      case File.read(Path.join(ctx.app, "log")) do
        {:ok, text} -> String.split(text, "\n", trim: true)
        _ -> []
      end
    end

    test "the new release answers: it's live, its database changes kept", ctx do
      healthy!(ctx, @new)
      assert {out, 0} = switch(ctx)
      assert out =~ "live:"
      assert live(ctx) == @new
      # (round P8: live — its copy settled, may be rotated out)
      assert log(ctx) == ["migrate stop", "stop", "migrate #{@new}", "start #{@new}", "settle"]
      assert File.exists?(Path.join([ctx.copies, @new, "complete"]))
      refute File.exists?(Path.join([ctx.copies, @new, "unsettled"]))
      assert File.read!(db(ctx)) =~ "migrated by #{@new}"
      assert File.read!(db(ctx)) =~ "changed by the new version"
      assert File.exists?(Path.join([ctx.copies, @new, "complete"]))
    end

    test "the new release doesn't answer: the database put back, THEN the old one started", ctx do
      healthy!(ctx, @old)
      assert {out, 1} = switch(ctx)
      assert out =~ "switched back"
      assert live(ctx) == @old

      assert log(ctx) == [
               "migrate stop",
               "stop",
               "migrate #{@new}",
               "start #{@new}",
               "stop",
               "migrate stop",
               "restore",
               "start #{@old}"
             ]

      assert File.read!(db(ctx)) == "accounts v1\n"
    end

    # (the 80-item check, B8) the app starts at boot: a reboot between
    # putting the copy back and switching back started the NEW version on
    # it — its changes run again, the copy already settled. Switched back
    # FIRST: whenever it boots, only the old version starts (on a database
    # it can read, or refused by Hoodride.SchemaCheck)
    # (the 80-item check, B2 — reproduced: only the flush AFTER the put-back
    # failing, switch.sh said "couldn't put the database back" — it had been
    # put back) the facts said: put back, not flushed; the app left stopped,
    # the copy still the way back
    test "the put-back database not flushed: said as put back, the app left stopped", ctx do
      stub = Path.join(ctx.app, "syncstub")
      File.mkdir_p!(stub)

      File.write!(Path.join(stub, "sync"), """
      #!/bin/bash
      n=$(cat "$FAKE_APP/sync.n" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$FAKE_APP/sync.n"
      # (the 4th: the staged files, the put-back's mark — B1 — written, then
      # renamed into place, then this one)
      [ "$n" = 4 ] && exit 1
      exit 0
      """)

      File.chmod!(Path.join(stub, "sync"), 0o755)
      healthy!(ctx, @old)
      assert {out, 1} = switch(ctx, steps: true)

      assert out =~
               "the database put back, but its last step on disk failed"

      refute out =~ "couldn't put the database back"
      assert out =~ "::result left_stopped"
      assert File.read!(db(ctx)) == "accounts v1\n"
      assert File.exists?(Path.join([ctx.copies, @new, "unsettled"]))
      refute "start #{@old}" in log(ctx)
    end

    test "switched back before the copy goes back: a boot in between never starts the new version",
         ctx do
      healthy!(ctx, @old)
      assert {_, 1} = switch(ctx)
      at_restore = File.read!(Path.join(ctx.app, "current_at_restore")) |> String.trim()
      assert Path.basename(at_restore) == @old
    end

    # (round B8 — systemd-run: the release phase is a unit of its own, never
    # tied to the ssh session) the connection dropped DURING the database
    # changes: the deploy's end, but the changes go on (a unit — or, before,
    # a VM that ignores a hang-up). The rollback stops them FIRST, waiting
    # for them, then puts the copy back — never a restore under changes
    # still being written
    test "the connection dropped during the database changes: stopped first, then the copy back",
         ctx do
      healthy!(ctx, @old)
      late = Path.join(ctx.root, "late_migrate.sh")

      File.write!(late, """
      #!/bin/bash
      if [ "$1" = "--stop" ]; then
        echo "migrate stop" >> "$FAKE_APP/log"
        if [ -f "$FAKE_APP/mig.pid" ]; then
          pid="$(cat "$FAKE_APP/mig.pid")"
          kill "$pid" 2>/dev/null
          while kill -0 "$pid" 2>/dev/null; do sleep 0.1; done
        fi
        exit 0
      fi
      echo "migrate $(basename "$1")" >> "$FAKE_APP/log"
      # (the unit: goes on by itself — writing late unless stopped)
      ( trap 'exit 0' TERM; while :; do echo "migrated late" >> "$FAKE_DB/hoodride.db"; sleep 0.05; done ) &
      echo $! > "$FAKE_APP/mig.pid"
      # (the connection gone: the deploy hung up, this waiter gone with it)
      kill -HUP $PPID
      exit 1
      """)

      File.chmod!(late, 0o755)

      env =
        switch_env(ctx, ~S{[ -e "$FAKE_APP/healthy_$(basename "$(cat "$FAKE_APP/current")")" ]})
        |> List.keystore("HOODRIDE_MIGRATE", 0, {"HOODRIDE_MIGRATE", slash(late)})

      # (round B10: the writer never outlives a failing test)
      pid_file = Path.join(ctx.app, "mig.pid")

      on_exit(fn ->
        with {:ok, p} <- File.read(pid_file),
             do: System.cmd("bash", ["-c", "kill #{String.trim(p)} 2>/dev/null; true"])
      end)

      new = slash(Path.join([ctx.app, "releases", @new]))
      {_, _} = System.cmd("bash", ["deploy/switch.sh", new], env: env, stderr_to_stdout: true)
      # (round B9: the writer gone — waited for, never a fixed sleep; then
      # nothing after the restore came from it)
      pid = ctx.app |> Path.join("mig.pid") |> File.read!() |> String.trim()
      # (bounded: a stop that broke shows here, with the log — never a hang)
      {_, waited} =
        System.cmd("bash", [
          "-c",
          "for _ in $(seq 1 100); do kill -0 #{pid} 2>/dev/null || exit 0; sleep 0.1; done; exit 1"
        ])

      assert waited == 0, "the writer still running: " <> inspect(log(ctx))
      assert File.read!(db(ctx)) == "accounts v1\n"
      log = log(ctx)
      # (stopped BEFORE the copy went back — the order itself)
      at = fn step -> Enum.find_index(log, &(&1 == step)) end
      assert at.("migrate stop") < at.("restore"), inspect(log)
      assert at.("restore") < at.("start #{@old}"), inspect(log)
      assert live(ctx) == @old
    end

    # (round B9) the database changes can't be stopped: the copy NOT put back
    # (it would go under changes still being written) — the app left
    # STOPPED, nothing started: down beats wrong
    test "the database changes can't be stopped: nothing put back, left STOPPED", ctx do
      File.write!(Path.join(ctx.app, "migrate_stop_fails"), "")
      assert {out, 1} = switch(ctx)
      assert out =~ "couldn't stop the database changes"
      assert out =~ "left STOPPED"
      refute "restore" in log(ctx)
      refute "start #{@old}" in log(ctx)
      assert Enum.take(log(ctx), -2) == ["stop", "migrate stop"]
      assert File.read!(db(ctx)) =~ "migrated by #{@new}"
      # (round P9) never put back: its copy kept out of rotation
      assert File.exists?(Path.join([ctx.copies, @new, "unsettled"]))
    end

    # (round B7) the new release's database changes failing: never started —
    # the copy put back, the old release started on it
    test "the new release's database changes fail: never started; the copy back, the old one started",
         ctx do
      healthy!(ctx, @old)
      File.write!(Path.join(ctx.app, "migrate_fails"), "")
      assert {out, 1} = switch(ctx)
      assert out =~ "database changes failed"
      assert out =~ "switched back"
      refute "start #{@new}" in log(ctx)

      assert log(ctx) == [
               "migrate stop",
               "stop",
               "migrate #{@new}",
               "stop",
               "migrate stop",
               "restore",
               "start #{@old}"
             ]

      # (round B9: the reason kept — on screen and in the deploy's log, read
      # after a dropped connection: Heroku's release-phase output)
      assert out =~ "boom: no space left on device"
      assert File.read!(Path.join(ctx.root, "deploy.log")) =~ "boom: no space left on device"
      assert live(ctx) == @old
      assert File.read!(db(ctx)) == "accounts v1\n"
    end

    test "the new release's start itself fails: rolled back the same way (never left on it)",
         ctx do
      healthy!(ctx, @old)
      File.write!(Path.join(ctx.app, "start_fails_" <> @new), "")
      assert {out, 1} = switch(ctx)
      # (round P1 — reached through the EXIT trap: the old one's check read
      # right, a bare `return` there gave the trap's status)
      assert out =~ "switched back"
      assert live(ctx) == @old
      assert List.last(log(ctx)) == "start #{@old}"
      assert File.read!(db(ctx)) == "accounts v1\n"
    end

    # (wizard part 2 — round P1) the updater reads only "::step NAME" and
    # "::result WORD" lines (update.sh): every way out, the right word — and
    # none of them without HOODRIDE_STEPS (a deploy by hand says what it said)
    # (11 runs of switch.sh: past ExUnit's 60 s on a busy PC — as the other
    # long Linux runs, ReleasePipelineTest's 480 s)
    @tag timeout: 480_000
    test "the updater's lines: every ending, its word", ctx do
      marks = fn out ->
        out |> String.split("\n") |> Enum.filter(&String.starts_with?(&1, "::"))
      end

      reset = fn ->
        File.chmod!(Path.join(ctx.app, "current"), 0o644)
        File.write!(Path.join(ctx.app, "current"), slash(Path.join([ctx.app, "releases", @old])))
        File.write!(db(ctx), "accounts v1\n")
        File.rm_rf!(ctx.copies)

        for f <-
              ~w(log healthy_#{@old} healthy_#{@new} start_fails_#{@new} migrate_fails migrate_stop_fails first_migrate_stop_fails stop_fails second_stop_fails),
            do: File.rm(Path.join(ctx.app, f))
      end

      all = ["::step copy", "::step changes", "::step start", "::step health"]

      cases = [
        {"live", fn -> healthy!(ctx, @new) end, [], all ++ ["::result live"]},
        {"health fails, the old one answers", fn -> healthy!(ctx, @old) end, [],
         all ++ ["::result switched_back"]},
        {"the start fails, the old one answers",
         fn ->
           healthy!(ctx, @old)
           File.write!(Path.join(ctx.app, "start_fails_" <> @new), "")
         end, [], ["::step copy", "::step changes", "::step start", "::result switched_back"]},
        {"neither answers", fn -> :ok end, [], all ++ ["::result down"]},
        # (round P9) changes left running from before that can't be stopped:
        # its own word — nothing touched (update.sh: never "still runs")
        {"leftover changes can't be stopped",
         fn -> File.write!(Path.join(ctx.app, "first_migrate_stop_fails"), "") end, [],
         ["::result changes_running"]},
        # (round P7) the switch itself failing (a disk gone read-only): the
        # start's step — never blamed on the database changes, which passed
        {"the switch can't be made",
         fn ->
           healthy!(ctx, @old)
           File.chmod!(Path.join(ctx.app, "current"), 0o444)
         end, [], ["::step copy", "::step changes", "::step start", :any_result]},
        {"its database changes fail",
         fn ->
           healthy!(ctx, @old)
           File.write!(Path.join(ctx.app, "migrate_fails"), "")
         end, [], ["::step copy", "::step changes", "::result switched_back"]},
        {"the copy can't be made", fn -> File.write!(ctx.copies, "in the way") end, [],
         ["::step copy", "::result unchanged"]},
        {"the changes can't be stopped",
         fn ->
           File.write!(Path.join(ctx.app, "migrate_stop_fails"), "")
         end, [], all ++ ["::result left_stopped"]},
        {"the copy can't be put back", fn -> healthy!(ctx, @old) end,
         [healthy: ~s(rm -f "#{slash(Path.join([ctx.copies, @new, "complete"]))}"; false)],
         all ++ ["::result left_stopped"]},
        {"the app can't be stopped first",
         fn -> File.write!(Path.join(ctx.app, "stop_fails"), "") end, [], ["::step copy"]},
        # (round P2) the rollback's own stop failing — the new one may still
        # run: down
        {"the rollback can't stop the app",
         fn -> File.write!(Path.join(ctx.app, "second_stop_fails"), "") end, [],
         all ++ ["::result not_stopped"]},
        # (round P4 — each way a rollback ends, its own word) no release
        # before to switch back to: the app left stopped
        {"no release before",
         fn ->
           File.write!(
             Path.join(ctx.app, "current"),
             slash(Path.join(ctx.app, "no-such-release"))
           )
         end, [], all ++ ["::result left_stopped"]}
      ]

      for {name, arrange, opts, want} <- cases do
        reset.()
        arrange.()
        {out, _} = switch(ctx, [steps: true] ++ opts)

        # (test-gap review, 2026-12-29) the copy's name said right before
        # its step, every time: written down before the copy is made
        want =
          Enum.flat_map(want, fn
            "::step copy" -> ["::copying #{@new}", "::step copy"]
            w -> [w]
          end)

        got = marks.(out)

        case List.last(want) do
          # (any ending — the steps reached are what's checked)
          :any_result ->
            steps = Enum.drop(want, -1)
            assert Enum.take(got, length(steps)) == steps, "#{name}: #{inspect(got)}\n#{out}"

            assert [<<"::result ", _::binary>>] = Enum.drop(got, length(steps)),
                   "#{name}: #{inspect(got)}"

          _ ->
            assert got == want, "#{name}: #{inspect(got)}\n#{out}"
        end
      end

      # by hand: never one of those lines
      reset.()
      healthy!(ctx, @new)
      {out, 0} = switch(ctx)
      assert marks.(out) == []
    end

    test "the copy can't be made: nothing switched, the running release starts again, the database untouched",
         ctx do
      # (the copies' folder can't be made: a file is in its place)
      File.write!(ctx.copies, "in the way")
      assert {out, 1} = switch(ctx)
      assert out =~ "couldn't copy the database"
      assert live(ctx) == @old
      assert log(ctx) == ["migrate stop", "stop", "start #{@old}"]
      assert File.read!(db(ctx)) == "accounts v1\n"
    end

    test "the copy can't be put back: the app left STOPPED — never the old one on a changed database",
         ctx do
      healthy!(ctx, @old)
      # the check fails AND the copy's gone by then
      gone = ~s(rm -f "#{slash(Path.join([ctx.copies, @new, "complete"]))}"; false)
      assert {out, 1} = switch(ctx, healthy: gone)
      assert out =~ "left STOPPED"
      # (the app stopped, then the database changes — round B8 — and nothing
      # started after)
      assert Enum.take(log(ctx), -3) == ["stop", "migrate stop", "restore"]
      refute "start #{@old}" in log(ctx)
    end

    test "cut off after the switch (a dropped connection): rolled back — never left on an unchecked release",
         ctx do
      healthy!(ctx, @old)
      # the deploy killed during its check
      assert {_, code} = switch(ctx, healthy: "kill -TERM $PPID; sleep 1; false")
      assert code != 0
      assert live(ctx) == @old
      assert List.last(log(ctx)) == "start #{@old}"
      assert File.read!(db(ctx)) == "accounts v1\n"
    end

    # an ssh connection dropping: the deploy's output goes nowhere (writing
    # to it fails or kills) AND it gets a hang-up. The rollback must still
    # run to the end — it used to die on its first message
    test "the connection dropped during the check (output gone, hung up): still rolled back to the end",
         ctx do
      healthy!(ctx, @old)
      # (round P1) the NEW release's check hangs up; the old one's, after the
      # rollback, answers as its file says — the stand-in failed both before,
      # and passed only through the trap's bare `return` (switch.sh)
      rel = ~s[$(basename "$(cat "$FAKE_APP/current")")]

      env =
        switch_env(
          ctx,
          ~s(if [ "#{rel}" = "#{@new}" ]; then kill -HUP $PPID; sleep 1; false; else [ -e "$FAKE_APP/healthy_#{rel}" ]; fi)
        )

      new = slash(Path.join([ctx.app, "releases", @new]))
      # (its output a pipe whose reader is already gone)
      System.cmd("bash", ["-c", ~s(bash deploy/switch.sh "#{new}" | true)], env: env)
      assert live(ctx) == @old
      assert List.last(log(ctx)) == "start #{@old}"
      assert File.read!(db(ctx)) == "accounts v1\n"
      # what it said is kept in the deploy log
      assert File.read!(Path.join(ctx.root, "deploy.log")) =~ "switched back"
    end

    # …the same on LINUX, as on the server: there a dead output KILLS the
    # writer (here it only errors — this machine can't show the bug).
    # Through WSL where it exists; proven failing on the switch.sh before
    # this fix (left live on the new release, its database changed).
    # (Linux: its own bash; Windows: through WSL; neither: SKIPPED, shown as
    # such — never a silent pass)
    @linux (case :os.type() do
              {:unix, _} -> :native
              _ -> if System.find_executable("wsl.exe"), do: :wsl, else: nil
            end)
    @tag :wsl
    if @linux == nil, do: @tag(skip: "no Linux to run it on (install WSL)")

    test "on Linux: the connection dropped during the check — rolled back to the end" do
      {cmd, proj} =
        case @linux do
          :native -> {"bash", File.cwd!()}
          :wsl -> {"wsl.exe", wsl_path(File.cwd!())}
        end

      args = [proj <> "/test/deploy/dropped_connection.sh", proj, proj <> "/deploy/switch.sh"]
      args = if @linux == :wsl, do: ["bash" | args], else: args
      {out, _} = System.cmd(cmd, args, stderr_to_stdout: true)

      out = String.replace(out, "\r", "")
      assert out =~ "live: #{@old}", out

      assert out =~
               "log: migrate stop,stop,migrate #{@new},start #{@new},stop,migrate stop,restore,start #{@old},",
             out

      assert out =~ "db: accounts v1|\n", out
    end

    # (round P6 — CERT POS01-C, CWE-59) the app's folder is the app's to
    # write, and the Update button lets the app start a rollback: a link it
    # planted never makes root read or write through it — run on Linux as a
    # plain user, and as root where the test can be (WSL's root; sudo -n):
    # then the files there read and written AS THE APP'S USER ("nobody")
    @tag :wsl
    if @linux == nil, do: @tag(skip: "no Linux to run it on (install WSL)")

    test "on Linux: db_copy.sh never reads or writes through a link the app planted" do
      proj = if @linux == :wsl, do: wsl_path(File.cwd!()), else: File.cwd!()
      script = proj <> "/test/deploy/dbcopy_link_cases.sh"

      runs =
        case @linux do
          :wsl ->
            [
              {"wsl.exe", ["bash", script, proj]},
              {"wsl.exe", ["-u", "root", "env", "ROOT=1", "bash", script, proj]}
            ]

          :native ->
            plain = [{"bash", [script, proj]}]

            case System.cmd("sudo", ["-n", "true"], stderr_to_stdout: true) do
              {_, 0} -> plain ++ [{"sudo", ["-n", "env", "ROOT=1", "bash", script, proj]}]
              _ -> plain
            end
        end

      for {cmd, args} <- runs do
        {out, _} = System.cmd(cmd, args, stderr_to_stdout: true)
        out = String.replace(out, "\r", "")
        root? = "ROOT=1" in args

        assert out =~
                 ~r/case snapshot_link: exit 1 \| copy=none \| db_copy: .*hoodride\.db isn't a plain file — nothing copied\n/,
               out

        assert out =~
                 ~r/case restore_link: exit 0 \| target=root file before \| db=good plain=yes \| database put back/,
               out

        if root?, do: assert(out =~ "case restore_owner: exit 0 | nobody 640 | good\n", out)
        # (round P7) a pipe there: refused at once (fifo(7) — never waited on)
        assert out =~
                 ~r/case snapshot_fifo: exit 1 \| db_copy: R\/db\/hoodride\.db-wal isn't a plain file/,
               out

        # (round P7) the permission bits alone — never setgid onto root's copy
        assert out =~ "case special_bits: exit 0 | copy=750 db=750\n", out

        # (round P7) unreadable by the app's user: refused, nothing half-made
        # left (as root: read AS THE APP — root itself could read it)
        assert out =~
                 "case snapshot_unreadable: exit 1 | left=no | db_copy: couldn't copy hoodride.db-wal\n",
               out

        assert out =~
                 ~r/case snapshot_dangling: exit 1 \| db_copy: R\/db\/hoodride\.db isn't a plain file/,
               out

        assert out =~ "case restore_mode: exit 0 | 604 | good\n", out

        # (round P8 — the swaps after the checks, made exact by stand-ins) a
        # pipe there once its size was taken: never waited on, never a
        # finished copy of it; a link at the staging name once removed:
        # never written through
        assert out =~
                 ~r/case swap_fifo: exit 1 \| complete=no \| db_copy: R\/db\/hoodride\.db-wal isn't a plain file/,
               out

        assert out =~
                 "case swap_link: exit 1 | target=root file before | db=changed | db_copy: couldn't copy hoodride.db back",
               out

        # (round P9) grown after its size was taken: read only to that size —
        # the copy differs, refused; never the 5 MB more
        assert out =~
                 "case swap_grow: exit 1 | complete=no | db_copy: the copy of hoodride.db-wal differs from it\n",
               out

        # (round P9) a copy killed part way: marked unsettled from the start
        unless root?,
          do: assert(out =~ "case killed_copy: exit 137 | complete=no unsettled=yes\n", out)
      end
    end

    # (round P7 — CERT POS01-C) in snapshot and restore, nothing in the app's
    # folder is ever acted on by root itself: every command naming a file
    # there goes through the app's user (as_app / read_app / write_app) —
    # root only looks (tests, stat). A race can't be tested; this can
    test "db_copy.sh: root never acts on a file in the app's folder itself" do
      src = File.read!(@script)

      body =
        src
        |> String.split("\nsnapshot() {", parts: 2)
        |> List.last()
        |> String.split("\n# the copies there are")
        |> hd()

      # (round P8) the copy reads at most the size checked before it
      assert body =~ ~s(read_app "$DIR/$f" "${size[$f]:-0}" > "$to/$f")
      assert src =~ "iflag=nonblock,count_bytes,fullblock count=\"$2\""

      # (round P8: every line naming the app's folder, quoted or not — the
      # app's user's own calls, messages and look-ups taken out first; then
      # no command left on it at all)
      lines = for l <- String.split(body, "\n"), String.contains?(l, "$DIR/"), do: l
      assert length(lines) >= 10

      for l <- lines do
        stripped =
          l
          |> then(&Regex.replace(~r/\b(as_app|read_app|write_app)\b.*?(\|\||&&|\||;|$)/, &1, " "))
          |> then(&Regex.replace(~r/fail "[^"]*"/, &1, " "))
          |> then(&Regex.replace(~r/\$\((perms|stat)[^)]*\)/, &1, " "))

        refute stripped =~
                 ~r/(^|[\s;|&('"])(cp|mv|rm|chmod|chown|cat|cmp|ln|dd|touch|tee|install|truncate)\s.*\$DIR\//,
               "root acts on the app's folder: " <> l
      end
    end

    # (round P9 — the standard spool layout: root removes entries in the
    # app's own folder under root's /var/lib; rm -rf never follows a link)
    # every removal of the Update request — the unit's, update.sh's,
    # setup.sh's — RUN as root against what the app's user can plant: a
    # folder tree it locked, a link to a root file, a plain file. Root only
    # (WSL's root; sudo -n): skipped, and said, where there's none
    @tag :wsl
    if @linux == nil, do: @tag(skip: "no Linux to run it on (install WSL)")

    test "on Linux as root: the Update request always removed, never through a link" do
      proj = if @linux == :wsl, do: wsl_path(File.cwd!()), else: File.cwd!()
      script = proj <> "/test/deploy/request_cases.sh"

      {cmd, args} =
        case @linux do
          :wsl ->
            {"wsl.exe", ["-u", "root", "bash", script, proj]}

          :native ->
            case System.cmd("sudo", ["-n", "true"], stderr_to_stdout: true) do
              {_, 0} -> {"sudo", ["-n", "bash", script, proj]}
              _ -> {"bash", [script, proj]}
            end
        end

      {out, _} = System.cmd(cmd, args, stderr_to_stdout: true)
      out = String.replace(out, "\r", "")

      if out =~ "not root — not run" do
        IO.puts("request_cases: no root here — not run")
      else
        refute out =~ "NOT PLANTED", out

        # (round P14: the boot-time tmpfiles.d line too, where systemd-tmpfiles is)
        lines =
          if out =~ "case tmp: no systemd-tmpfiles",
            do: ~w(unit upd setup),
            else: ~w(unit upd setup tmp)

        refute out =~ "case tmp_line: missing", out

        for line <- lines, kind <- ~w(locked link plain fifo socket deep inner) do
          assert out =~ "case #{line}_#{kind}: gone target=root file before\n", out
        end
      end
    end

    # (round B7) the release phase's helper, deploy/migrate.sh, RUN on Linux
    # for every branch — never only its text read: only with the app
    # stopped ("inactive"/"failed" — never "activating": systemctl(1)); only
    # a release of ours, never a path from elsewhere or climbing out; the
    # newest when none named; said, never silent, when there's none; the
    # app's settings read (quoted values too), no web server, a cookie of
    # its own; the temporary copy beside the database (SQLITE_TMPDIR)
    @tag :wsl
    if @linux == nil, do: @tag(skip: "no Linux to run it on (install WSL)")

    test "on Linux: hoodride-migrate — every branch run" do
      {cmd, proj} =
        case @linux do
          :native -> {"bash", File.cwd!()}
          :wsl -> {"wsl.exe", wsl_path(File.cwd!())}
        end

      args = [proj <> "/test/deploy/migrate_cases.sh", proj]
      args = if @linux == :wsl, do: ["bash" | args], else: args
      {out, 0} = System.cmd(cmd, args, stderr_to_stdout: true)
      out = String.replace(out, "\r", "")

      cases =
        for line <- String.split(out, "\n", trim: true),
            [_, name, rest] <- [Regex.run(~r/^case (\w+): (.*)$/, line)],
            into: %{},
            do: {name, rest}

      assert cases["none_built"] =~ ~r/^exit 1 \| no release in .*releases — run deploy/, out

      # (each its own state said — round B8)
      assert cases["running"] =~ ~r/^exit 1 \| the app is active — stop it first/, out
      assert cases["restarting"] =~ ~r/^exit 1 \| the app is activating — stop it first/, out

      ran =
        "eval Hoodride.Release.migrate() in=state tmp=state db=hoodride.db key=[abc def] cookie=64 server=unset"

      assert cases["failed_state"] =~ "exit 0 |", out
      assert cases["newest"] =~ "exit 0 |", out
      assert cases["newest"] =~ "ran 20261219-100000 " <> ran, out
      # (round E14) a FOLDER.part beside it, newer by name: never taken
      refute cases["newest"] =~ ".part", out
      assert cases["named"] =~ "ran 20261101-100000 " <> ran, out

      for name <- ~w(outside climbing_out sibling link_out) do
        assert cases[name] =~ ~r/^exit 1 \| not a release of ours: /, out
        refute cases[name] =~ "ran ", out
      end

      assert cases["no_program"] =~ ~r/^exit 1 \| no release at /, out

      # (round B8: a fresh install's first deploy — no data folder yet)
      assert cases["fresh_install"] =~ "exit 0 |", out
      assert cases["fresh_install"] =~ "ran 20261219-100000 " <> ran, out

      # (round B8 — systemd-run: a unit of its own, run as the app is: every
      # setting of deploy/hoodride.service's but where it starts, restarts,
      # its own folders and the paths a test moves — the two never drift)
      # (B1: AssertPathExists — the app's start refused on a put-back cut
      # off; the changes run only in a switch, after its copy, which refuses
      # the same mark first)
      [_, args] = Regex.run(~r/^args: (.*)$/m, out)
      args = args |> String.split("|", trim: true)
      assert "--unit=hoodride-migrate" in args
      assert "Type=exec" in args and "UnsetEnvironment=PHX_SERVER" in args

      service =
        for line <- String.split(File.read!("deploy/hoodride.service"), "\n"),
            line =~ ~r/^[A-Z][A-Za-z]+=/,
            [k | _] = String.split(line, "=", parts: 2),
            k not in ~w(Description After Wants WantedBy ExecStart TimeoutStopSec Restart RestartSec
                       RuntimeDirectory RuntimeDirectoryMode Environment EnvironmentFile WorkingDirectory
                       AssertPathExists),
            do: line

      assert length(service) > 25
      for line <- service, do: assert(line in args, "not as the app runs: #{line}")
      refute Enum.any?(args, &(&1 =~ "RELEASE_COOKIE")), "the cookie never on a command line"

      # (round B9) the database and settings the app's service names — by
      # default (the test moves them), never another file
      sh = File.read!("deploy/migrate.sh")
      svc = File.read!("deploy/hoodride.service")
      [_, db_path] = Regex.run(~r/^Environment=DATABASE_PATH=(\S+)$/m, svc)
      [_, env_file] = Regex.run(~r/^EnvironmentFile=(\S+)$/m, svc)

      assert Path.dirname(db_path) == "/var/lib/hoodride" and
               Path.basename(db_path) == "hoodride.db"

      assert sh =~ ~s|STATE_DIR="${HOODRIDE_STATE_DIR:-#{Path.dirname(db_path)}}"|
      assert sh =~ ~s|"Environment=DATABASE_PATH=$STATE_DIR/#{Path.basename(db_path)}"|
      assert sh =~ ~s|ENV_FILE="${HOODRIDE_ENV_FILE:-#{env_file}}"|

      # (the rollback's stop: the unit stopped — still running after: said)
      assert cases["stop"] =~ "exit 0 |", out
      # (round B10: both units — the changes and the check after them)
      assert out =~ "stops: stopped hoodride-migrate hoodride-migrate-check,", out

      assert cases["stop_check_stuck"] =~
               ~r/^exit 1 \| the database changes are still deactivating/,
             out

      assert cases["stop_stuck"] =~ ~r/^exit 1 \| the database changes are still deactivating/,
             out

      # (round B9 — fail-safe: systemctl failing is never "stopped"; a run
      # stopped from outside, some left: a failure; short of disk: said,
      # nothing run)
      assert cases["stop_unknown"] =~
               ~r/^exit 1 \| couldn't tell whether the database changes stopped/,
             out

      assert cases["stopped_outside"] =~ ~r/^exit 1 \|.*some of the database changes didn't run/,
             out

      assert cases["low_disk"] =~ ~r/^exit 1 \| not enough free disk for the database changes/,
             out

      refute cases["low_disk"] =~ "ran ", out

      # (round B10: room enough — run; nothing to change — no disk asked
      # for, nothing run: never 3× free on every deploy)
      assert cases["enough_disk"] =~ "exit 0 |", out
      assert cases["enough_disk"] =~ "ran 20261219-100000 ", out
      assert cases["nothing_to_do"] =~ ~r/^exit 0 \| no database changes to run/, out
      # (round B11 — fail-safe: a check that said nothing is no answer)
      assert cases["check_silent"] =~ ~r/^exit 1 \| couldn't check the database changes/, out
      refute cases["check_silent"] =~ "ran ", out

      # (round B12 — fail-safe: a crash or "MIGRATED" with a failure is no
      # answer, its error shown; a silent check AFTER the changes is never
      # "done"; a log line beside MIGRATED is still a clear answer)
      assert cases["check_crash"] =~
               ~r/^exit 1 \| .*database locked.*couldn't check the database changes/,
             out

      refute cases["check_crash"] =~ "ran ", out

      assert cases["check_said_but_failed"] =~ ~r/^exit 1 \|.*couldn't check the database changes/,
             out

      refute cases["check_said_but_failed"] =~ "ran ", out
      assert cases["post_silent"] =~ ~r/^exit 1 \|.*some of the database changes didn't run/, out
      assert cases["check_noisy"] =~ ~r/^exit 0 \|.*no database changes to run/, out
      refute cases["nothing_to_do"] =~ "ran ", out

      # (round B10: each unit its own runtime folder — systemd removes it
      # when its unit stops; the check runs as the app would too)
      [_, check_args] = Regex.run(~r/^check_args: (.*)$/m, out)
      check_args = String.split(check_args, "|", trim: true)
      assert "--unit=hoodride-migrate-check" in check_args

      # (round B11: both units wait, show what they say, and go when done —
      # without --wait the check would always "pass")
      for a <- [args, check_args] do
        assert "--wait" in a and "--pipe" in a and "--collect" in a
      end

      assert "RuntimeDirectory=hoodride-migrate" in args
      assert "Environment=RELEASE_TMP=/run/hoodride-migrate" in args
      assert "RuntimeDirectory=hoodride-migrate-check" in check_args
      assert "Environment=RELEASE_TMP=/run/hoodride-migrate-check" in check_args
      refute "RuntimeDirectory=hoodride-migrate" in check_args

      for line <- service,
          do: assert(line in check_args, "the check not as the app runs: #{line}")
    end

    # (round B12) setup.sh's tunnel restart (deploy/tunnel_restart.sh) RUN on
    # Linux, every branch: not running — left alone; started before its
    # settings changed — restarted; at or after — left alone; a start time
    # it can't read — restarted (fail-safe); a restart that fails — said, a
    # failure
    @tag :wsl
    if @linux == nil, do: @tag(skip: "no Linux to run it on (install WSL)")

    test "on Linux: the tunnel restart — every branch run" do
      {cmd, proj} =
        case @linux do
          :native -> {"bash", File.cwd!()}
          :wsl -> {"wsl.exe", wsl_path(File.cwd!())}
        end

      args = [proj <> "/test/deploy/tunnel_cases.sh", proj]
      args = if @linux == :wsl, do: ["bash" | args], else: args
      {out, 0} = System.cmd(cmd, args, stderr_to_stdout: true)
      out = String.replace(out, "\r", "")

      cases =
        for line <- String.split(out, "\n", trim: true),
            [_, name, rest] <- [Regex.run(~r/^case (\w+): (.*)$/, line)],
            into: %{},
            do: {name, rest}

      for name <- ~w(not_running same_second newer) do
        assert cases[name] =~ ~r/^exit 0 \|  \| $/, "#{name}: #{out}"
      end

      assert cases["older"] =~ ~r/^exit 0 \|.*its settings changed.*unreachable.*\| restarted,$/,
             out

      for name <- ~w(unreadable empty) do
        assert cases[name] =~ ~r/^exit 0 \|.*its start time unreadable.*\| restarted,$/,
               "#{name}: #{out}"
      end

      assert cases["restart_fails"] =~ ~r/^exit 1 \|.*couldn't restart the tunnel.*\| restarted,$/,
             out

      # (round B13 — fail-safe, loud: systemctl failing is never "not
      # running"; enabled but not running — said; and only the exact
      # questions a real systemctl answers were asked)
      assert cases["bus_down"] =~ ~r/^exit 1 \|.*couldn't tell whether the tunnel is running/, out

      assert cases["enabled_not_running"] =~
               ~r/^exit 0 \|.*the tunnel isn't running.*systemctl status cloudflared/,
             out

      refute out =~ "unexpected: systemctl", out

      # (round B14: nothing restarted in either — the log column empty;
      # starting after a crash: quiet; reloading counts as running)
      assert cases["bus_down"] =~ ~r/\| $/, out
      assert cases["enabled_not_running"] =~ ~r/\| $/, out
      assert cases["starting"] =~ ~r/^exit 0 \|  \| $/, out
      # (next batch: caught stopping — said as that, not "isn't running")
      assert cases["stopping"] =~
               ~r/^exit 0 \| {4}the tunnel is stopping — see: systemctl status cloudflared \| $/,
             out

      assert cases["reloading_older"] =~ ~r/^exit 0 \|.*its settings changed.*\| restarted,$/, out

      # (next batch) --changed — setup.sh changed the unit this run:
      # restarted if running, whatever the times; not running: left alone
      for name <- ~w(changed_same_second changed_newer) do
        assert cases[name] =~ ~r/^exit 0 \|.*its settings changed.*\| restarted,$/,
               "#{name}: #{out}"
      end

      assert cases["changed_not_running"] =~ ~r/^exit 0 \|  \| $/, out
      assert cases["changed_starting"] =~ ~r/^exit 0 \|  \| $/, out

      assert cases["changed_bus_down"] =~
               ~r/^exit 1 \|.*couldn't tell whether the tunnel is running.*\| $/,
             out

      # (next batch) --check — deploy.sh asking: never restarted; a stop only
      # when a restart is due; unreadable: said, not a stop
      assert cases["check_older"] =~
               ~r/^exit 1 \| {4}the running tunnel started before its settings changed — not restarted yet \| $/,
             out

      for name <- ~w(check_same_second check_newer check_not_running) do
        assert cases[name] =~ ~r/^exit 0 \|  \| $/, "#{name}: #{out}"
      end

      assert cases["check_unreadable"] =~
               ~r/^exit 0 \|.*couldn't read when the tunnel started.*\| $/,
             out

      assert cases["check_bus_down"] =~
               ~r/^exit 1 \|.*couldn't tell whether the tunnel is running.*\| $/,
             out

      assert cases["bad_mode"] =~ ~r/^exit 2 \|.*usage.*\| $/, out
      # (review round N2) the unit dated later than now: said, not a stop
      assert cases["check_future"] =~ ~r/^exit 0 \|.*dated later than now.*\| $/, out
      # (cleanup batch) setup.sh's rerun: said, never restarted (every run
      # would be); changed this run: restarted
      assert cases["future"] =~
               ~r/^exit 0 \|.*dated later than now.*check the server's clock.*\| $/,
             out

      assert cases["changed_future"] =~ ~r/^exit 0 \|.*its settings changed.*\| restarted,$/, out
    end

    # (next batch) deploy.sh's check of the settings systemd RUNS
    # (deploy/units_check.sh) RUN on Linux, every branch: the app's unit as
    # this version's; both units read by systemd (NeedDaemonReload "no" —
    # anything else, a failure included, a stop); the running tunnel
    # started after its settings changed. Each stop says to run setup.sh
    @tag :wsl
    if @linux == nil, do: @tag(skip: "no Linux to run it on (install WSL)")

    test "on Linux: the units check before a deploy — every branch run" do
      cases = linux_cases("units_cases.sh")
      assert cases["all_current"] =~ ~r/^exit 0 \| $/, inspect(cases)

      for {name, says} <- [
            {"hoodride_unread", "systemd hasn't read hoodride's settings"},
            {"cloudflared_unread", "systemd hasn't read cloudflared's settings"},
            {"cloudflared_unanswered", "systemd hasn't read cloudflared's settings"},
            {"systemctl_fails", "systemd hasn't read hoodride's settings"},
            {"tunnel_older", "the tunnel isn't confirmed running with these settings"},
            {"app_unit_differs", "the app's service settings aren't this version's"},
            {"app_unit_missing", "the app's service settings aren't this version's"},
            {"tunnel_unit_missing", "the tunnel isn't confirmed running with these settings"}
          ] do
        assert cases[name] =~
                 ~r/^exit 1 \|.*deploy: #{Regex.escape(says)}.*run first:\|  sudo bash .*\/deploy\/setup\.sh$/,
               "#{name}: #{inspect(cases)}"
      end

      refute inspect(cases) =~ "unexpected: systemctl"
    end

    # (next batch) deploy.sh's lock RUN on Linux: its own lines; a deploy
    # already running — the second stops, saying so; none, or the first
    # ended — it goes on
    @tag :wsl
    if @linux == nil, do: @tag(skip: "no Linux to run it on (install WSL)")

    test "on Linux: one deploy at a time — the lock" do
      cases = linux_cases("lock_cases.sh")
      assert cases["free"] =~ ~r/^exit 0 \| went-on$/, inspect(cases)

      assert cases["held"] =~
               ~r/^exit 1 \| deploy: another deploy is running — wait for it to finish$/,
             inspect(cases)

      assert cases["released"] =~ ~r/^exit 0 \| went-on$/, inspect(cases)
    end

    # (cleanup batch — BashFAQ/028) deploy.sh run any way: ./deploy.sh from
    # inside deploy/, deploy/deploy.sh from the project, its full path —
    # each lands in the project and finds every helper it calls
    @tag :wsl
    if @linux == nil, do: @tag(skip: "no Linux to run it on (install WSL)")

    test "on Linux: deploy.sh finds its helpers however it's started" do
      cases = linux_cases("path_cases.sh")

      assert cases["lines"] =~ ~r/folder=yes to_project=yes helpers=\S.* dirname0=0$/,
             inspect(cases)

      assert cases["lines"] =~ "units_check.sh", inspect(cases)

      # (round C1) the folder worked out BEFORE the first cd — the test's
      # own copy runs the lines in its order; and every helper called
      # through it, never another spelling of the script's folder
      d = File.read!("deploy/deploy.sh")
      {here_at, _} = :binary.match(d, "\nHERE=")
      {cd_at, _} = Regex.run(~r/\ncd /, d, return: :index) |> hd()
      assert here_at < cd_at

      # (round C2: any spelling — a call is any line, not a comment, an echo
      # or a sudo, naming a helper .sh; at least the three it has)
      # (round C3: only comments, echoes, sudo and the `. env.sh` source line
      # left out — an `if`/`!`/`bash` before a call is looked past, never
      # skipping it; a `case` branch's `*)` too — wizard part 1)
      calls =
        for line <- String.split(d, "\n"),
            t = String.trim_leading(line),
            t = Regex.replace(~r/^(if |! |bash |then |&& |\*\) |\{ )+/, t, ""),
            t =~ ~r/\/[a-z_]+\.sh"?(\s|;|$)/,
            not String.starts_with?(t, ["#", "echo", "sudo", ". "]),
            not (t =~ ~r/^cmp /),
            # (round E12) a file only checked for, never run: `[ -r FILE ]`
            not (t =~ ~r/^\[ -r "[^"]+" \] \|\|$/),
            do: t

      assert length(calls) >= 3, inspect(calls)
      for t <- calls, do: assert(t =~ ~r/^"\$HERE\//, t)

      # (round D6: the guard read out of deploy.sh, and bash running it)
      assert cases["dash"] == "exit 0 | guard=yes bash=yes", inspect(cases)

      for name <- ["inside", "project", "full", "cdpath"] do
        assert cases[name] == "exit 0 | at proj", "#{name}: #{inspect(cases)}"
      end
    end

    # (cleanup batch — BashFAQ/028, bug-bash on CDPATH) every deploy script
    # finds its own folder one way: absolute, CDPATH cleared, cd's own output
    # dropped — never a relative "$(dirname "$0")/x.sh", which a cd before
    # it, or CDPATH, sends elsewhere
    test "every deploy script finds its own folder the one safe way" do
      safe = ~s|HERE="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null && pwd)"|

      # (a script's own place: $0 or BASH_SOURCE — never a data folder's)
      own = ~r/\$0\b|\$\{0[%#]|BASH_SOURCE/

      looked =
        for f <- Path.wildcard("deploy/*.sh"),
            line <- String.split(File.read!(f), "\n"),
            line =~ own,
            line =~ ~r/dirname|\bcd\b|\$\{0[%#]/,
            not (String.trim_leading(line) =~ ~r/^#/),
            do: {f, String.trim(line)}

      assert length(looked) >= 7, inspect(looked)
      for {f, line} <- looked, do: assert(line == safe, "#{f}: #{line}")

      # (round D1 — run with sh, dash has no BASH_SOURCE: each such script
      # hands itself to bash first, before its HERE line)
      guard = ~s|[ -n "${BASH_VERSION:-}" ] \|\| exec bash "$0" "$@"|

      # (round D2: the FIRST line that runs — before `set -o pipefail`, which
      # an old dash refuses)
      for f <- looked |> Enum.map(&elem(&1, 0)) |> Enum.uniq() do
        first =
          f
          |> File.read!()
          |> String.split("\n")
          |> Enum.drop(1)
          |> Enum.find(&(String.trim(&1) != "" and not String.starts_with?(String.trim(&1), "#")))

        assert first == guard, "#{f}: #{first}"
      end
    end

    # a test/deploy/*.sh case runner, run on Linux: %{case name => the rest}
    defp linux_cases(script) do
      {cmd, proj} =
        case @linux do
          :native -> {"bash", File.cwd!()}
          :wsl -> {"wsl.exe", wsl_path(File.cwd!())}
        end

      args = [proj <> "/test/deploy/" <> script, proj]
      args = if @linux == :wsl, do: ["bash" | args], else: args
      {out, 0} = System.cmd(cmd, args, stderr_to_stdout: true)

      for line <- String.split(String.replace(out, "\r", ""), "\n", trim: true),
          [_, name, rest] <- [Regex.run(~r/^case (\w+): (.*)$/, line)],
          into: %{},
          do: {name, rest}
    end

    # a deploy log it can't write (another user's file, a read-only disk):
    # the rollback still puts the database back and starts the old release
    test "a deploy log it can't write never blocks the rollback", ctx do
      healthy!(ctx, @old)
      # (the log's path is a folder: it can't be written)
      bad_log = Path.join(ctx.root, "log_is_a_folder")
      File.mkdir_p!(bad_log)

      env =
        switch_env(ctx, ~S{[ -e "$FAKE_APP/healthy_$(basename "$(cat "$FAKE_APP/current")")" ]})
        |> List.keystore("HOODRIDE_DEPLOY_LOG", 0, {"HOODRIDE_DEPLOY_LOG", slash(bad_log)})

      new = slash(Path.join([ctx.app, "releases", @new]))

      assert {out, 1} =
               System.cmd("bash", ["deploy/switch.sh", new], env: env, stderr_to_stdout: true)

      assert out =~ "switched back", out
      assert live(ctx) == @old
      assert File.read!(db(ctx)) == "accounts v1\n"
      # (the 80-item check, B9 — reproduced: the failed open's own error
      # printed — bash applies redirections left to right, so the
      # 2>/dev/null came after it) never said
      refute out =~ "log_is_a_folder", out
    end

    # the app couldn't be stopped for the rollback: nothing put back —
    # renaming files under a running app's open database corrupts it
    # (round P9) a settle that fails after the new release answered: it's
    # live all the same, and said so — its copy only kept out of rotation
    test "live even when its copy can't be settled", ctx do
      healthy!(ctx, @new)
      bad = Path.join(ctx.root, "dbcopy_settle_fails.sh")

      File.write!(
        bad,
        ~s(#!/bin/bash\n[ "$1" = settle ] && exit 1\nexec bash "#{slash(File.cwd!())}/deploy/db_copy.sh" "$@"\n)
      )

      File.chmod!(bad, 0o755)
      assert {out, 0} = switch(%{ctx | dbcopy: bad}, steps: true)
      assert out =~ "::result live", out
      assert live(ctx) == @new
      assert File.exists?(Path.join([ctx.copies, @new, "unsettled"]))
    end

    # (the 80-item check, A27 — reproduced: "current" pointed at the old
    # release by hand while the new one started — the runbook's step 4 beside
    # an update — and the switch said "live: NEW" while OLD ran) the release
    # in place checked once it answers: another, said so — not live, nothing
    # touched (no rollback under the admin's hands), its copy kept unsettled
    test "the release in place changed while it started: not live, said so, nothing touched",
         ctx do
      old = slash(Path.join([ctx.app, "releases", @old]))
      relinked = ~s(printf '%s' "#{old}" > "$FAKE_APP/current"; true)
      # (its own exit code: deploy.sh keeps the folder the app runs from)
      assert {out, 4} = switch(ctx, healthy: relinked, steps: true)
      assert out =~ "::result changed_meanwhile", out
      assert out =~ "the release in place was changed meanwhile: #{old} — not", out
      # (facts — review of 2026.12.7: a release may have none)
      assert out =~ "its database changes, if it has any, were run before it started", out
      refute out =~ "live:", out
      assert live(ctx) == @old
      assert log(ctx) == ["migrate stop", "stop", "migrate #{@new}", "start #{@new}"]
      assert File.exists?(Path.join([ctx.copies, @new, "unsettled"]))
    end

    # (review of 2026.12.6 — reproduced: "the running version starts again"
    # said, its start then refused) the copy refused AND the start: said
    test "the copy can't be made and the app doesn't start again: said so", ctx do
      File.write!(ctx.copies, "in the way")
      File.write!(Path.join(ctx.app, "start_fails_" <> @old), "")
      assert {out, 1} = switch(ctx, steps: true)
      assert out =~ "::result unchanged", out
      assert out =~ "nothing switched; starting the app again"
      assert out =~ "the app didn't start — see: journalctl -u hoodride -n 50", out
      refute out =~ "starts again"
    end

    # (test-gap review, 2026-12-29) …removed altogether: the same
    test "the release in place removed while it started: not live, said so, the copy kept", ctx do
      assert {out, 4} =
               switch(ctx, healthy: ~s(rm -f "$FAKE_APP/current"; true), steps: true)

      assert out =~ "::result changed_meanwhile", out
      assert out =~ "the release in place was changed meanwhile: none — not", out
      refute out =~ "live:", out
      refute "settle" in log(ctx)
      assert File.exists?(Path.join([ctx.copies, @new, "unsettled"]))
    end

    test "the app can't be stopped for the rollback: the database NOT touched under it", ctx do
      healthy!(ctx, @old)
      stops_fail = ~s(touch "$FAKE_APP/stop_fails"; false)
      assert {out, 1} = switch(ctx, healthy: stops_fail)
      assert out =~ "couldn't stop the app", out
      # (round P6 — facts: switched to the new one, so it's in place)
      assert out =~ "(the new release is in place)", out
      assert File.read!(db(ctx)) =~ "changed by the new version"
      refute "start #{@old}" in log(ctx)
      # (round P9) never put back: its copy kept out of rotation
      assert File.exists?(Path.join([ctx.copies, @new, "unsettled"]))
    end

    # (round P6) its database changes failed, the app then not stopped: the
    # release before is still the one in place — never "the new release"
    test "the changes failed and the app can't be stopped: the release before said in place",
         ctx do
      File.write!(Path.join(ctx.app, "migrate_fails"), "")
      File.write!(Path.join(ctx.app, "second_stop_fails"), "")
      assert {out, 1} = switch(ctx)
      assert out =~ "couldn't stop the app", out
      assert out =~ "(the release before is still in place)", out
      refute out =~ "the new release is in place", out
    end

    # (round P7) an update killed part way leaves its database changes
    # running (a unit of their own): stopped and waited for before anything —
    # and if they can't be, nothing at all is done (the app as it was)
    test "changes left running from before that can't be stopped: nothing touched, nothing switched",
         ctx do
      File.write!(Path.join(ctx.app, "first_migrate_stop_fails"), "")
      assert {out, 1} = switch(ctx)

      assert out =~ "couldn't stop database changes left running from before — nothing switched",
             out

      assert log(ctx) == ["migrate stop"]
      assert live(ctx) == @old
      assert File.read!(db(ctx)) == "accounts v1\n"
      refute File.exists?(Path.join(ctx.copies, "complete"))
    end

    test "cut off during the copy: the running release starts again, nothing switched", ctx do
      stop_then_die = Path.join(ctx.root, "dbcopy_dies.sh")
      File.write!(stop_then_die, "#!/bin/bash\nkill -TERM $PPID\nsleep 1\nexit 1\n")
      File.chmod!(stop_then_die, 0o755)
      env_ctx = %{ctx | dbcopy: stop_then_die}
      assert {_, code} = switch(env_ctx)
      assert code != 0
      assert live(ctx) == @old
      assert log(ctx) == ["migrate stop", "stop", "start #{@old}"]
      assert File.read!(db(ctx)) == "accounts v1\n"
    end
  end

  describe "deploy.sh" do
    test "switches through switch.sh — stopping there if it isn't live — then checks and prunes" do
      d = File.read!("deploy/deploy.sh")
      # (wizard part 1) after the release is downloaded or built
      [_, after_build] = String.split(d, ~s(mv -T "$NEW.part" "$NEW"\nfi), parts: 2)

      # (round B10: the older copies pruned to 2 FIRST — a retry after a
      # failed deploy on a full disk never piles one more copy on)
      assert after_build =~
               ~r/\A[^\n]*\n\n(#[^\n]*\n)*sudo \/usr\/local\/sbin\/hoodride-db-copy prune 2\n\n(#[^\n]*\n)*switched=0\n/

      # (its exit kept — 4, "changed meanwhile", is no failed release: the
      # folder kept — and nothing else between the prune and the switch but
      # the "is the app running from it" helper; each way run for real:
      # test/deploy/setup_cases.sh, switch_*)
      assert after_build =~
               ~r/\n}\n"\$HERE\/switch\.sh" "\$NEW" \|\| switched=\$\?\nif \[ "\$switched" != 0 \]; then\n/

      [_, after_switch] = String.split(after_build, ~s(switch.sh" "$NEW"), parts: 2)
      assert after_switch =~ "cloudflare_check.sh"
      assert after_switch =~ "sudo /usr/local/sbin/hoodride-db-copy prune 3"
      # (its systemctl only asks whether a unit is on — the copies timer,
      # round 11; the Update button's path unit, wizard part 2)
      refute d =~ ~r/systemctl (start|stop|restart|reload|kill)|hoodride\.service/,
             "deploy.sh itself never stops or starts the app (switch.sh does)"

      # (round P1: and whether an update runs — none while one does)
      # (round P3: its calls counted — a message may name systemctl too)
      # (round P5: and the deploy lock's message asks too)
      # (round P6: and the path unit's own state — watching)
      # (test-gap review: and which process the app is — never to touch it)
      # (review of 2026.12.6: and whether database changes still run)
      assert [_, _, _, _, _, _, _] = Regex.scan(~r/systemctl (show|is-enabled)\b/, d)
      assert [_] = Regex.scan(~r/systemctl show -p MainPID --value hoodride\b/, d)
      assert [_, _] = Regex.scan(~r/systemctl is-enabled --quiet/, d)
      # (round P2: its state READ — a oneshot is never "active"; run by
      # test/deploy/update_cases.sh, deploy_refuses_*; round P5: and in the
      # deploy lock's message — test/deploy/update_cases.sh, deploy_lock_busy_*)
      assert [_, _] =
               Regex.scan(~r/systemctl show -p ActiveState --value hoodride-update\.service/, d)

      assert d =~ "set -euo pipefail"
    end
  end

  # The sequence reproduced by hand, automatic: the real migrations, a real
  # database file, the real copy script, the real start-up check
  describe "the whole sequence" do
    @new_version """
    defmodule Hoodride.DeployRollbackTest.NewVersionChange do
      use Ecto.Migration

      def change do
        alter table(:users) do
          add :car, :string
          remove :car_make
        end
      end
    end
    """

    defp start_db(ctx) do
      {:ok, pid} =
        Hoodride.Repo.start_link(
          name: nil,
          database: db(ctx),
          pool: DBConnection.ConnectionPool,
          pool_size: 1
        )

      Hoodride.Repo.put_dynamic_repo(pid)
      pid
    end

    defp stop_db(pid) do
      Hoodride.Repo.put_dynamic_repo(Hoodride.Repo)
      Supervisor.stop(pid)
    end

    defp migrate(pid, paths),
      do: Ecto.Migrator.run(Hoodride.Repo, paths, :up, all: true, dynamic_repo: pid, log: false)

    test "new version's change, it fails, the copy put back: the old version reads the database again",
         ctx do
      live = Application.app_dir(:hoodride, "priv/repo/migrations")
      # (forward slashes: the migration file search finds nothing through a
      # Windows backslash path)
      new_dir = slash(Path.join(ctx.root, "new_migrations"))
      File.mkdir_p!(new_dir)
      File.write!(Path.join(new_dir, "20990101000000_new_version_change.exs"), @new_version)

      # the old version, live: its database as it reads it
      pid = start_db(ctx)
      migrate(pid, [live])
      assert Hoodride.SchemaCheck.run() == :ignore
      stop_db(pid)

      # the deploy: copied (stopped), the new version starts and changes it…
      assert {_, 0} = sh(ctx, ["snapshot", @tag_b])
      pid = start_db(ctx)
      migrate(pid, [live, new_dir])
      # …and fails. Without the copy, the old version can't read this:
      assert {:error, {:database_unreadable, Hoodride.Accounts.User, msg}} =
               Hoodride.SchemaCheck.run()

      assert msg =~ "car_make"
      stop_db(pid)

      # put back: the old version reads it as before
      assert {_, 0} = sh(ctx, ["restore", @tag_b])
      pid = start_db(ctx)
      assert Hoodride.SchemaCheck.run() == :ignore
      stop_db(pid)
    end
  end
end
