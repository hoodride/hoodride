defmodule Hoodride.DocsTest do
  @moduledoc """
  The guides for strangers stay true to the code (owner, 2026-11-03:
  open-source prep): every file and link they name exists, every setting
  the app reads is explained, and "Make it yours" lists every file where
  people see the Hood Ride name or hoodride.app.
  """
  use ExUnit.Case, async: true

  @docs ~w(README.md SELF_HOSTING.md GOOGLE_SETUP.md SECURITY.md THIRD-PARTY.md)

  defp doc(name), do: File.read!(name)

  test "links between the guides point to files that exist" do
    for d <- @docs,
        [_, target] <- Regex.scan(~r/\]\(([^)#\s]+)\)/, doc(d)),
        not String.starts_with?(target, ["http://", "https://", "mailto:", "../"]) do
      assert File.exists?(target), "#{d} links to #{target}, which doesn't exist"
    end
  end

  # a phone picture shown phone-sized (300 px, centered — the usual README
  # way: an <img> with a width), drawn at twice that so it stays sharp
  # (owner, 2026-11-03: it filled more than a screen)
  test "the README's picture: shown 300 px wide, drawn 600 px wide" do
    readme = doc("README.md")

    assert readme =~
             ~s(<p align="center"><img src="docs/screenshot.png" width="300" alt="Hood Ride's demo: cars on a map"></p>)

    for [_, src] <- Regex.scan(~r/<img src="([^"]+)"/, readme), do: assert(File.exists?(src), src)

    <<_::binary-size(16), width::32, _height::32, _::binary>> = File.read!("docs/screenshot.png")
    assert width == 600
  end

  test "every file path the guides name exists" do
    for d <- @docs,
        [_, path] <-
          Regex.scan(
            ~r{`((?:priv|lib|deploy|config|assets|brand|rel|test|test_js|test_browser|docs)/[\w./-]+)`},
            doc(d)
          ),
        not String.contains?(path, "YOUR-") do
      assert File.exists?(path), "#{d} names #{path}, which doesn't exist"
    end
  end

  test "the commands the README gives exist" do
    aliases = Mix.Project.config()[:aliases]
    readme = doc("README.md")

    for cmd <- ~w(setup precommit),
        do: assert(readme =~ "mix #{cmd}" and Keyword.has_key?(aliases, String.to_atom(cmd)))

    assert readme =~ "git clone https://github.com/hoodride/hoodride.git\n   cd hoodride\n"
  end

  # the community (owner, 2026-11-04): the Discord invite (set to never
  # expire), Discussions and Issues
  test "the README says where to talk" do
    readme = doc("README.md")
    assert readme =~ "**[Discord](https://discord.gg/ehce7eGQFt)**"
    assert readme =~ "[Discussions](../../discussions)"
    assert readme =~ "[Issues](../../issues)"
  end

  # a setting the app reads at start must be explained where a person
  # running their own copy looks: the settings file's example, the service,
  # or the guides
  test "every setting the app reads is explained somewhere" do
    # (not the commented-out examples Phoenix ships)
    runtime =
      File.read!("config/runtime.exs")
      |> String.split("
")
      |> Enum.reject(&String.match?(&1, ~r/^\s*#/))
      |> Enum.join("
")

    vars =
      Regex.scan(~r/System\.get_env\("([A-Z_]+)"/, runtime)
      |> Enum.map(&List.last/1)
      |> Enum.uniq()

    assert "PHX_HOST" in vars and "GOOGLE_CLIENT_ID" in vars

    explained =
      Enum.map_join(
        # (PHX_SERVER: the release's own start script sets it)
        ~w(deploy/env.example deploy/hoodride.service rel/overlays/bin/server SELF_HOSTING.md),
        "\n",
        &File.read!/1
      )

    for v <- vars,
        do: assert(explained =~ v, "#{v} is read in config/runtime.exs but explained nowhere")

    # the ones the app refuses to start without: set by the service or the example
    setup = File.read!("deploy/env.example") <> File.read!("deploy/hoodride.service")

    for [_, v] <- Regex.scan(~r/System\.get_env\("([A-Z_]+)"\)\s*\|\|\s*raise/, runtime),
        do:
          assert(
            setup =~ "#{v}=",
            "#{v} is required but neither env.example nor the service sets it"
          )
  end

  # what a person sees, not comments
  defp visible(path, text) do
    cond do
      String.ends_with?(path, ".html") ->
        Regex.replace(~r/<!--.*?-->/s, text, "")

      String.ends_with?(path, ".js") ->
        Regex.replace(~r{/\*.*?\*/}s, text, "")
        |> String.split("\n")
        |> Enum.reject(&String.match?(&1, ~r{^\s*//}))
        |> Enum.map_join("\n", &Regex.replace(~r{\s//\s.*$}, &1, ""))

      String.ends_with?(path, [".ex", ".txt"]) ->
        Regex.replace(~r/@(moduledoc|doc|shortdoc)\s+"""(.*?)"""/s, text, "")
        |> String.split("\n")
        |> Enum.reject(&String.match?(&1, ~r/^\s*#/))
        |> Enum.map_join("\n", &Regex.replace(~r/\s#\s.*$/, &1, ""))

      true ->
        text
    end
  end

  # The name is the admin's now (admin batch 2 — Hoodride.Brand, set in
  # the panel): no file is renamed by hand, so 'Make it yours' points to the
  # panel. What a person sees names the app only through it; the files
  # that still say "Hood Ride" are its defaults — each filled in or
  # replaced at each request when the admin has set their own
  test "'Make it yours': the name is set in the panel; files keep only its defaults" do
    [_, yours] = String.split(doc("SELF_HOSTING.md"), "## Make it yours", parts: 2)
    [yours | _] = String.split(yours, "\n## ", parts: 2)
    assert yours =~ "set these in the admin panel"
    assert yours =~ "the app's name"

    showing =
      for f <- Path.wildcard("priv/static/*.{html,json,js,txt}") ++ Path.wildcard("lib/**/*.ex"),
          # (the legal pages' operator blocks: replaced by Hoodride.Legal)
          text = Regex.replace(~r/<!--op-([\w-]+)-->.*?<!--\/op-\1-->/s, File.read!(f), ""),
          visible(f, text) =~ ~r/Hood Ride|hoodride\.app/,
          do: f

    defaults = [
      # the fallback when the page has no name in it (i18n.js own())
      "priv/static/i18n.js",
      # the manifest's base: its name and icons replaced (PageController)
      "priv/static/manifest.json",
      # the defaults themselves
      "lib/hoodride/brand.ex",
      "lib/hoodride/legal.ex"
    ]

    # (the scan finds it where it is — never an empty scan passing: round 7)
    assert "lib/hoodride/brand.ex" in showing

    assert showing -- defaults == [],
           "shows the name outside Hoodride.Brand: #{inspect(showing -- defaults)}"
  end

  # (owner, 2026-12-31: "for all terminal commands or anything requiring
  # copy paste make sure copy button is there") GitHub puts one beside a
  # fenced block only — never beside `code` inside a sentence or a table
  # (a list of the commands and values we use — a new kind is added here)
  @to_copy ~r/^(sudo(edit)?|cd|cat|ln|df|rm|mv|mkdir|echo|nano|apt|bash|mix|grep|readlink|journalctl|systemctl|printf|curl|ssh|ssh-keygen|cloudflared tunnel|git (add|clone|commit|fetch|checkout|switch|merge|config)|deploy\/\S+\.sh) \S|^\$env:|^GOOGLE_CLIENT_ID=.* mix |^https?:\/\/(YOUR-DOMAIN|localhost|127)|^v=DMARC1|^TRUSTED_PROXIES=/
  test "the guides: everything to copy is in a box of its own (GitHub's copy button)" do
    for page <- ["SELF_HOSTING.md", "GOOGLE_SETUP.md"] do
      text = String.replace(doc(page), "\r\n", "\n")
      fenced = ~r/^( *)```\w*\n.*?^\1```$/ms
      # (each box closed: an odd one would hide the rest of the page)
      assert rem(length(Regex.scan(~r/^ *```/m, text)), 2) == 0, page

      boxes =
        for [box | _] <- Regex.scan(fenced, text),
            do: box |> String.split("\n") |> Enum.slice(1..-2//1) |> Enum.map(&String.trim/1)

      assert length(boxes) > 10, page

      {settings, commands} =
        Enum.split_with(boxes, &Enum.all?(&1, fn l -> l =~ ~r/^[A-Z_]+=\S*( #.*)?$/ end))

      # the button copies the whole box: a line that asks something (sudo's
      # password, an editor, a log's viewer) would take the next line as its
      # answer — so one command, or joined with && (read whole before the
      # first one runs)
      asks =
        for lines <- commands, l <- Enum.drop(lines, -1), not String.ends_with?(l, "&&"), do: l

      assert asks == [], "#{page}, more lines after:\n#{Enum.join(asks, "\n")}"

      # a settings line keeps all that's after its = : a remark there became
      # part of the key (systemd: only a line's first # starts a comment)
      assert settings != [], page
      remarks = for lines <- settings, l <- lines, l =~ " #", do: l
      assert remarks == [], "#{page}, a remark in a setting:\n#{Enum.join(remarks, "\n")}"

      outside = Regex.replace(fenced, text, "")
      refute outside =~ "```", page

      loose =
        for [_, code] <- Regex.scan(~r/`([^`]+)`/, outside),
            code = String.replace(code, ~r/\s+/, " "),
            code =~ @to_copy,
            do: code

      assert loose == [], "#{page}, not in a box:\n#{Enum.join(loose, "\n")}"
    end
  end

  # the load and stress scripts live in test_load/, beside test_js/ and
  # test_browser/ — not loose at the top of the repository (owner,
  # 2026-11-04); each loads the app's own code from ../priv/static
  test "the load scripts: in test_load/, and what they load exists" do
    {top, 0} = System.cmd("git", ~w(ls-files))
    loose = top |> String.split("\n", trim: true) |> Enum.filter(&(&1 =~ ~r{^[^/]+\.mjs$}))
    assert loose == [], "scripts loose at the top: #{inspect(loose)}"

    scripts = Path.wildcard("test_load/*.mjs")
    assert length(scripts) >= 9

    for s <- scripts,
        [_, path] <- Regex.scan(~r/require\("([^"]+)"\)/, File.read!(s)) do
      assert String.starts_with?(path, "../priv/static/"), "#{s} loads #{path}"

      assert File.exists?(Path.expand(path, "test_load")),
             "#{s} loads #{path}, which doesn't exist"
    end

    # their own "Run:" lines say where they are now
    for s <- scripts, do: refute(File.read!(s) =~ "e2e_", s)
  end

  # a script someone runs (`deploy/install_beam.sh`, the service's
  # `bin/server`) must be executable in git itself: on a Linux clone from
  # GitHub, git's mode is all there is. Packing on Windows had hidden it —
  # all six were stored 644, "Permission denied" at SELF_HOSTING step 3
  # (found 2026-11-04). Templates (.eex) are read, not run.
  test "every script is stored executable" do
    {out, 0} = System.cmd("git", ~w(ls-files -s))

    scripts =
      for line <- String.split(out, "\n", trim: true),
          [mode, _hash, _stage, path] = String.split(line, ~r/\s+/, parts: 4),
          not String.ends_with?(path, ".eex"),
          File.regular?(path),
          match?("#!" <> _, File.read!(path)),
          do: {path, mode}

    assert {"deploy/install_beam.sh", "100755"} in scripts
    assert {"rel/overlays/bin/server", "100755"} in scripts

    for {path, mode} <- scripts,
        do: assert(mode == "100755", "#{path} is stored #{mode}: not executable on a Linux clone")

    # (round E1) a new script not yet in git: added on Windows (no file
    # modes, core.filemode false) it would be stored 644 — said now, with how
    {new, 0} = System.cmd("git", ~w(ls-files --others --exclude-standard))

    for path <- String.split(new, "\n", trim: true),
        not String.ends_with?(path, ".eex"),
        File.regular?(path),
        match?("#!" <> _, File.read!(path)) do
      flunk("#{path} isn't in git yet — add it executable: git add --chmod=+x #{path}")
    end
  end

  # a NUL character in a text file makes git treat it as binary (no diffs,
  # no review); shell quoting once wrote one into a test file instead of
  # the text "\u0000" (2026-11-04). Any other control character is as
  # unseen: a Python string turned the regex `\b` (a word's edge) into a
  # backspace — twice, once in a test that then checked nothing (2026-11-04)
  test "no text file holds a NUL or other hidden control character" do
    {out, 0} = System.cmd("git", ~w(ls-files --cached --others --exclude-standard))
    text = ~w(.ex .exs .eex .js .mjs .css .html .md .json .txt .sh .toml .yml .service .conf .svg)

    files =
      out
      |> String.split("\n", trim: true)
      |> Enum.filter(&(Path.extname(&1) in text and File.regular?(&1)))

    assert length(files) > 300

    for f <- files do
      # (tab, line feed and carriage return are text)
      refute File.read!(f) =~ ~r/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/,
             "#{f} holds a hidden control character"
    end
  end

  test "the server guide says what hoodride.app actually runs on" do
    guide = doc("SELF_HOSTING.md")
    assert guide =~ "Ubuntu 24.04"
    assert File.read!("deploy/setup.sh") =~ "Ubuntu 24.04"
    # the tunnel steps match the tunnel file
    assert File.read!("deploy/cloudflared-config.yml") =~ "SELF_HOSTING.md, step 6"
    assert guide =~ "6. **The tunnel**"
  end

  # (hunt 2: the guide still said 15 minutes)
  test "the guide's admin sign-out time is the app's" do
    assert Hoodride.Limits.admin_idle_ms() == 60 * 60_000
    guide = "SELF_HOSTING.md" |> File.read!() |> String.replace(~r/\s+/, " ")
    assert guide =~ "(an hour without using the panel, 8 hours at most)"
  end
end
