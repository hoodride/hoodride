defmodule Hoodride.SudoRulesTest do
  @moduledoc """
  What your server account may do as root without a password (sudo review,
  2026-11-13). The deploy needed a few root steps, and the old rules gave
  away much more:

    * `bash ~/hoodride/deploy/db_copy.sh *` as root — a script in your OWN
      folder (every deploy replaces it): edit it, and it runs anything as
      root;
    * `curl` as cloudflared with any options — read the tunnel's key, write
      its files;
    * and the server itself had `NOPASSWD: ALL` (90-hood): any process of
      your account was root, no question asked.

  Now (deploy/sudo_rules.sh): exact service commands, plus three fixed
  helpers installed root-owned in /usr/local/sbin; everything else asks for
  the account's password. The catch-all is removed LAST, and only once a
  password is set — never a lock-out.
  """
  use ExUnit.Case, async: true

  @rules File.read!("deploy/sudo_rules.sh")
  @deploy_scripts ~w(deploy/deploy.sh deploy/switch.sh deploy/cloudflare_check.sh deploy/errors.sh deploy/setup.sh)

  defp sudoers(text) do
    [_, body] = Regex.run(~r/<<EOF\n(.*?)\nEOF/s, text)
    body
  end

  test "the rules: exact service commands and root-owned helpers — nothing open-ended" do
    rules = sudoers(@rules)

    for line <- String.split(rules, "\n", trim: true) do
      assert line =~ ~r/^\$ADMIN ALL=\((root|cloudflared)\) NOPASSWD: /, line
      commands = line |> String.split("NOPASSWD: ", parts: 2) |> List.last()

      for cmd <- String.split(commands, ", ") do
        assert cmd in [
                 "/usr/bin/systemctl restart hoodride",
                 "/usr/bin/systemctl stop hoodride",
                 "/usr/bin/systemctl start hoodride",
                 "/usr/local/sbin/hoodride-db-copy",
                 # (round B7: the release phase — deploy.sh's switch runs the
                 # new release's database changes; root-owned, a release
                 # under /opt/hoodride/releases only)
                 "/usr/local/sbin/hoodride-migrate",
                 "/usr/local/sbin/hoodride-host",
                 "/usr/local/sbin/hoodride-socket-get"
               ],
               "an open-ended rule: #{cmd}"
      end
    end

    # the tunnel check runs as cloudflared, the rest as root
    assert rules =~ "(cloudflared) NOPASSWD: /usr/local/sbin/hoodride-socket-get"
    refute rules =~ "(root) NOPASSWD: /usr/local/sbin/hoodride-socket-get"
  end

  test "the helpers are copies owned by root — never run from your own folder" do
    for {from, to} <- [
          {"db_copy.sh", "hoodride-db-copy"},
          {"socket_get.sh", "hoodride-socket-get"},
          {"host.sh", "hoodride-host"},
          {"admin_link.sh", "hoodride-admin-link"},
          {"admin_remove.sh", "hoodride-admin-remove"},
          {"migrate.sh", "hoodride-migrate"}
        ] do
      assert @rules =~ ~s(install -o root -g root -m 0755 "$HERE/#{from}" /usr/local/sbin/#{to}),
             "#{from} isn't installed root-owned"
    end

    # the rules file: checked before it's put in place, never half-written
    assert @rules =~
             ~r/visudo -cf "\$tmp".*\n.*install -o root -g root -m 0440 "\$tmp" \/etc\/sudoers\.d\/hoodride-deploy/
  end

  # (round B8) every root helper the deploy scripts call through sudo is
  # one the rules allow — a typo would only show on the server, as a
  # password prompt with the app already stopped
  test "every helper the deploy scripts call is one the rules allow" do
    rules = sudoers(@rules)

    # (round B9: every deploy script, any sudo flags — -n, -u user)
    called =
      for f <- Path.wildcard("deploy/*.sh"),
          [_, helper] <-
            Regex.scan(
              ~r{sudo(?: -[a-zA-Z]+(?: \w+)?)* (/usr/local/sbin/hoodride-[a-z-]+)},
              # (the scripts' code — a usage comment names helpers run by hand,
              # with a password: admin-link, admin-remove)
              f |> File.read!() |> String.replace(~r/^\s*#.*$/m, "")
            ),
          uniq: true,
          do: helper

    assert "/usr/local/sbin/hoodride-migrate" in called
    assert "/usr/local/sbin/hoodride-db-copy" in called
    for h <- called, do: assert(rules =~ h, "not in the rules: #{h}")
  end

  test "the password-free catch-all goes LAST, and only once there's a password" do
    [before, removal] = String.split(@rules, "# ---- last: the catch-all", parts: 2)
    # everything else first
    assert before =~ "/etc/sudoers.d/hoodride-deploy"
    assert before =~ "usermod -aG systemd-journal"
    # a locked or empty password: kept (else nothing could become root)
    assert removal =~ ~s(passwd -S "$ADMIN")
    assert removal =~ ~r/\[ "\$pw" = P \]/
    # and still able to with one: in the sudo group
    assert removal =~ "id -nG \"$ADMIN\""
    # moved aside, not deleted (put back by hand if ever needed), then checked
    assert removal =~ "mv "
    assert removal =~ "visudo -c"
  end

  test "the deploy never runs sudo on a file in your folder, or curl" do
    for f <- @deploy_scripts do
      src = File.read!(f)

      for line <- String.split(src, "\n"),
          # (comments, and the advice it prints: not commands)
          not String.starts_with?(String.trim_leading(line), ["#", "echo "]),
          line =~ ~r/\bsudo\b/ do
        refute line =~ ~r/sudo[^|;]*\/usr\/bin\/(bash|curl)\b/, "#{f}: #{line}"
        refute line =~ ~r/sudo[^|;]*(\$HERE|\$PWD|\$\(dirname)/, "#{f}: #{line}"
        refute line =~ ~r/sudo -n grep/, "#{f}: #{line}"
      end
    end

    # setup.sh writes no rules of its own: sudo_rules.sh does
    setup = File.read!("deploy/setup.sh")
    refute setup =~ "/etc/sudoers.d/hoodride-deploy <<"
    assert setup =~ ~s(bash "$HERE/sudo_rules.sh")
  end

  test "a deploy stops if the installed helpers aren't this version's" do
    d = File.read!("deploy/deploy.sh")
    [before_build, _] = String.split(d, ~s(NEW="$APP/releases/), parts: 2)
    assert before_build =~ "cmp -s"
    assert before_build =~ "sudo_rules.sh"

    # (round 39) EVERY helper sudo_rules.sh installs is in the loop it checks
    # — one left out (admin_remove.sh) went unchecked, and the test above
    # still passed
    installed =
      Regex.scan(
        ~r{install -o root -g root -m 0755 "\$HERE/([\w.]+)" /usr/local/sbin/([\w-]+)},
        File.read!("deploy/sudo_rules.sh"),
        capture: :all_but_first
      )

    assert length(installed) >= 5
    [loop] = Regex.run(~r/for pair in ([^;]+);/, before_build, capture: :all_but_first)
    pairs = String.split(loop)

    for [file, name] <- installed,
        do: assert("#{file}:#{name}" in pairs, "deploy.sh doesn't check #{name} (#{file})")
  end

  # (review round 21) the journal's keep time (the privacy page's 14 days)
  # changed: a server set up before has the old file — only setup.sh puts
  # it in place, and a deploy never asked for it
  test "a deploy stops if the installed journal settings aren't this version's — before building" do
    d = File.read!("deploy/deploy.sh")
    [before_build, _] = String.split(d, ~s(NEW="$APP/releases/), parts: 2)

    assert before_build =~
             ~s(cmp -s deploy/journald-hoodride.conf /etc/systemd/journald.conf.d/hoodride.conf)

    # (round E3: the folder said quoted, as a command takes it)
    assert before_build =~ ~s(sudo bash $HERE_Q/setup.sh)
  end

  # (round B9 — security, systemd.exec ProtectProc=) the release cookie is
  # on the app's command line (Erlang's -setcookie, every release start):
  # the tunnel's user must never see other users' processes — a hijacked
  # cloudflared reading it could connect to the app as itself. Hidden by
  # systemd; a server set up before gets it through setup.sh — the deploy
  # stops until it has, and setup.sh restarts the tunnel to apply it
  test "the tunnel never sees the app's processes — installed, checked by deploy, applied" do
    unit = File.read!("deploy/cloudflared.service")
    assert unit =~ ~r/^ProtectProc=invisible$/m

    d = File.read!("deploy/deploy.sh")
    [before_build, _] = String.split(d, ~s(NEW="$APP/releases/), parts: 2)

    assert before_build =~
             ~s(cmp -s deploy/cloudflared.service /etc/systemd/system/cloudflared.service)

    setup = File.read!("deploy/setup.sh")
    assert File.read!("deploy/tunnel_restart.sh") =~ ~s("$SYSTEMCTL" try-restart cloudflared)
    # (round B11: the file put in place only when it differs — and the
    # tunnel restarted when the RUNNING one started before its file last
    # changed: right on a rerun after a run cut off between the two, never
    # on a run that changed nothing; after daemon-reload — a restart before
    # it takes the old unit)
    # (next batch: …and a change made THIS run marked, the restart then
    # whatever the times say — tunnel_restart.sh --changed)
    assert setup =~
             ~s(tunnel_changed=""\nif ! cmp -s "$HERE/cloudflared.service" /etc/systemd/system/cloudflared.service; then\n  install -m 0644 "$HERE/cloudflared.service" /etc/systemd/system/cloudflared.service\n  tunnel_changed=1\nfi)

    assert setup =~ ~s(bash "$HERE/tunnel_restart.sh" ${tunnel_changed:+--changed}\n)

    # (next batch: the deploy asks before it builds — the app's unit, both
    # units read by systemd, the running tunnel's settings: units_check.sh,
    # every branch RUN on Linux in DeployRollbackTest)
    assert before_build =~ ~s|"$HERE/units_check.sh"\n|

    # (round B12: the restart's own script — every branch RUN on Linux in
    # DeployRollbackTest — called after the LAST daemon-reload, where the
    # unit was put in place)
    [before_restart, _] = String.split(setup, ~s(bash "$HERE/tunnel_restart.sh"), parts: 2)

    [_, after_install] =
      String.split(before_restart, ~s(/etc/systemd/system/cloudflared.service), parts: 2)

    assert after_install =~ "systemctl daemon-reload"
    restart = File.read!("deploy/tunnel_restart.sh")
    assert restart =~ "--timestamp=unix"
    assert restart =~ "unreachable for ~30 s or a little more"
  end

  # (round B10 — security, Elixir's mix release: RELEASE_DISTRIBUTION=none)
  # the app runs NO distribution: no node port to connect to, so the
  # release cookie on its command line (every start passes -setcookie)
  # opens nothing — whichever user on the server reads it. The server's
  # tools never need it: eval starts none (admin link, migrate)
  test "the app runs without distribution — the cookie opens nothing" do
    env = File.read!("rel/env.sh.eex")
    # (round B11: the LAST setting is the one that counts — quoted or not)
    # (round B12: every setting of it must be the plain word none — a
    # ${…:-name} default or a quoted other value refused)
    settings = Regex.scan(~r/RELEASE_DISTRIBUTION=(\S*)/, env)
    assert settings != []
    for [_, v] <- settings, do: assert(v == "none", "RELEASE_DISTRIBUTION=#{v}")

    # (and nothing calls what needs it: rpc, remote — and stop, restart, pid,
    # which go through rpc in the release script — however quoted; a unit's
    # ExecStop included)
    files =
      Path.wildcard("deploy/*.sh") ++
        Path.wildcard("deploy/*.service") ++ Path.wildcard("lib/**/*.ex")

    assert length(files) > 20

    for f <- files do
      code = f |> File.read!() |> String.replace(~r/^\s*#.*$/m, "")
      refute code =~ ~r{bin/hoodride["']?\s+(rpc|remote|stop|restart|pid)\b}, f
      refute code =~ ~r/\b(Node\.connect|:rpc\.|:erpc\.)/, f
    end
  end

  test "the log is read as a member of the log readers, not with sudo — and a missing membership is a FAIL, not 'nothing went wrong'" do
    e = File.read!("deploy/errors.sh")
    refute e =~ "sudo -n journalctl"
    assert e =~ "systemd-journal"
  end

  describe "hoodride-socket-get (deploy/socket_get.sh)" do
    # run for real (bash), up to the point it would ask: a refused argument
    # never reaches curl
    defp run(args),
      do: System.cmd("bash", ["deploy/socket_get.sh" | args], stderr_to_stdout: true)

    test "refuses anything but a plain path and host" do
      for args <- [
            [],
            ["api/me"],
            ["/api/me?x=1"],
            ["/x y"],
            ["/x", "-o/etc/passwd"],
            ["/x", "evil.example/@other"],
            ["--status", "-K/etc/cloudflared/cert.pem"],
            ["/a;id"]
          ] do
        assert {_, 2} = run(args), "accepted: #{inspect(args)}"
      end
    end
  end
end
