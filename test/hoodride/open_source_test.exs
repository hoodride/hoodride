defmodule Hoodride.OpenSourceTest do
  @moduledoc """
  Open-source prep (owner, 2026-11-03): MIT for Hood Ride, every bundled
  file's own license beside it, a private way to report security problems,
  and a secret scan before every commit.
  """
  use ExUnit.Case, async: true

  alias Mix.Tasks.Hoodride.Secrets

  @root "."
  @static "priv/static"

  defp root(file), do: File.read!(Path.join(@root, file))

  test "Hood Ride is MIT, in the name 'Hood Ride'" do
    license = root("LICENSE")
    assert license =~ ~r/\AMIT License\n\nCopyright \(c\) 2026 Hood Ride\n/
    assert license =~ "Permission is hereby granted, free of charge"
    assert license =~ ~s(THE SOFTWARE IS PROVIDED "AS IS")
  end

  test "every bundled file ships with its license, served beside it" do
    # (round 45: the wildcard below finds the marks — never none, passing)
    assert length(Path.wildcard(Path.join(@static, "social-*.svg"))) >= 9

    # (every social-*.svg there is — a new one checked too: round 44)
    for {file, license, must} <-
          [
            {"maplibre-gl.js", "maplibre-gl.LICENSE.txt", "MapLibre contributors"},
            {"h3-js.umd.js", "h3-js.LICENSE.txt",
             "Apache License\n                           Version 2.0, January 2004"},
            {"phoenix.min.js", "phoenix.LICENSE.txt", "Copyright (c) 2014 Chris McCord"},
            {"bowser.js", "bowser.LICENSE.txt", "Copyright 2015, Dustin Diaz"},
            # (the admin panel's in-place updates — owner, 2026-12-19)
            {"idiomorph.min.js", "idiomorph.LICENSE.txt", "Zero-Clause BSD"},
            {"icons.js", "fluent-emoji.LICENSE.txt", "Copyright (c) Microsoft Corporation."},
            {"translate.svg", "material-symbols.LICENSE.txt", "Apache License"},
            # (round 42: the community links' marks — admin batch 2; round 43:
            # every one, each named in THIRD-PARTY.md too — below)
            {"social-globe.svg", "social-icons.LICENSE.txt",
             "Copyright (c) 2020 Microsoft Corporation"}
          ] ++
            for(
              f <- Path.wildcard(Path.join(@static, "social-*.svg")),
              (n = Path.basename(f)) != "social-globe.svg",
              do: {n, "social-icons.LICENSE.txt", "CC0 1.0 Universal"}
            ) ++
            [
              {"fonts/NotoSansEthiopic-Regular.ttf", "fonts/noto-sans-ethiopic.OFL.txt",
               "SIL OPEN FONT LICENSE Version 1.1"},
              {"fonts/NotoSansEthiopic-Bold.ttf", "fonts/noto-sans-ethiopic.OFL.txt",
               "SIL OPEN FONT LICENSE Version 1.1"}
            ] do
      assert File.read!(Path.join(@static, license)) =~ must, license
      assert File.regular?(Path.join(@static, file)), file
      # served: the file, or its folder (fonts/), among the static paths
      served =
        &(&1 in HoodrideWeb.static_paths() or hd(Path.split(&1)) in HoodrideWeb.static_paths())

      assert served.(file) and served.(license), license
      assert root("THIRD-PARTY.md") =~ "`#{license}`", license
      assert root("THIRD-PARTY.md") =~ "`#{file}`", file
    end

    # (round 42) the country names (Unicode CLDR, through Node's Intl —
    # assets/countries/make.mjs): the Unicode License's notice beside them
    assert File.read!("priv/countries.LICENSE.txt") =~ "UNICODE LICENSE V3"
    assert File.read!("priv/countries.LICENSE.txt") =~ "Copyright © 1991-2026 Unicode, Inc."
    assert root("THIRD-PARTY.md") =~ "`priv/countries.LICENSE.txt`"

    # the Apache text exactly as apache.org publishes it
    apache = File.read!(Path.join(@static, "h3-js.LICENSE.txt"))

    assert :crypto.hash(:md5, apache) |> Base.encode16(case: :lower) ==
             "3b83ef96387f14655fc854ddc3c6bd57"
  end

  test "the name and logo aren't part of the MIT license" do
    assert root("THIRD-PARTY.md") =~
             ~s("Hood Ride", its name and logo, are not covered by the MIT license)
  end

  test "security problems: reported privately, answered within 14 days" do
    security = root("SECURITY.md")
    assert security =~ "contact@hoodride.app"
    assert security =~ "**don't** open a public issue"
    # a goal, not a guarantee (owner, 2026-11-04): one person answers
    assert security =~ "We aim to reply within **14 days**"
    assert security =~ "never\nagainst hoodride.app or its users"
  end

  test "precommit scans for secrets" do
    assert "hoodride.secrets" in Mix.Project.config()[:aliases][:precommit]
  end

  # the libraries' known security holes (Hex's audit): before compiling —
  # compiling a library runs its code (owner, 2026-11-05)
  test "precommit audits the libraries first, before anything compiles" do
    assert ["hex.audit" | _] = Mix.Project.config()[:aliases][:precommit]
  end

  # the gate runs in :test (preferred_envs) and audits only the libraries
  # that setup has: a dev-only or prod-only one would never be checked
  # (owner, 2026-11-05 — a planted dev-only library slipped past)
  test "every library is in the test setup, so the gate's audit sees it" do
    unseen =
      for dep <- Mix.Project.config()[:deps],
          opts =
            if(is_tuple(dep) and is_list(elem(dep, tuple_size(dep) - 1)),
              do: elem(dep, tuple_size(dep) - 1),
              else: []
            ),
          only = opts[:only],
          only != nil and :test not in List.wrap(only),
          do: elem(dep, 0)

    assert unseen == [], "not audited by the gate (add :test to only:): #{inspect(unseen)}"
  end

  describe "the secret scan" do
    @describetag :tmp_dir
    # (where gitleaks isn't installed these pass without running: the scan
    # itself skips there too)
    setup do
      {:ok, exe: Secrets.executable()}
    end

    # a key-shaped value built here, never written in this file (the scan
    # reads this file too)
    defp fake_github_token do
      alphabet = ~c"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
      "ghp_" <> for(_ <- 1..36, into: "", do: <<Enum.random(alphabet)>>)
    end

    test "catches a key, and never prints it", %{tmp_dir: dir} = ctx do
      if exe = ctx[:exe] do
        token = fake_github_token()
        File.write!(Path.join(dir, "config.exs"), ~s(config :x, token: "#{token}"\n))
        assert {:leaks, report} = Secrets.scan_files(exe, dir, ["config.exs"])
        assert report =~ "config.exs"
        refute report =~ token
      end
    end

    test "a clean file passes", %{tmp_dir: dir} = ctx do
      if exe = ctx[:exe] do
        File.write!(Path.join(dir, "ok.exs"), ~s(config :x, name: "Hood Ride"\n))
        assert {:ok, 1} = Secrets.scan_files(exe, dir, ["ok.exs"])
      end
    end

    # the harmless look-alikes are matched by file AND line: the same kind of
    # value anywhere else is still caught
    # a Phoenix key, whatever it starts with: gitleaks' general rule missed
    # one starting with "+" or "/" (about 1 in 32 — this test failed now and
    # then, 2026-11-04); our own rule (.gitleaks.toml) catches every one
    test "a secret_key_base is caught whatever it starts with", %{tmp_dir: dir} = ctx do
      if exe = ctx[:exe] do
        File.cp!(Path.join(@root, ".gitleaks.toml"), Path.join(dir, ".gitleaks.toml"))
        File.mkdir_p!(Path.join(dir, "config"))
        body = Base.encode64(:crypto.strong_rand_bytes(48))

        for first <- ["/", "+", "a", "Z", "7"] do
          key = first <> binary_part(body, 1, byte_size(body) - 1)

          File.write!(
            Path.join(dir, "config/prod.exs"),
            ~s(config :x,\n  secret_key_base: "#{key}"\n)
          )

          assert {:leaks, report} =
                   Secrets.scan_files(exe, dir, [".gitleaks.toml", "config/prod.exs"]),
                 first

          refute report =~ key
        end
      end
    end

    test "the allow list covers only its own files and lines", %{tmp_dir: dir} = ctx do
      if exe = ctx[:exe] do
        File.cp!(Path.join(@root, ".gitleaks.toml"), Path.join(dir, ".gitleaks.toml"))
        key = Base.encode64(:crypto.strong_rand_bytes(48))
        dev = "config/dev.exs"
        other = "config/prod.exs"

        for f <- [dev, other] do
          File.mkdir_p!(Path.join(dir, Path.dirname(f)))
          File.write!(Path.join(dir, f), ~s(config :x,\n  secret_key_base: "#{key}"\n))
        end

        assert {:ok, 2} = Secrets.scan_files(exe, dir, [".gitleaks.toml", dev])
        assert {:leaks, report} = Secrets.scan_files(exe, dir, [".gitleaks.toml", dev, other])
        assert report =~ "prod.exs"
        refute report =~ "dev.exs"
      end
    end

    # (2026-12-30) reproduced: gitleaks 8.30.1 skips a WHOLE file named in an
    # allow list, whatever its regexes say, unless targetRules ties it to a rule
    test "a real secret in an allowed file is still caught", %{tmp_dir: dir} = ctx do
      if exe = ctx[:exe] do
        toml = File.read!(Path.join(@root, ".gitleaks.toml"))
        File.write!(Path.join(dir, ".gitleaks.toml"), toml)

        # every list there names its files, and its rules
        [_ | lists] = String.split(toml, "[[allowlists]]")
        assert length(lists) == 3
        for list <- lists, do: assert(list =~ ~r/^targetRules = \["/m, list)

        for f <- [
              "config/dev.exs",
              "config/test.exs",
              "test/hoodride_web/ws_frame_limit_test.exs",
              "deploy/install.sh"
            ] do
          File.mkdir_p!(Path.join(dir, Path.dirname(f)))
          own = File.read!(Path.join(@root, f))
          File.write!(Path.join(dir, f), own)
          assert {:ok, 2} = Secrets.scan_files(exe, dir, [".gitleaks.toml", f]), f

          File.write!(Path.join(dir, f), own <> ~s(\ntoken = "#{fake_github_token()}"\n))
          assert {:leaks, report} = Secrets.scan_files(exe, dir, [".gitleaks.toml", f]), f
          assert report =~ "github-pat", f
        end
      end
    end
  end

  # gitleaks missing used to pass precommit with a note — the only secret
  # scan quietly off (bug list, 2026-11-13; fixed 2026-11-22). Now it
  # fails, unless the person asks to skip it by name.
  describe "gitleaks not installed" do
    test "fails the check" do
      assert_raise Mix.Error, ~r/gitleaks isn't installed/, fn -> Secrets.missing(nil) end
      assert_raise Mix.Error, fn -> Secrets.missing("") end
      assert_raise Mix.Error, fn -> Secrets.missing("0") end
    end

    test "skipped only when asked: HOODRIDE_SKIP_SECRETS=1" do
      # (the note returned, not printed: Mix's shell is global, and this
      # module runs alongside others)
      assert {:skip, note} = Secrets.missing("1")
      assert note =~ "SKIPPED"
    end
  end
end
