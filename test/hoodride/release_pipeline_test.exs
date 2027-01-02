defmodule Hoodride.ReleasePipelineTest do
  # Signed releases (wizard part 1, owner 2026-12-22): GitHub builds and
  # signs a version on its tag (.github/workflows/release.yml); a server
  # takes one only if it's signed with the project's key
  # (deploy/fetch_release.sh), with that version's own scripts
  # (deploy/version_check.sh). The workflows' hardening is GitHub's
  # secure-use guide: actions pinned to full commits, no permissions unless
  # a job names them, the key only in the step the owner approves. Where a
  # rule is a script's, the script is RUN (round E1: text checks let a
  # removed `exit 1` through).
  use ExUnit.Case, async: true

  @release File.read!(".github/workflows/release.yml")
  @checks File.read!(".github/workflows/checks.yml")

  # a workflow's jobs, each with its own text (the YAML's two-space keys
  # under `jobs:`)
  defp jobs(workflow) do
    [_, jobs] = String.split(workflow, "\njobs:\n", parts: 2)

    Regex.split(~r/\n(?=  [a-z][a-z_-]*:\n)/, "\n" <> jobs, trim: true)
    |> Map.new(fn job ->
      [name] = Regex.run(~r/\A\s*([a-z][a-z_-]*):/, job, capture: :all_but_first)
      {name, job}
    end)
  end

  # a job's `permissions:` block, as its lines ("contents: read"); nil if none
  defp permissions(job) do
    case Regex.run(~r/\n    permissions:(.*)\n((?:      \S.*\n)*)/, job) do
      [_, " {}", ""] -> []
      [_, "", lines] -> lines |> String.split("\n", trim: true) |> Enum.map(&String.trim/1)
      nil -> nil
    end
  end

  # every `run:` script, as its text: a one-line `run: …`, or a block
  # (`run: |`, `|-`, `|+`, `>`, `>-`, `>+`) and every line after it indented
  # deeper than `run:`
  defp run_blocks(workflow) do
    {blocks, open} =
      workflow
      |> String.split("\n")
      |> Enum.reduce({[], nil}, fn line, {done, open} ->
        depth = String.length(line) - String.length(String.trim_leading(line))

        cond do
          open && (String.trim(line) == "" or depth > elem(open, 0)) ->
            {done, {elem(open, 0), [line | elem(open, 1)]}}

          true ->
            done = if open, do: [Enum.reverse(elem(open, 1)) | done], else: done

            cond do
              m = Regex.run(~r/^(\s*)(?:- )?run:\s*[|>][-+]?\s*$/, line) ->
                {done, {String.length(Enum.at(m, 1)), []}}

              Regex.match?(~r/^\s*(- )?run:\s*\S/, line) ->
                {[[line] | done], nil}

              true ->
                {done, nil}
            end
        end
      end)

    blocks = if open, do: [Enum.reverse(elem(open, 1)) | blocks], else: blocks
    blocks |> Enum.reverse() |> Enum.map(&Enum.join(&1, "\n"))
  end

  # a named step's `run: |` script, unindented
  defp step_script(workflow, name) do
    [_, body] =
      Regex.run(
        ~r/- name: #{Regex.escape(name)}\n(?:        (?!run:).*\n)*        run: \|\n((?:          .*\n|\n)+)/,
        workflow
      )

    body
    |> String.split("\n")
    |> Enum.map_join("\n", &String.replace_prefix(&1, "          ", ""))
  end

  test "every action pinned to a full commit, none from outside GitHub" do
    actions = Regex.scan(~r/uses: (\S+)/, @release <> @checks)
    assert length(actions) >= 5

    for [_, action] <- actions do
      assert action =~ ~r"^(\./\.github/workflows/[a-z]+\.yml|actions/[a-z-]+@[0-9a-f]{40})$",
             "#{action} — pin GitHub's own actions to a full commit"
    end

    refute @release =~ "actions/cache"
    refute @checks =~ "actions/cache"
  end

  test "checkouts keep no credentials" do
    for wf <- [@release, @checks],
        [checkout] <- Regex.scan(~r/uses: actions\/checkout@.*\n(?: {8,}\S.*\n)*/, wf) do
      assert checkout =~ "persist-credentials: false", checkout
    end

    assert length(Regex.scan(~r/uses: actions\/checkout@/, @release <> @checks)) == 2
  end

  test "a release starts only from a version tag" do
    assert @release =~ ~r/\non:\n  push:\n    tags: \["v\*"\]\n\n/
    refute @release =~ ~r/^\s+(branches|workflow_dispatch|pull_request)/m
  end

  # exactly these, no more (round E1: `actions: write` or `id-token: write`
  # added to build went through when only `contents: write` was looked for)
  test "permissions: none unless a job names them, and exactly these" do
    assert @release =~ "\npermissions: {}\n"
    assert @checks =~ "\npermissions:\n  contents: read\n\n"
    refute @release <> @checks =~ ~r/write-all|read-all/

    jobs = jobs(@release)
    assert permissions(jobs["checks"]) == ["contents: read"]
    assert permissions(jobs["build"]) == ["contents: read"]
    assert permissions(jobs["publish"]) == ["contents: write"]
    assert permissions(jobs(@checks)["checks"]) == nil
    # every `permissions:` there is, counted: none hidden elsewhere
    assert length(Regex.scan(~r/permissions:/, @release)) == 4
    assert length(Regex.scan(~r/permissions:/, @checks)) == 1
  end

  test "the key and the owner's approval: only in publish, after checks and build" do
    jobs = jobs(@release)
    assert Map.keys(jobs) |> Enum.sort() == ~w(build checks publish)
    assert jobs["build"] =~ "needs: checks"
    assert jobs["publish"] =~ "needs: build"

    for {name, job} <- jobs, name != "publish" do
      refute job =~ "secrets", name
      refute job =~ "environment:", name
    end

    # (round E1) no way to hand every secret over
    refute @release <> @checks =~ ~r/secrets:\s*inherit|toJSON\(\s*secrets|secrets\[/

    assert jobs["publish"] =~ "    environment: release\n"
    assert [_] = Regex.scan(~r/secrets\.[A-Z_]+/, @release <> @checks)
    assert @release =~ "MINISIGN_KEY: ${{ secrets.MINISIGN_KEY }}"
  end

  test "publish: the built file only, signed, checked against the project's key, then published" do
    build = jobs(@release)["build"]
    assert build =~ "      sha256: ${{ steps.pack.outputs.sha256 }}\n"
    assert build =~ ~s(echo "sha256=$sha" >> "$GITHUB_OUTPUT")

    p = jobs(@release)["publish"]
    assert p =~ "BUILT_SHA256: ${{ needs.build.outputs.sha256 }}"
    {built, _} = :binary.match(p, ~s(echo "$BUILT_SHA256  dist/$f" | sha256sum -c -))
    assert build =~ "      commit: ${{ steps.pack.outputs.commit }}\n"
    assert build =~ ~s{echo "commit=$(git rev-parse HEAD)" >> "$GITHUB_OUTPUT"}
    assert p =~ "BUILT_COMMIT: ${{ needs.build.outputs.commit }}"

    {sign, _} =
      :binary.match(p, ~s(minisign -S -s "$key" -m "dist/$f" -t "hoodride $v $f $BUILT_COMMIT"))

    {check, _} =
      :binary.match(
        p,
        ~s{verified="$(minisign -V -H -p "$pub" -m "dist/$f")"\n          grep -qxF "Trusted comment: hoodride $v $f $BUILT_COMMIT" <<<"$verified"}
      )

    {publish, _} = :binary.match(p, "gh release create")
    assert built < sign and sign < check and check < publish
  end

  test "packed the same way every time, never with the runner's own modes" do
    pack = step_script(@release, "Pack")

    for flag <-
          ~w(--format=posix --sort=name --owner=0 --group=0 --numeric-owner --mode=u+rwX,go+rX,go-w) ++
            [~S{--mtime="@$(git log -1 --format=%ct)"}, "gzip -n"] do
      assert pack =~ flag, flag
    end
  end

  # GitHub's values into a script only through environment variables: one
  # pasted in (${{ … }}) runs as code if it holds any (script injection)
  test "no ${{ }} inside any script — every script found" do
    for {name, wf} <- [{"release", @release}, {"checks", @checks}] do
      blocks = run_blocks(wf)
      # (round E1: a `run: |-` was never read) every `run:` with a script
      # (not `defaults: run:`) is read
      assert length(blocks) == length(Regex.scan(~r/^\s*(- )?run:[ \t]*\S/m, wf)), name

      for block <- blocks, do: refute(block =~ "${{", "#{name}: #{block}")
    end

    assert Enum.any?(run_blocks(@release), &(&1 =~ "gh release create"))
  end

  test "every script runs as bash with pipefail" do
    for wf <- [@release, @checks],
        do: assert(wf =~ "\ndefaults:\n  run:\n    shell: bash\n")

    # and no step naming another shell
    for [line] <- Regex.scan(~r/^\s+shell:.*$/m, @release <> @checks),
        do: assert(line =~ ~r/shell: bash$/, line)
  end

  test "apt's package lists updated before minisign is installed" do
    for wf <- [@release, @checks] do
      for [line] <- Regex.scan(~r/.*apt-get install.*/, wf),
          do: assert(line =~ "sudo apt-get update -qq && sudo apt-get install", line)
    end

    assert length(Regex.scan(~r/apt-get install/, @release <> @checks)) == 2
  end

  test "one queue per tag: a run waiting for Approve never cancels another tag's" do
    assert @release =~
             "concurrency:\n  group: release-${{ github.ref_name }}\n  cancel-in-progress: false\n"
  end

  # the tag gate RUN (round E1: its `exit 1` removed went through)
  test "the tag must be a version, and mix.exs's — the step run" do
    script = step_script(@release, "The tag is a version, and mix.exs's")
    dir = Path.join(System.tmp_dir!(), "hr_tag_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    File.cp!("mix.exs", Path.join(dir, "mix.exs"))
    File.write!(Path.join(dir, "step.sh"), script)
    ours = Mix.Project.config()[:version]

    run = fn tag ->
      File.write!(Path.join(dir, "env"), "")

      {out, code} =
        System.cmd("bash", ["-eo", "pipefail", "step.sh"],
          cd: dir,
          env: [{"GITHUB_REF_NAME", tag}, {"GITHUB_ENV", "env"}],
          stderr_to_stdout: true
        )

      {code, out, File.read!(Path.join(dir, "env"))}
    end

    assert {0, _, "VERSION=" <> got} = run.("v" <> ours)
    assert String.trim(got) == ours

    for tag <- ["v2026.12.99", "vfoo", "v2026.12.01", "v2026.0.0", ours, "v#{ours}x"] do
      # (round E15: it once exited 1 with nothing said, under load — open
      # mystery: everything it gave is printed if it happens again)
      result = run.(tag)
      assert {1, out, ""} = result, "#{tag}: #{inspect(result)}"
      assert out =~ ~r/isn't a version tag|mix.exs's version isn't/, out
    end

    assert ours =~ ~r/^20\d{2}\.(1[0-2]|[1-9])\.(0|[1-9]\d*)$/

    # (round E16) mix.exs itself bumped to a malformed version and tagged to
    # match: refused by the tag's own pattern (the second check can't see it)
    mix = File.read!("mix.exs")

    for bad <- ["2026.13.0", "2026.12.01", "2026.0.0", "0.1.0", "1999.12.0", "2026.12.x"] do
      File.write!(
        Path.join(dir, "mix.exs"),
        String.replace(mix, ~s(version: "#{ours}"), ~s(version: "#{bad}"))
      )

      result = run.("v" <> bad)
      assert {1, out, ""} = result, "v#{bad}: #{inspect(result)}"
      assert out =~ "isn't a version tag", "v#{bad}: #{out}"
    end
  end

  test "GitHub's checks are precommit's, reported instead of fixed, without the browser journeys" do
    aliases = Mix.Project.config()[:aliases]
    local = aliases[:precommit]
    ci = aliases[:"checks.ci"]
    assert length(local) == length(ci)

    swapped =
      Enum.zip(local, ci)
      |> Enum.reject(fn {a, b} -> a == b end)
      |> Map.new()

    assert swapped == %{
             "deps.unlock --unused" => "deps.unlock --check-unused",
             "format" => "format --check-formatted",
             "test" => "test --exclude browser"
           }

    assert @checks =~ "run: mix checks.ci\n"
    assert {:"checks.ci", :test} in Hoodride.MixProject.cli()[:preferred_envs]
  end

  test "built one way: the release workflow and deploy.sh both use build_release.sh" do
    assert step_script(@release, "Build") =~ ~s(deploy/build_release.sh "$RUNNER_TEMP/app")
    deploy = File.read!("deploy/deploy.sh")
    refute deploy =~ "mix release"
    # (round E1: the two branches swapped went through) a version: fetched;
    # none: built here, the only place Erlang + Elixir are needed
    assert deploy =~ ~S"""
           if [ -n "$VERSION" ]; then
             "$HERE/fetch_release.sh" "$VERSION" "$NEW" "$(git rev-parse HEAD)"
           else
             # (round E12) built here: Erlang + Elixir needed (SELF_HOSTING.md step 3)
             [ -r "$HOME/beam/env.sh" ] ||
               { echo "deploy: building here needs Erlang and Elixir — run first: $HERE_Q/install_beam.sh (SELF_HOSTING.md, step 3)"; exit 1; }
             . "$HOME/beam/env.sh"   # Erlang + Elixir (deploy/install_beam.sh)
             # (round E13) built beside the folder (FOLDER.part, as a download is) and
             # renamed once whole: a build that stops half way is never counted as a
             # release when the newest 3 are kept
             "$HERE/build_release.sh" "$NEW.part"
             mv -T "$NEW.part" "$NEW"
           fi
           """

    # sourced once (round E12: and checked for just before)
    assert length(String.split(deploy, ~s(\n  . "$HOME/beam/env.sh"))) == 2
  end

  test "deploy.sh VERSION: that version's own scripts first, then the key, then the download" do
    deploy = File.read!("deploy/deploy.sh")

    assert deploy =~ ~S"""
           case "$#:${1:+x}:${2:-}" in
             0:: | 1:x: | 2:x:--downgrade) ;;
             *) echo "usage: deploy/deploy.sh [VERSION] [--downgrade]"; exit 2 ;;
           esac
           """

    assert deploy =~ ~S"""
           running_commit="$(cat "$APP/current/COMMIT" 2>/dev/null || true)"
           running="$(cut -d' ' -f2 "$APP/current/releases/start_erl.data" 2>/dev/null || true)"
           if [ -n "$FROM" ]; then
           """

    # (wizard part 2) only the updater's form skips it
    assert deploy =~ ~S"""
           elif [ -n "$VERSION" ]; then
             "$HERE/version_check.sh" "$VERSION" "$running" "$running_commit" "$DOWNGRADE"
           else
           """

    # a version given and the key not this version's: it stops
    assert deploy =~
             ~r/\nif \[ -n "\$VERSION" \] && ! cmp -s deploy\/release\.pub \/usr\/local\/share\/hoodride\/release\.pub; then\n(?:  .*\n)+  exit 1\nfi\n/

    at = fn text -> elem(:binary.match(deploy, text), 0) end
    lock = at.("flock -n 9")
    version = at.(~s("$HERE/version_check.sh"))
    units = at.(~s("$HERE/units_check.sh"))
    key = at.("cmp -s deploy/release.pub /usr/local/share/hoodride/release.pub")
    fetch = at.(~s("$HERE/fetch_release.sh" "$VERSION" "$NEW"))
    # (round E2) the commit here handed over: the release must be built from it
    assert deploy =~ ~s("$HERE/fetch_release.sh" "$VERSION" "$NEW" "$\(git rev-parse HEAD\)"\n)
    switch = at.(~s("$HERE/switch.sh" "$NEW"))
    assert lock < version and version < units and units < key and key < fetch and fetch < switch
    # (round P5) the deploy lock taken BEFORE asking whether an update runs —
    # the updater checks that lock before its settings: in this order no
    # deploy slips between the two
    update_check = at.(~s(if [ -z "$FROM" ]; then\n  case "$(systemctl show -p ActiveState))
    assert lock < update_check
  end

  test "setup.sh installs minisign and root's copy of the key through release_key.sh" do
    setup = File.read!("deploy/setup.sh")
    assert setup =~ "apt-get -o DPkg::Lock::Timeout=600 install -y -qq minisign"
    assert setup =~ ~s(bash "$HERE/release_key.sh" ${NEW_KEY:+"$NEW_KEY"}\n)
    assert setup =~ "    --new-release-key) NEW_KEY=--new-release-key ;;\n"

    assert File.read!("deploy/release_key.sh") =~ "\nTO=/usr/local/share/hoodride/release.pub\n"
    fetch = File.read!("deploy/fetch_release.sh")
    assert fetch =~ "\nKEY=/usr/local/share/hoodride/release.pub\n"
    assert fetch =~ "\nFROM=https://github.com/hoodride/hoodride/releases/download\n"
    # (it can't be RUN without root) unpacked files owned by the deploy
    # user, never the owners named in the file
    assert fetch =~ ~s(tar xzf "$WORK/$F" -C "$DEST.part" --no-same-owner)
    # (round E6 — CERT POS01-C) COMMIT never written through a link the file carried
    assert fetch =~
             ~s(rm -f "$DEST.part/COMMIT"\nprintf '%s\\n' "$COMMIT" > "$DEST.part/COMMIT"\n)
  end

  # (round E2) the rules that can only be read, never run here
  test "downloads: HTTPS only in production, time-limited, never hanging the lock" do
    fetch = File.read!("deploy/fetch_release.sh")
    # production's protocols, set before (outside) the tests-only block
    [before_tests, tests] =
      String.split(fetch, ~s(if [ -n "${HOODRIDE_TEST:-}" ]; then\n), parts: 2)

    assert before_tests =~ ~s(\nPROTO="=https"\n)
    [tests_block, _] = String.split(tests, "\nfi\n", parts: 2)
    refute tests_block =~ "\n"
    assert tests_block =~ ~s(PROTO="=https,file")

    assert fetch =~
             ~s(curl -fsSL --proto "$PROTO" --proto-redir "$PROTO" --connect-timeout 30 \\\n    --speed-limit 1024 --speed-time 60 --max-time 1800 --retry 3 --retry-max-time 1800 \\\n)

    assert File.read!("deploy/release_key.sh") =~
             ~s(\n[ -n "${HOODRIDE_TEST:-}" ] && TO="${HOODRIDE_KEY_TO:-$TO}"\n)
  end

  test "publish: only its four files, only onto the version tag that exists" do
    publish = step_script(@release, "Publish")

    assert publish =~
             ~s(gh release create "$GITHUB_REF_NAME" "dist/$f" "dist/$f.minisig" "dist/$f.sha256" dist/install.sh)

    assert publish =~ "--verify-tag"
    refute publish =~ "dist/*"
    assert @release =~ "          if-no-files-found: error\n"
  end

  test "every job has a time limit; checks run only on main's pushes and when a release asks" do
    for {name, job} <- Map.merge(jobs(@release), %{"checks.yml" => jobs(@checks)["checks"]}),
        not (job =~ "uses: ./.github/"),
        do: assert(job =~ ~r/\n    timeout-minutes: \d+\n/, name)

    assert @checks =~ "\non:\n  push:\n    branches: [main]\n  workflow_call:\n\npermissions:"
  end

  test "setup.sh: unknown flags stop it, and a different key stops it before anything changes" do
    setup = File.read!("deploy/setup.sh")

    assert setup =~
             ~s(    *\) echo "usage: sudo deploy/setup.sh [--harden] [--new-release-key]"; exit 2 ;;\n)

    at = fn text -> elem(:binary.match(setup, text), 0) end
    check = at.(~s(bash "$HERE/release_key.sh" --check ${NEW_KEY:+"$NEW_KEY"}\n))
    first_change = at.("== users:")
    assert check < first_change
  end

  # (round E3) the checks can't be stepped past: `if: always()` let build
  # and publish run after failed checks
  test "no job or step runs whatever came before, or goes on after it failed" do
    for wf <- [@release, @checks] do
      refute wf =~ ~r/^\s+if:/m
      refute wf =~ ~r/continue-on-error/
    end
  end

  test "the signing step asks GitHub for the tag's commit and the key; the file is kept 30 days" do
    sign = step_script(@release, "Sign, and check it against the project's key")

    assert sign =~
             ~s{tagged="$(gh api "repos/$GITHUB_REPOSITORY/commits/$GITHUB_REF" --jq .sha)"}

    assert sign =~ ~s{[ "$tagged" = "$BUILT_COMMIT" ] ||}

    assert sign =~
             ~s{gh api "repos/$GITHUB_REPOSITORY/contents/deploy/release.pub?ref=$BUILT_COMMIT"}

    refute @release =~ "dist/release.pub"
    assert @release =~ "          retention-days: 30\n"
  end

  # (round E3: setup.sh used $HERE two lines before it set it) in every
  # deploy script, no $HERE before the line that sets it
  # (round E3, the standard: ask git, never look for .git on disk) git's
  # message read in English — a translated one wouldn't be recognised
  test "a git copy is asked of git, in English, and must be this folder itself" do
    check = File.read!("deploy/version_check.sh")
    assert check =~ ~s{if ! top="$(LC_ALL=C git rev-parse --show-toplevel 2>"$errors")"; then}
    assert check =~ ~s{[ "$(cd "$top" && pwd -P)" = "$(pwd -P)" ] || not_git}
    refute check =~ ~r/-[ed] \.git/
  end

  # (round E4) the rules only text can show here
  test "deploy.sh quotes its folder for the commands it says; root's key: 0644, root's" do
    deploy = File.read!("deploy/deploy.sh")
    assert deploy =~ ~s{HERE_Q="$(printf '%q' "$HERE")"\n}
    refute deploy =~ "sudo bash $PWD"
    key = File.read!("deploy/release_key.sh")
    assert key =~ ~s(  install -o root -g root -m 0644 "$FROM" "$TO"\n)
    assert key =~ ~s{  install -d -o root -g root -m 0755 "$(dirname "$TO")"\n}
    assert key =~ ~s(  install -m 0644 "$FROM" "$TO"\n)
  end

  test "publish: a draft first, all three files checked, then published; the tag's commit by refs/tags" do
    publish = step_script(@release, "Publish")
    {create, _} = :binary.match(publish, "--repo \"$GITHUB_REPOSITORY\" --draft")
    {check, _} = :binary.match(publish, ~s([ "$have" = "$want" ] ||))
    {live, _} = :binary.match(publish, "--draft=false")
    assert create < check and check < live

    sign = step_script(@release, "Sign, and check it against the project's key")
    assert sign =~ ~s{commits/$GITHUB_REF" --jq .sha)}
    {trap, _} = :binary.match(sign, "trap 'rm -f \"$key\" \"$pub\"' EXIT")
    {first_temp, _} = :binary.match(sign, "mktemp")
    assert trap < first_temp
  end

  test "the signing key's file is made private; deploy.sh --downgrade alone builds here" do
    assert step_script(@release, "Sign, and check it against the project's key") =~
             ~s{key="$(umask 077 && mktemp)"}

    deploy = File.read!("deploy/deploy.sh")

    assert deploy =~
             ~s(if [ "$#" = 1 ] && [ "$VERSION" = --downgrade ]; then VERSION=""; DOWNGRADE=--downgrade; fi\n)

    assert deploy =~ ~s(  "$HERE/commit_check.sh" "$running_commit" "$DOWNGRADE" "" "$running"\n)

    assert File.read!("deploy/version_check.sh") =~
             ~s("$HERE/commit_check.sh" "$RUNNING_COMMIT" "$DOWNGRADE" "$V"\n)

    # a shallow copy: the commit check steps aside
    assert File.read!("deploy/commit_check.sh") =~
             ~s{   [ "$(git rev-parse --is-shallow-repository 2>/dev/null)" = false ]; then\n}
  end

  # (round E8) the build's Erlang and Elixir: checked against checksums kept
  # here, never ones read from beside the download
  test "install_beam.sh checks both downloads against pinned checksums" do
    beam = File.read!("deploy/install_beam.sh")
    assert beam =~ ~r/\nOTP_SHA=[0-9a-f]{64} /
    assert beam =~ ~r/\nELIXIR_SHA=[0-9a-f]{64} /
    assert beam =~ ~s(echo "$OTP_SHA  otp.tar.gz" | sha256sum -c -)
    assert beam =~ ~s(echo "$ELIXIR_SHA  elixir.zip" | sha256sum -c -)
    # never a checksum file downloaded beside the file it checks
    refute beam =~ ~r/curl[^\n]*\.sha256/
  end

  # (round E8) a copy without the key, or the workflows, can't release or install
  test "the project's key and the workflows are in git" do
    {out, code} =
      System.cmd(
        "git",
        ~w(ls-files --error-unmatch deploy/release.pub .github/workflows/release.yml .github/workflows/checks.yml),
        stderr_to_stdout: true
      )

    assert code == 0, out
  end

  # (round E9) rules that only the text can show here
  test "downloads: test overrides only inside test mode; cleanup only of this run's own folder; never nested" do
    fetch = File.read!("deploy/fetch_release.sh")
    [_, block] = String.split(fetch, ~s(if [ -n "${HOODRIDE_TEST:-}" ]; then\n), parts: 2)
    [inside, rest] = String.split(block, "\nfi\n", parts: 2)
    assert inside =~ ~s(FROM="${HOODRIDE_RELEASES:-$FROM}")
    # nowhere else is FROM or KEY set from the environment
    refute rest =~ ~r/(KEY|FROM)="\$\{HOODRIDE/
    assert length(Regex.scan(~r/HOODRIDE_RELEASES|HOODRIDE_RELEASE_KEY/, fetch)) == 2

    assert fetch =~
             ~s{if ! err="$(mkdir "$DEST.part" 2>&1)"; then\n  if [ -e "$DEST.part" ]; then\n}

    assert fetch =~ ~s(\n  exit 1\nfi\nmade=1\n)

    assert fetch =~ ~s(trap 'rm -rf "$WORK"; [ -z "$made" ] ||)
    assert fetch =~ ~s(\nmv -T "$DEST.part" "$DEST"\n)

    assert fetch =~
             ~s(\n[ ! -e "$DEST" ] || { echo "fetch: $DEST appeared meanwhile — not installed"; exit 1; }\nmv -T)

    assert File.read!("deploy/setup.sh") =~ "sudo add-apt-repository universe && sudo apt update"
  end

  test "GitHub's checks use gitleaks only after its pinned checksum matches" do
    gl = step_script(@checks, "gitleaks (the secrets scan)")
    assert gl =~ ~r/\nsha=[0-9a-f]{64}\n/
    {check, _} = :binary.match(gl, ~s(sha256sum -c -))
    {unpack, _} = :binary.match(gl, "tar xzf")
    assert check < unpack
  end

  test "every deploy script sets HERE before it uses it" do
    for file <- Path.wildcard("deploy/*.sh"),
        text = File.read!(file),
        text =~ "\nHERE=" do
      lines = String.split(text, "\n")
      set_at = Enum.find_index(lines, &String.starts_with?(&1, "HERE="))

      used_at =
        Enum.find_index(lines, fn line ->
          not String.starts_with?(String.trim_leading(line), "#") and line =~ ~r/\$\{?HERE\b/
        end)

      # (a script may set it and never use it)
      assert used_at == nil or used_at > set_at,
             "#{file}: $HERE used on line #{(used_at || -1) + 1}, set on #{set_at + 1}"
    end
  end

  # (wizard part 2 — round P1) the places the app, systemd and the updater
  # must agree on: one drifting, the Update button only ever says "didn't
  # start" — every one read from its own file
  test "the updater's places: the app's config, the units, update.sh, setup.sh and sudo_rules.sh agree" do
    runtime = File.read!("config/runtime.exs")
    path_unit = File.read!("deploy/hoodride-update.path")
    service = File.read!("deploy/hoodride-update.service")
    update = File.read!("deploy/update.sh")
    setup = File.read!("deploy/setup.sh")
    rules = File.read!("deploy/sudo_rules.sh")

    # the request: the app writes it, the path unit watches it, the updater removes it
    assert runtime =~ ~s(request: "/var/lib/hoodride/update-request")
    assert path_unit =~ "\nPathExists=/var/lib/hoodride/update-request\n"
    assert path_unit =~ "\nUnit=hoodride-update.service\n"
    assert update =~ "\n  REQUEST=/var/lib/hoodride/update-request\n"
    # the status: the updater's folder (systemd's StateDirectory, and setup.sh
    # makes it — the app's "set up?" is that folder), read by the app
    assert runtime =~ ~s(status: "/var/lib/hoodride-update/status")
    assert update =~ "\n  STATE=/var/lib/hoodride-update\n"
    assert service =~ "\nStateDirectory=hoodride-update\n"
    assert setup =~ "install -d -o root -g root -m 0755 /var/lib/hoodride-update\n"
    # the running release's RELEASE file: where the app and the updater look
    assert runtime =~ ~s(release: "/opt/hoodride/current/RELEASE")
    assert update =~ "\n  APP=/opt/hoodride\n"
    assert update =~ ~s("$APP/current/RELEASE")
    # the program the service runs, and after it, is the one sudo_rules.sh installs
    assert service =~ "\nExecStart=/usr/local/sbin/hoodride-update --run\n"
    assert service =~ "\nExecStopPost=/usr/local/sbin/hoodride-update --stopped\n"

    assert rules =~
             ~s(install -o root -g root -m 0755 "$HERE/update.sh" /usr/local/sbin/hoodride-update\n)

    assert rules =~
             ~s(install -o root -g root -m 0755 "$HERE/fetch_release.sh" /usr/local/sbin/hoodride-fetch\n)

    assert update =~ "\n  FETCH=/usr/local/sbin/hoodride-fetch\n"
    # stopped part way: the stop signal to the updater only, time to finish
    assert service =~ "\nKillMode=mixed\n"
    # (round P4) the request consumed first, by systemd; no start limit —
    # in [Unit], where systemd reads it (in [Service] it's ignored)
    # (round P9: by root — the standard spool layout; RUN as root in
    # test/deploy/request_cases.sh)
    # (round P11: "-" — its failure never blocks the run)
    assert service =~
             "\nExecStartPre=-/bin/rm -rf -- /var/lib/hoodride/update-request\nExecStart="

    [unit_section, _] = String.split(service, "\n[Service]\n", parts: 2)
    assert unit_section =~ "\nStartLimitIntervalSec=0\n"
    # (round P6) switch.sh: the switch itself counted as the start — a link
    # that can't be changed reads "didn't start", never blamed on the
    # database changes (which passed)
    switch = File.read!("deploy/switch.sh")
    assert switch =~ ~s(mark step start\npoint_at "$NEW"\n)
    # (round P7) changes left running from a killed update stopped before
    # anything — the copy never taken under them
    {stop_at, _} =
      :binary.match(
        switch,
        ~s(if ! "${MIGRATE[@]}" --stop >> "$LOG" 2>&1; then\n  say "couldn't stop database changes left running)
      )

    {copy_at, _} = :binary.match(switch, "mark step copy")
    assert stop_at < copy_at

    # (round P6) setup.sh starts the path unit again (one that hit its
    # trigger limit) — a request left from before removed first, never an
    # update started by itself
    setup = File.read!("deploy/setup.sh")

    {rm_at, _} =
      :binary.match(
        setup,
        "\nrm -rf -- /var/lib/hoodride/update-request || echo \"updates: the request couldn't be removed — going on\"\n"
      )

    {on_at, _} = :binary.match(setup, "systemctl enable --now hoodride-update.path")
    assert rm_at < on_at
    # (round P7 — measured: reset-failed never cleared an enabled unit's
    # trigger count; fewer moving parts: none — SELF_HOSTING says wait)
    refute setup =~ "reset-failed hoodride-update.path"

    # (round P5) the path unit's own brake: a request that can't be removed
    # (a disk gone read-only) stops within seconds, never a click
    # (round P13) the download caps — the release's (512M) too, never only the
    # signature's (release_cases.sh too_big)
    fetch = File.read!("deploy/fetch_release.sh")
    assert fetch =~ ~s(case "$file" in *.minisig\) most=64K ;; *\) most=512M ;; esac)
    assert fetch =~ ~s(--max-filesize "$most" -o "$WORK/$file")
    # (round P13) a request left from before removed at boot, before the path
    # unit starts (tmpfiles.d)
    assert setup =~
             ~s(printf 'R /var/lib/hoodride/update-request\\n' > /etc/tmpfiles.d/hoodride-update.conf)

    # (round P12 — 10 a minute: a real run takes ~0.5 s, so 200 never
    # tripped, each run asking GitHub — 60 an hour without a key)
    assert path_unit =~ "\nTriggerLimitIntervalSec=60s\nTriggerLimitBurst=10\n"
    # (round P4) GitHub asked over HTTPS only, redirects too, with limits
    assert update =~
             ~s(curl -fsSL --proto "$PROTO" --proto-redir "$PROTO" --max-redirs 5 --connect-timeout 30 --max-time 60 --max-filesize 1M)

    assert service =~ "\nTimeoutStopSec=1800\n"
    # setup.sh installs both units, and the path unit heard
    assert setup =~
             ~s(install -m 0644 "$HERE/hoodride-update.service" /etc/systemd/system/hoodride-update.service\n)

    assert setup =~
             ~s(install -m 0644 "$HERE/hoodride-update.path" /etc/systemd/system/hoodride-update.path\n)

    assert setup =~ "systemctl enable --now hoodride-update.path"

    # (round P20) after each start of the app, its check: pulled in by the
    # app's unit, run after it, as root, the updater's --started — installed
    # by setup.sh, and a deploy refused while it isn't this version's
    verify = File.read!("deploy/hoodride-verify.service")
    app_unit = File.read!("deploy/hoodride.service")
    assert app_unit =~ "\nWants=hoodride-verify.service\n"
    # (round P25) stopped and restarted with the app; its own start limit
    # off — all three in [Unit] (round P26: in [Service] systemd ignores
    # them, measured with systemd-analyze verify)
    [verify_unit, _] = String.split(verify, "\n[Service]\n", parts: 2)
    assert verify_unit =~ "\nAfter=hoodride.service\n"
    assert verify_unit =~ "\nPartOf=hoodride.service\n"
    assert verify_unit =~ "\nStartLimitIntervalSec=0\n"
    # (the 80-item check, A16/A22) not a oneshot — verify_unit_cases.sh
    assert verify =~ "\nType=exec\n"
    assert verify =~ "\nExecStart=/usr/local/sbin/hoodride-update --started\n"
    refute verify =~ ~r/^User=/m
    refute verify =~ ~r/^\[Install\]/m

    assert setup =~
             ~s(install -m 0644 "$HERE/hoodride-verify.service" /etc/systemd/system/hoodride-verify.service\n)

    assert File.read!("deploy/deploy.sh") =~
             "for u in hoodride-update.service hoodride-update.path hoodride-verify.service; do"

    assert update =~ "\n    1:--started) started ;;\n"
    # outside the tests, only HTTPS — and the stand-ins only under HOODRIDE_TEST
    assert update =~ ~s(\n  PROTO="=https"\n)

    [_, test_only] = String.split(update, ~s(\n  TEST="${HOODRIDE_TEST:-}"\n), parts: 2)
    [overrides, _] = String.split(test_only, "\n  fi\n", parts: 2)
    assert overrides =~ ~r/\A  if \[ -n "\$TEST" \]; then\n/

    for name <- ~w(HOODRIDE_APP HOODRIDE_STATE HOODRIDE_REQUEST HOODRIDE_LATEST HOODRIDE_FETCH
                   HOODRIDE_SYSTEMCTL HOODRIDE_WAIT HOODRIDE_BOOT_ID) do
      assert overrides =~ name, name
      # (named in the header's comment too — never READ anywhere else)
      code =
        update
        |> String.split("\n")
        |> Enum.reject(&(&1 |> String.trim_leading() |> String.starts_with?("#")))

      assert Enum.count(code, &String.contains?(&1, name)) == 1, "#{name} read elsewhere"
    end
  end

  test "the project's key is a minisign public key" do
    assert [comment, key] = String.split(File.read!("deploy/release.pub"), "\n", trim: true)
    # (minisign prints the id without leading zeros)
    assert comment =~ ~r/^untrusted comment: minisign public key [0-9A-F]{1,16}$/
    # Ed25519, "Ed" + 8-byte key id + 32-byte key, base64: 56 characters
    assert key =~ ~r/^RW[A-Za-z0-9+\/]{54}$/
  end

  test "install.sh carries the project's key, and everything in main, called on its last line" do
    install = File.read!("deploy/install.sh")
    # (wizard part 3) every apt-get in setup.sh waits for apt's lock: a new
    # server is often busy with Ubuntu's own first updates
    for line <- String.split(File.read!("deploy/setup.sh"), "\n"),
        line =~ ~r/^[^#"]*\bapt-get /,
        do: assert(line =~ "apt-get -o DPkg::Lock::Timeout=600 ", line)

    [_, key] = String.split(File.read!("deploy/release.pub"), "\n", trim: true)
    assert install =~ ~s(  local KEY="#{key}"\n)
    # the version stamped by the release build
    assert install =~ ~s(  local VERSION="@VERSION@"\n)
    assert String.ends_with?(install, ~s(\n}\n\nmain "$@"\n))
  end

  describe "on Linux" do
    @linux (case :os.type() do
              {:unix, _} -> :native
              _ -> if System.find_executable("wsl.exe"), do: :wsl, else: nil
            end)
    # (round E2) for EVERY test here — @tag reaches only the next one
    @describetag :wsl
    # each runs a Linux script that makes keys, packs and unpacks — on a
    # busy PC (other jobs at 100% CPU), several at once took over ExUnit's
    # 60 s, and one 240 s at 100% (round E4) (ExUnit.Case: :timeout tag)
    @describetag timeout: 480_000
    if @linux == nil, do: @describetag(skip: "no Linux to run it on (install WSL)")

    # a path as Linux sees it (WSL: C:/Users/… is /mnt/c/Users/…)
    defp linux_path(path) do
      path = String.replace(path, "\\", "/")

      case @linux do
        :wsl -> "/mnt/" <> String.downcase(String.first(path)) <> String.slice(path, 2..-1//1)
        :native -> path
      end
    end

    # (round P15 — the standard test watchdog: coreutils' timeout signals the
    # whole process group, KILL 10 s later; under ExUnit's 480 s) a script
    # that hangs anywhere FAILS here. Each case runs in a process group of
    # its own (setsid): the script's exit KILLs the one still running
    # (update_cases.sh, round P16)
    defp linux(args) do
      watch = ["timeout", "-k", "10", "420", "bash" | args]
      {cmd, args} = if @linux == :wsl, do: {"wsl.exe", watch}, else: {"timeout", tl(watch)}
      {out, code} = System.cmd(cmd, args, stderr_to_stdout: true)
      {String.replace(out, "\r", ""), code}
    end

    defp linux_cases(script) do
      proj = linux_path(File.cwd!())
      {out, 0} = linux([proj <> "/test/deploy/" <> script, proj])
      refute out =~ "case setup:", out

      cases =
        for line <- String.split(out, "\n", trim: true),
            [_, name, rest] <- [Regex.run(~r/^case (\w+): (.*)$/, line)],
            into: %{},
            do: {name, rest}

      {cases, out}
    end

    # (round P13) unpacking AS ROOT — the updater's download: GNU tar keeps an
    # archive's modes for root, setuid and setgid included; never left on
    # anything. Root only (WSL's root; sudo -n): skipped, and said, elsewhere
    # (the 80-item check, A22) the check's own Type= on real systemd: stopped
    # before its trap, it ends clean — root only (WSL's root; sudo -n)
    test "hoodride-verify.service stopped before its trap: ends clean, never failed" do
      proj = linux_path(File.cwd!())
      script = proj <> "/test/deploy/verify_unit_cases.sh"

      {out, _} =
        case :os.type() do
          {:unix, _} ->
            case System.cmd("sudo", ["-n", "true"], stderr_to_stdout: true) do
              {_, 0} -> System.cmd("sudo", ["-n", "bash", script, proj], stderr_to_stdout: true)
              _ -> {"case verify_unit: not root — not run", 0}
            end

          _ ->
            System.cmd("wsl.exe", ["-u", "root", "bash", script, proj], stderr_to_stdout: true)
        end

      out = String.replace(out, "\r", "")

      if out =~ "not run" do
        IO.puts("verify_unit_cases: " <> out)
      else
        assert out =~ "case stopped_before_trap: success inactive", out
      end
    end

    test "fetch_release.sh as root: no setuid or setgid left from the archive" do
      proj = linux_path(File.cwd!())
      {m, 0} = linux(["-c", "command -v minisign || echo $HOME/.local/minisign/usr/bin/minisign"])
      m = String.trim(m)
      script = proj <> "/test/deploy/unpack_cases.sh"

      {out, _} =
        case :os.type() do
          {:unix, _} ->
            case System.cmd("sudo", ["-n", "true"], stderr_to_stdout: true) do
              {_, 0} ->
                System.cmd("sudo", ["-n", "bash", script, proj, m], stderr_to_stdout: true)

              _ ->
                {"case unpack: not root — not run", 0}
            end

          _ ->
            System.cmd("wsl.exe", ["-u", "root", "bash", script, proj, m], stderr_to_stdout: true)
        end

      out = String.replace(out, "\r", "")

      if out =~ "not root — not run" or out =~ "no minisign — not run" do
        IO.puts("unpack_cases: " <> out)
      else
        assert out =~
                 "case root_unpack: exit 0 | helper=755 shared=755 | fetch: Hood Ride 2026.12.0, signed with the project's key",
               out
      end
    end

    # the Google keys typed in the browser while a server is set up
    # (deploy/setup_keys.sh, run as root): only those two settings ever change
    @tag timeout: 120_000
    test "the setup page's keys: checked, saved, nothing else touched; gone when done" do
      proj = linux_path(File.cwd!())
      {out, 0} = linux([proj <> "/test/deploy/setup_keys_cases.sh", proj])

      cases =
        for line <- String.split(out, "\n"),
            [_, name, said] <- [Regex.run(~r/^case ([a-z_]+): (.*)$/, line)],
            reduce: %{} do
          cases -> Map.update(cases, name, [said], &(&1 ++ [said]))
        end

      id = "123456789-abc123def.apps.googleusercontent.com"

      env = fn id, secret ->
        "A=1~GOOGLE_CLIENT_ID=#{id}~# x $(id) \\n~GOOGLE_CLIENT_SECRET=#{secret}~B=\"2 3\"~"
      end

      key = "GOCSPX-abcdef_ghijklmnop"
      one = fn name -> Enum.uniq(cases[name] || []) end

      assert one.("saved") == [
               "exit 0 | saved | restart hoodride; | #{env.(id, key)} | request=gone"
             ]

      assert one.("saved_mode") == ["600 as=-u hoodride told=0"]
      assert hd(one.("saved_again")) =~ env.(id, key <> "2")

      assert hd(one.("not_there_yet")) =~
               " A=1~GOOGLE_CLIENT_ID=#{id}~GOOGLE_CLIENT_SECRET=#{key}~ |"

      assert hd(one.("twice")) =~ "| GOOGLE_CLIENT_ID=#{id}~GOOGLE_CLIENT_SECRET=#{key}~ |"

      assert length(cases["bad"]) == 11

      for name <- ~w(bad folder pipe link),
          do: assert(one.(name) == ["exit 0 | refused |  | #{env.("", "")} | request=gone"], name)

      assert one.("link_target") == ["keep"]

      for name <- ~w(closed closed_link),
          do: assert(one.(name) == ["exit 0 | none |  | #{env.("", "")} | request=gone"], name)

      assert hd(one.("restart_fails")) =~ "exit 1 | failed | restart hoodride;"
      assert hd(one.("old_answer")) =~ "exit 0 | saved | no answer yet;"

      assert hd(one.("finished")) =~
               "exit 0 | none | disable --quiet --now hoodride-setup.path;daemon-reload; | #{env.("", "")}"

      assert one.("finished_left") == ["0 env=kept"]
    end

    # wizard part 3, piece 1: the one-line installer — its checks of the
    # server, and its download (install_cases.sh says how each is made)
    test "install.sh: a server that isn't ready is left alone; only the signed release is unpacked" do
      {cases, out} = linux_cases("install_cases.sh")

      fine = "== Hood Ride 2026.12.9: checking this server|   this server is fine|"
      signed = "   Hood Ride 2026.12.9, signed with the project's key"

      # (2026-12-31, the spare-server test) "run the same line again": which
      # line? The line itself is shown — the guide's own, word for word
      line =
        "curl -fsSL https://github.com/hoodride/hoodride/releases/latest/download/install.sh | sudo bash"

      again = "||   " <> line
      assert File.read!("SELF_HOSTING.md") =~ "\n```\n#{line}\n```\n"
      refute File.read!("deploy/install.sh") =~ "same line"

      assert String.ends_with?(
               cases["good"],
               "|Link too old, or opened in another browser already? Run this again for a new one:" <>
                 again
             )

      assert String.ends_with?(
               cases["ports_ok"],
               "|Link too old, or opened in another browser already? Run this again for a new one:" <>
                 again <> " -s -- --close-ports"
             )

      # all the way: checked, downloaded, set up, connected, started, answering
      done? = fn name ->
        said = cases[name] || ""

        String.starts_with?(
          said,
          "exit 0 | begun=yes release=yes | " <>
            fine <>
            "== downloading it, and checking its signature|" <>
            signed <>
            "|== setting up the server (a few minutes)|== connecting your web address, through Cloudflare|"
        ) and
          said =~
            ~r{\|   it answers: file://\S+/site/rides\.example\.com\|\|Your site is running\. Finish in your browser\..*\|   https://rides\.example\.com/admin/claim\?code=abc-_1\|\|\(Copy the link into your browser\. Or click it: on Windows, hold Ctrl and click;\|on a Mac, hold Command and double-click\.\)\|\|Your browser says it can't find the site\?.*\|\|Now delete the Cloudflare key.*\|\|Three Cloudflare settings to check once, with pictures:\|   https://github\.com/hoodride/hoodride/blob/main/SELF_HOSTING\.md#cloudflare-settings\|}
      end

      assert cases["good"] =~
               "To paste it: right-click once (on a Mac: Command and V), then press"

      for name <-
            ~w(good again carried_on ports_ok os_code conn conn_again conn_asked_again
                     conn_later app_later setup_page setup_ann setup_root setup_root_sudo setup_carried_on),
          do: assert(done?.(name), "#{name}: #{cases[name]}")

      # (2026-12-31, the spare-server test) the app's start is pages of the
      # database's own messages: kept in a file, shown only if it fails
      assert cases["good"] =~ "starting it (this can take a few minutes)"
      assert cases["good"] =~ "(example.com or rides.example.com): "

      # (2026-12-31, seen) an address tried before it exists: "no such site"
      # stays on that network for half an hour. Said while it can still help,
      # before the key; what to do about it is in the guide
      assert cases["good"] =~
               ~r{spelled right\?.*Don't open it yet: your link comes at the end\..*Now the Cloudflare key}

      assert cases["good"] =~
               "|   https://github.com/hoodride/hoodride/blob/main/SELF_HOSTING.md#cant-find-the-site|"

      assert File.read!("SELF_HOSTING.md") =~ "\n### Can't find the site?\n"
      assert File.read!("SELF_HOSTING.md") =~ "\n### Cloudflare settings\n"
      refute cases["good"] =~ "Migration.up/0"
      assert cases["app_fails"] =~ "Migration.up/0"

      # Cloudflare's form, opened already filled in: exactly the permissions
      # Hoodride.Tunnel uses, no more (a wrong word in it is dropped by
      # Cloudflare without a word)
      assert [_, query] =
               Regex.run(
                 ~r{https://dash\.cloudflare\.com/profile/api-tokens\?([^|\s]+)\|},
                 cases["good"]
               )

      asked = URI.decode_query(query)

      assert Jason.decode!(asked["permissionGroupKeys"]) == [
               %{"key" => "argotunnel", "type" => "edit"},
               %{"key" => "dns", "type" => "edit"},
               %{"key" => "zone", "type" => "read"},
               %{"key" => "challenge_widgets", "type" => "edit"}
             ]

      assert {asked["accountId"], asked["zoneId"], asked["name"]} ==
               {"*", "all", "Hood Ride setup"}

      # …kept to one domain and a week, by the person
      assert cases["good"] =~ "Specific zone"
      assert cases["good"] =~ "7 days"

      # the guide it points to: the same link, that heading, its pictures there
      guide = File.read!("SELF_HOSTING.md")
      assert cases["good"] =~ "/blob/main/SELF_HOSTING.md#the-cloudflare-key|"
      assert guide =~ "\n### The Cloudflare key\n"
      assert guide =~ "](https://dash.cloudflare.com/profile/api-tokens?#{query})"

      # every picture the guides show is there, and none is left unused
      shown =
        for page <- ["SELF_HOSTING.md", "GOOGLE_SETUP.md"],
            [picture] <-
              Regex.scan(~r{\]\((docs/images/[^)]+)\)}, File.read!(page), capture: :all_but_first),
            uniq: true,
            do: picture

      assert "docs/images/cloudflare-key-create.png" in shown
      assert Enum.sort(shown) == Enum.sort(Path.wildcard("docs/images/*"))

      # nothing left but its own folder, root's alone
      assert cases["good_left"] == ".lock begun connected owner release setup-open tunnel 755"
      # …unpacked exactly as the updater's download would be: files and modes
      assert cases["same_as_fetch"] == "yes"
      # /etc/os-release read, never run
      assert cases["os_code_ran"] == "no"

      # not ready: said, and nothing changed
      not_ready = "install: this server isn't ready. Nothing was changed.|  - "

      for {name, says} <- [
            {"debian", "It needs Ubuntu 24.04 — this server has debian 12."},
            {"newer_ubuntu", "It needs Ubuntu 24.04 — this server has ubuntu 26.04."},
            {"no_os_release", "It needs Ubuntu 24.04 — this server has an unknown system."},
            {"arm", "It needs an x86-64 (amd64) processor — this one is aarch64."},
            {"container", "It needs systemd running — a container usually has none."},
            {"no_terminal",
             "There's no terminal to ask you on. Log in to the server and run it there."},
            {"small_memory", "It needs 1 GB of memory — this server has 468 MB."},
            {"memory_unread", "Its memory couldn't be read (/proc/meminfo)."},
            {"little_disk", "It needs 3 GB of free disk — this server has 1953 MB."},
            {"disk_unread", "Its free disk space couldn't be read (df -Pk /opt)."},
            {"ports_unread", "The programs answering on the network couldn't be listed (ss)."},
            {"installed",
             "Hood Ride is already on this server. To update it: sudo hoodride-update"},
            {"settings_left",
             "Hood Ride is already on this server. To update it: sudo hoodride-update"},
            {"other_tunnel",
             "This server already runs a Cloudflare Tunnel, and Hood Ride would replace it. Use a server of its own."},
            {"other_tunnel_folder",
             "This server already runs a Cloudflare Tunnel, and Hood Ride would replace it. Use a server of its own."},
            # SSH on another port, rpcbind and loopback never named
            {"other_programs",
             "Other programs here answer on the network: nginx (port 80), mysqld (port 3306). Hood Ride's firewall would close them. Use a server of its own — or, if closing them is fine, end the line with: | sudo bash -s -- --close-ports"},
            # every problem at once
            {"all_at_once",
             "It needs Ubuntu 24.04 — this server has debian 12.|  - It needs an x86-64 (amd64) processor — this one is aarch64.|  - It needs 3 GB of free disk — this server has 0 MB."}
          ] do
        assert cases[name] ==
                 "exit 1 | begun=no release=no | == Hood Ride 2026.12.9: checking this server|" <>
                   not_ready <> says,
               "#{name}: #{cases[name]}"
      end

      for {name, says} <- [
            {"not_root", "install: this needs sudo — end the line with: | sudo bash"},
            {"unstamped", "install: this copy of the script has no version"},
            # (not in test mode: a version or a key set changes nothing)
            {"not_test_mode", "install: this copy of the script has no version"}
          ] do
        assert String.starts_with?(cases[name], "exit 1 | begun=no release=no | " <> says),
               "#{name}: #{cases[name]}"
      end

      assert cases["wrong_flag"] =~ "exit 2 | begun=no release=no | usage: "

      assert cases["linked_state"] =~
               ~r/^exit 1 \| begun=no release=no \| .* is a link — refused$/

      assert cases["second_at_once"] =~ "install: another install is running on this server"

      # one left waiting at a question (its connection cut) gives way to the
      # next; a number used again by another program is never stopped
      assert cases["left_asking"] == "yes"
      assert cases["took_over"] =~ "an earlier run was left waiting for an answer"
      assert cases["took_over"] =~ "exit 0 "
      assert cases["left_waiting"] =~ "exit 143 "
      assert cases["took_over_left"] == "nothing"
      # paused with Ctrl-Z: woken to end; a beat never keeps the lock
      for name <- ["paused_took_over", "beat_lock"] do
        assert cases[name] =~ "an earlier run was left waiting for an answer", cases[name]
        assert cases[name] =~ "exit 0 "
      end

      assert cases["paused_waiting"] =~ "exit 143 "
      assert cases["number_reused"] =~ "install: another install is running on this server"
      assert cases["number_reused_other"] == "still running"

      # waiting on a terminal, it's never silent: a quiet connection is dropped
      assert cases["beat"] == "sent finished key-hidden"

      # (2026-12-31, the owner's own install) a paste that's more than the key:
      # found in it, never shown, never left to answer the next question or run
      # as a command; and however it ends, what's typed shows again
      for {name, keys} <- [
            {"paste_example", 1},
            {"paste_windows", 1},
            {"paste_junk", 2},
            # (an address with no key in it: said what to press, never silent)
            {"paste_url", 2}
          ],
          do: assert(cases[name] == "key-hidden finished addresses=1 keys=#{keys} echo", name)

      # from a shell that goes on reading the terminal: nothing left to run;
      # paused with Ctrl-Z and run again, the second goes on
      assert cases["paste_more"] == "key-hidden finished ran=no "
      assert cases["paused_shell"] == "key-hidden finished ran=no took-over"

      for name <- ~w(ctrl_c ctrl_d),
          do: assert(cases[name] == "key-hidden  addresses=1 keys=1 echo", name)

      # each way people answer, right in the end; Cloudflare asked only with an
      # address and a key
      for {name, asked} <- [
            a_empty: 1,
            a_as_copied: 1,
            a_wrong: 1,
            a_too_long: 1,
            s_yes: 1,
            s_no: 1,
            s_other: 1,
            s_key: 1,
            a_global: 1,
            s_global: 1,
            k_empty: 1,
            k_three_wrong: 4,
            e_kept: 3
          ] do
        assert cases["#{name}"] =~ "exit 0 | begun=yes release=yes", "#{name}"
        assert cases["#{name}_host"] == "PHX_HOST=rides.example.com asked=#{asked}"
      end

      times = fn name, words -> length(String.split(cases[name], words)) - 1 end
      not_one = "That isn't a web address like rides.example.com. Type yours."
      assert times.("a_empty", not_one) == 2
      assert times.("a_wrong", not_one) == 16
      assert cases["a_wrong_ran"] == "no"
      assert times.("a_too_long", not_one) == 2
      assert times.("s_other", "Press Enter for yes, or type n and press Enter.") == 2
      assert times.("k_empty", "Nothing came through.") == 2

      # a key it won't take: that asked again, alone (it was the address, where
      # the next paste showed)
      assert times.("k_three_wrong", "The web address people will open") == 1
      assert times.("k_three_wrong", "Paste the key again.") == 3
      assert times.("key_again", "The web address people will open") == 1
      assert times.("key_again", "The Cloudflare key:") == 2
      # the address's own trouble: asked again, the one typed kept with Enter
      assert times.("e_kept", "(Enter keeps crash.example.com)") == 2

      # a key where the typing shows: said, to be replaced, never repeated
      for name <- ~w(s_key key_as_address) do
        assert times.(name, "That's a Cloudflare key, not an answer to this") == 1
        refute cases[name] =~ "kkkkkkkk"
      end

      # …the whole account's: its own way to change it, never the limited one's
      for name <- ~w(a_global s_global) do
        assert times.(name, "That's your Global API Key") == 1
        assert cases[name] =~ ~s(then "Change" beside Global API Key)
        refute cases[name] =~ "then Roll"
        refute cases[name] =~ "kkkkkkkk"
      end

      # nobody there any more, at each question
      for {name, asked} <- [g_address: 0, g_spelled: 0, g_key: 0, g_key_again: 1] do
        assert cases["#{name}"] =~ "exit 1 | begun=yes release=yes"
        assert cases["#{name}"] =~ "install: there's nobody to ask"
        assert cases["#{name}_host"] == "PHX_HOST=hood.example.com asked=#{asked}"
      end

      assert cases["beat_left"] == "0"
      assert cases["beat_start"] == "sent"

      # the download: refused, nothing unpacked
      for {name, says} <- [
            {"tampered", "isn't signed with the project's key — not installed"},
            {"other_key", "isn't signed with the project's key — not installed"},
            {"renamed",
             "was signed for something else (Trusted comment: hoodride 2026.12.9 hoodride-2026.12.9.tar.gz"},
            {"no_commit", "was signed for something else"},
            {"other_inside", "isn't Hood Ride 2026.12.13 — don't install it"},
            {"missing", "couldn't download hoodride-2026.12.14.tar.gz."},
            {"too_big", "is larger than the 64K limit — not installed"},
            {"plain_http", ~s(Protocol "http" not supported or disabled)}
          ] do
        assert cases[name] =~ "exit 1 | begun=no release=no | ", "#{name}: #{cases[name]}"
        assert cases[name] =~ says, "#{name}: #{cases[name]}"
      end

      # setting up: the release's own setup.sh, hardened, for the account that
      # ran sudo; on a server that only has root, for one made here that
      # nobody can log in with. The installer's lock and input never passed on
      made =
        "useradd --system --user-group --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin hoodride-deploy"

      ran = fn who -> "setup --harden for #{who} lock=free input=0 | " end
      assert cases["setup_ann_ran"] == ran.("ann") <> "none made | owner=ann"

      for name <- ~w(setup_root_ran setup_root_sudo_ran),
          do:
            assert(
              cases[name] == ran.("hoodride-deploy") <> made <> " | owner=hoodride-deploy",
              cases[name]
            )

      # stopped part way: said, and the same line carries on — for the first account
      assert cases["setup_stops"] =~
               "|E: apt broke|install: setting up the server stopped (its own words are above). Once that's fixed, run this again (it carries on):" <>
                 again

      assert cases["setup_stops"] =~ "exit 1 | begun=yes release=yes | "

      assert cases["setup_carried_on_ran"] ==
               ran.("hoodride-deploy") <> "none made | owner=hoodride-deploy"

      assert cases["no_account"] =~ "exit 1 | begun=no release=yes | "

      assert cases["no_account"] =~
               "couldn't make the app's account (above). Once that's fixed, run this again:" <>
                 again

      # never set up without the signed release
      assert cases["no_account_ran"] == "nothing"
      assert cases["refused_first_ran"] == "nothing"

      # the address connected: asked by the app's own user, on its input, with
      # nothing of root's around it; the key on no command line, in no file
      id = "11111111-2222-3333-4444-555555555555"

      assert cases["conn_app"] ==
               "app args=[eval IO.puts(Hoodride.Release.connect_tunnel())] host=unused.invalid key=40 name=hoodride-HEX secret=44 fds=closed in=/;"

      assert cases["conn_as"] == "runuser -u hoodride --1 1"
      assert cases["conn_key_seen"] == "ran=0 files=typed tmp=0"

      # its tunnel's files (root's, the tunnel's user reading them), the app's address
      assert cases["conn_json"] == "right"

      assert cases["conn_config"] ==
               "tunnel: #{id}|credentials-file: /etc/cloudflared/#{id}.json|ingress:|  - hostname: rides.example.com|    service: unix:/run/hoodride/app.sock|  - service: http_status:404|"

      # …and the bot check's two keys (owner, 2026-12-31), never on a command line
      assert cases["conn_env"] ==
               "PHX_HOST=rides.example.com|TURNSTILE_SITE_KEY=0x4AAsite|TURNSTILE_SECRET_KEY=0x4AA-sec_ret|SECRET_KEY_BASE=abc/+=|"

      assert File.read!("deploy/install.sh") =~ ~s[sed -f <(printf '%s\\n' "$edits")]
      env = File.read!("deploy/env.example")
      assert env =~ "\nTURNSTILE_SITE_KEY=\n" and env =~ "\nTURNSTILE_SECRET_KEY=\n"
      off = "The bot check on sign-in (Cloudflare Turnstile) is off."
      refute cases["good"] =~ "bot check on sign-in"
      refute cases["good"] =~ "0x4AA"

      # it couldn't be made: why, how to do it by hand — and installed all the same
      for {one, why} <- [
            {"nocheck", "It needs the permission: Turnstile Sites Write."},
            {"oddcheck", "Cloudflare's answer couldn't be read."},
            {"halfodd", "Cloudflare's answer couldn't be read."},
            {"halfnone", "Cloudflare's answer couldn't be read."}
          ] do
        assert cases[one] =~ "exit 0 | begun=yes release=yes | "
        assert cases[one] =~ "The bot check on sign-in couldn't be set up; the rest goes on. "
        assert cases[one] =~ why
        assert cases[one] =~ off
        assert cases[one] =~ "GOOGLE_SETUP.md#turnstile-the-bot-check-on-sign-in|"

        assert cases[one <> "_env"] ==
                 "PHX_HOST=#{one}.example.com|TURNSTILE_SITE_KEY=|TURNSTILE_SECRET_KEY=|SECRET_KEY_BASE=abc/+=|"
      end

      # (review, 2026-12-31) an earlier run's keys never kept for this address…
      assert cases["nocheck_old"] =~ off

      assert cases["nocheck_old_env"] ==
               "PHX_HOST=nocheck.example.com|TURNSTILE_SITE_KEY=|TURNSTILE_SECRET_KEY=|SECRET_KEY_BASE=abc|"

      # …missing lines added, and a write cut off leaves the settings whole
      refute cases["nolines"] =~ off

      assert cases["nolines_env"] ==
               "PHX_HOST=rides.example.com|SECRET_KEY_BASE=abc|TURNSTILE_SITE_KEY=0x4AAsite|TURNSTILE_SECRET_KEY=0x4AA-sec_ret|"

      # (killed at the write itself, Cloudflare already answered)
      assert cases["env_cut"] =~ "exit 137 "
      refute cases["env_cut"] =~ "stopped without an answer"
      assert cases["env_cut_env"] == "PHX_HOST=a.example.com|SECRET_KEY_BASE=abc|"

      assert File.read!("GOOGLE_SETUP.md") =~ "\n## Turnstile: the bot check on sign-in\n"

      assert cases["conn_modes"] ==
               "640 640 600 600 chown root:cloudflared /etc/cloudflared/ID.json.new;chown root:cloudflared /etc/cloudflared/config.yml.new;chown root:root /etc/hoodride/env.new;"

      # started by the release's own deploy.sh, then the tunnel
      assert cases["conn_deploy"] ==
               "deploy --from 2026.12.9 release-folder in=/ lock=free;systemctl show -p Listen ssh.socket;systemctl enable --quiet cloudflared;systemctl restart cloudflared;systemctl daemon-reload;systemctl enable --quiet --now hoodride-setup.path;"

      # the browser's half opened: the helper, its two units, the mark
      assert cases["setup_page_files"] ==
               "755 usr/local/sbin/hoodride-setup-keys 644 etc/systemd/system/hoodride-setup.path 644 etc/systemd/system/hoodride-setup.service 644 var/lib/hoodride-install/setup-open same systemctl daemon-reload;systemctl enable --quiet --now hoodride-setup.path;"

      # run again: nothing asked, nothing started twice, one tunnel ever
      assert cases["conn_again"] =~ "|   already running|"
      assert cases["conn_again_ran"] == "app=0 deploy=0"

      # (review, 2026-12-30) a misspelled address typed again; the app asked once
      assert cases["conn_slip_ran"] == "1 PHX_HOST=rides.example.com"

      # SSH on another port (sshd's own, or systemd's socket): not a program in the way
      for name <- ~w(ssh_moved ssh_socket_moved),
          do: assert(cases[name] =~ "exit 0 | begun=yes release=yes | ", cases[name])

      # carried on although its own swap file and downloads are on the disk now
      assert cases["fails_part_way"] =~ "exit 1 | begun=yes release=yes | "
      assert cases["less_disk_later"] =~ "exit 0 | begun=yes release=yes | "

      assert cases["own_tunnel_later"] =~ "exit 0 | begun=yes release=yes | "
      assert cases["strange_tunnel"] =~ "exit 1 | begun=no release=no | "
      assert cases["strange_tunnel"] =~ "cloudflared (UDP port 43121)"

      # the firewall would close a VPN too (UDP): said; a server's own DHCP isn't
      assert cases["vpn"] =~
               "exit 1 | begun=no release=no | "

      assert cases["vpn"] =~
               "Other programs here answer on the network: a program (UDP port 51820)."

      assert cases["udp_unread"] =~ "couldn't be listed (ss)."

      # never a person's account for the app, whoever runs it
      assert cases["name_taken"] =~ "exit 1 | begun=no release=no | "

      assert cases["name_taken"] =~
               "An account here is called hoodride, a name Hood Ride needs for itself."

      for name <- ~w(hoodride cloudflared) do
        said = cases["account_" <> name]
        assert said =~ "exit 1 | begun=no release=no | ", said
        assert said =~ "Your account here is called #{name}, a name Hood Ride needs for itself."
      end

      assert cases["conn_same_tunnel"] == "1"
      assert cases["conn_kept"] == "yes"

      # what went wrong is said, and asked again
      assert cases["conn_asked_again"] =~
               "|   taken.example.com is already in use: it points to A 203.0.113.5.|   Nothing is lost: try again"

      assert length(String.split(cases["conn_asked_again"], "stopped without an answer")) == 3

      for {name, says} <- [
            {"conn_no_answer",
             "install: there's nobody to ask — run this from a terminal (it carries on):" <> again},
            {"app_fails",
             "|deploy: broke|install: the app didn't start (its own words are above). Once that's fixed, run this again (it carries on):" <>
               again},
            {"tunnel_fails",
             "install: the tunnel didn't start: journalctl -u cloudflared -n 50. Then run this again:" <>
               again},
            {"link_fails", "install: couldn't make your setup link. Run this again:" <> again},
            {"path_fails",
             "install: the setup page's helper didn't start: systemctl status hoodride-setup.path. Then run this again:" <>
               again},
            {"no_answer_outside",
             "doesn't answer yet. See: journalctl -u cloudflared -n 50 — then run this again (it carries on):" <>
               again}
          ] do
        assert cases[name] =~ "exit 1 | begun=yes release=yes | ", "#{name}: #{cases[name]}"
        assert String.ends_with?(cases[name], says), "#{name}: #{cases[name]}"
      end

      # minisign from apt (only where this machine has none of its own)
      if cases["apt_installs"] do
        assert done?.("apt_installs"), cases["apt_installs"]
        assert cases["apt_asked"] == "2"
        assert cases["apt_no_lists"] =~ "couldn't update apt's package lists"
        assert cases["apt_no_minisign"] =~ "sudo add-apt-repository universe"
      end

      # cut off after any line: nothing at all ran; run by sh: said
      # (every line: half in each part)
      for half <- 1..2,
          do: assert(cases["cut_off_#{half}"] =~ ~r/^lines=\d{3} ran_something=0 left=0$/, out)

      assert cases["by_sh"] ==
               "exit 1 | install: this needs bash — end the line with: | sudo bash"
    end

    test "fetch_release.sh unpacks only a release signed with the project's key, for its version" do
      {cases, out} = linux_cases("release_cases.sh")

      assert cases["good"] =~
               "exit 0 | unpacked=yes folder=yes | fetch: Hood Ride 2026.12.0, signed with the project's key"

      for {name, says} <- [
            {"tampered", "isn't signed with the project's key — not installed"},
            {"cut_off", "isn't signed with the project's key — not installed"},
            {"other_key", "isn't signed with the project's key — not installed"},
            {"renamed", "was signed for something else (Trusted comment: hoodride 2026.12.0"},
            {"comment_extra",
             "was signed for something else (Trusted comment: hoodride 2026.12.10 hoodride-2026.12.10.tar.gz 1111111111111111111111111111111111111111 extra)"},
            # built from another commit than the one installing it (round E2)
            {"other_commit",
             "was signed for something else (Trusted comment: hoodride 2026.12.12 hoodride-2026.12.12.tar.gz 1111111111111111111111111111111111111111)"},
            # "." in the expected comment never a pattern
            {"comment_pattern",
             "was signed for something else (Trusted comment: hoodride 2026x12x13"},
            # HTTPS only (a test's file:// aside)
            {"plain_http", ~s(Protocol "http" not supported or disabled)},
            {"not_hoodride", "isn't Hood Ride 2026.12.5 — not installed"},
            {"other_inside", "isn't Hood Ride 2026.12.6 — not installed"},
            {"not_gzip", "hoodride-2026.12.8.tar.gz didn't unpack — not installed"},
            {"missing", "couldn't download hoodride-2026.12.9.tar.gz of version 2026.12.9"},
            {"no_signature", "couldn't download hoodride-2026.12.7.tar.gz.minisig"},
            # (round P12) past its size limit: stopped there, nothing unpacked
            {"too_big", "is larger than the 64K limit — not installed: report it (SECURITY.md)."},
            # (round P13) a legacy signature: refused (minisign -H)
            {"legacy", "isn't signed with the project's key — not installed"},
            {"no_key", "isn't installed — run first: sudo bash deploy/setup.sh"},
            {"no_minisign",
             "fetch: minisign isn't installed — run first: sudo bash deploy/setup.sh"},
            # not in test mode: what was set changes nothing — root's key asked for
            {"set_but_ignored",
             "the project's key (/usr/local/share/hoodride/release.pub) isn't installed"}
          ] do
        assert cases[name] =~ "exit 1 | unpacked=no folder=no | ", "#{name}: #{cases[name]}"
        assert cases[name] =~ says, "#{name}: #{cases[name]}"
      end

      for name <- ~w(not_a_version month_13 leading_zero a_path tiny_year old_semver month_0) do
        assert cases[name] =~ "exit 2 | unpacked=no folder=no | ", "#{name}: #{cases[name]}"
        assert cases[name] =~ "isn't a version (like 2026.12.0)", "#{name}: #{cases[name]}"
      end

      for name <- ~w(no_commit not_a_commit) do
        assert cases[name] ==
                 "exit 2 | unpacked=no folder=no | usage: fetch_release.sh VERSION FOLDER COMMIT",
               "#{name}: #{cases[name]}"
      end

      for name <- ~w(dest_exists part_exists) do
        assert cases[name] =~ "exit 2 | unpacked=no folder=yes | fetch: ",
               "#{name}: #{cases[name]}"

        assert cases[name] =~ "already exists"
      end

      # owner-only in the file: readable by all once installed, written by its owner only
      assert cases["modes"] =~ "exit 0 | unpacked=yes folder=yes | "
      assert cases["modes_after"] == "755 755 644 755 644 755 644 "
      # (round E8) owner-only files and folders made writable by their owner: removable later
      assert cases["removable"] == "yes"
      # every run's temporary folder gone
      assert cases["temp_left"] == "0"

      assert cases["short_commit"] ==
               "exit 2 | unpacked=no folder=no | usage: fetch_release.sh VERSION FOLDER COMMIT"

      # the commit it was built from, kept with it, readable by all
      assert cases["commit_file"] == "1111111111111111111111111111111111111111 644"
      # (round E9) COMMIT readable by all whatever the umask; another processor refused
      assert cases["commit_strict"] == "644"

      assert cases["arm_server"] =~
               "exit 1 | unpacked=no folder=no | fetch: releases are built for x86-64 (amd64) servers — this one is aarch64"

      # (round E10) refused BEFORE any download; the logger itself works
      assert cases["curl_before_refusals"] == "0"
      assert cases["curl_good"] == "2"
      assert cases["good_logged"] =~ "exit 0 | unpacked=yes"

      for c <- ~w(arm_logged no_key_logged no_minisign_logged),
          do: assert(cases[c] =~ "exit 1 | unpacked=no folder=no | fetch: ")

      # (round E10) a folder appearing while it downloads: not replaced
      assert cases["appeared"] =~ "exit 1 | unpacked=no folder=yes | fetch: "
      assert cases["appeared"] =~ "dest-appeared appeared meanwhile — not installed"
      assert cases["appeared_after"] == "0"
      # (round E11) any processor but x86-64 refused; x86-64 let through
      assert cases["riscv_server"] =~
               "exit 1 | unpacked=no folder=no | fetch: releases are built for x86-64 (amd64) servers — this one is riscv64"

      assert cases["x86_server"] =~
               "exit 0 | unpacked=yes folder=yes | fetch: Hood Ride 2026.12.16"

      # (round E13) the next step said
      assert cases["missing"] =~
               "|  Is version 2026.12.9 on https://github.com/hoodride/hoodride/releases yet (a version's tag comes before its release)? If it is: check this server's connection, then run the same command again."

      assert cases["tampered"] =~
               "|  Run the same command again (a download damaged on the way looks the same). If it says this again: don't install it — report it (SECURITY.md)."

      # (round E14) another run's FOLDER.part, made meanwhile: not taken over, not removed
      assert cases["part_appeared"] =~
               "exit 1 | unpacked=no folder=yes | fetch: "

      assert cases["part_appeared"] =~
               "appeared meanwhile — not installed; run the same command again"

      assert String.trim(cases["part_appeared_after"]) == "theirs marker"

      # (round E14) the next step said
      assert cases["not_hoodride"] =~
               "|  Signed with the project's key, yet not this version's release — don't install it: report it (SECURITY.md)."

      # (round E15 — facts, not reasons) a FOLDER.part that can't be made: mkdir's own reason
      assert cases["part_unmakeable"] =~
               ~r/^exit 1 \| unpacked=no folder=no \| fetch: couldn't make .*locked\/rel\.part — not installed: cannot create directory .*: Permission denied$/

      # (round E16) after its rename, FOLDER.part is no longer its own: another
      # run's made then is left alone
      assert cases["after_rename"] =~ "exit 0 | unpacked=yes folder=yes"
      assert cases["after_rename_part"] == "theirs"

      # (wizard part 2) "signed" — the updater's: the commit the signature
      # names, kept; the version in RELEASE (deploy.sh VERSION's too); the
      # step said when asked (HOODRIDE_STEPS)
      assert cases["signed_good"] ==
               "exit 0 | unpacked=yes folder=yes | ::step verify|fetch: Hood Ride 2026.12.20, signed with the project's key"

      assert cases["signed_files"] ==
               "1111111111111111111111111111111111111111 2026.12.20 644"

      assert cases["release_file"] == "2026.12.0"
      # …still this version, this file, a whole commit — and the whole line
      for name <- ~w(signed_other_version signed_other_file signed_short_commit signed_pattern
                     signed_extra) do
        assert cases[name] =~ "exit 1 | unpacked=no folder=no | fetch: ",
               "#{name}: #{cases[name]}"

        assert cases[name] =~ "was signed for something else", "#{name}: #{cases[name]}"
      end

      assert cases["signed_other_key"] =~
               "exit 1 | unpacked=no folder=no | fetch: hoodride-2026.12.27.tar.gz isn't signed with the project's key"

      # a RELEASE that came in the download: replaced, never written through
      assert cases["release_link"] =~ "exit 0 | unpacked=yes"
      assert cases["release_link_file"] == "2026.12.28"
      assert map_size(cases) == 65, out
    end

    # (wizard part 2) the updater RUN, every way an update can go — each
    # case's whole answer: the status it leaves (state, step, versions), the
    # request file used up, and what it said (test/deploy/update_cases.sh)
    test "update.sh: the newest release, step by step — switched back once, else said" do
      {cases, out} = linux_cases("update_cases.sh")

      expected = %{
        {"newest",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"newest_fetched", "0"},
        {"older_on_github",
         "exit 0 | state=newest step=check from=2026.12.5 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.5|update: 2026.12.5 is the newest version"},
        {"ten_after_nine",
         "exit 0 | state=done step=health from=2026.12.9 to=2026.12.10 | request=gone | update: finding the newest version|update: running 2026.12.9|update: downloading 2026.12.10|update: checking its signature|fetch: Hood Ride 2026.12.10, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.10|update: copying the database|copying...|update: database changes|update: starting 2026.12.10|update: checking it answers|live: X|update: 2026.12.10 is live"},
        {"good",
         "exit 0 | state=done step=health from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|copying...|update: database changes|update: starting 2026.12.1|update: checking it answers|live: X|update: 2026.12.1 is live"},
        {"good_fetch", "2026.12.1 R/state/work/release signed"},
        {"good_root_modes", "755 755 "},
        {"good_setup", "setup ran as root for ADMIN fd8=closed"},
        {"good_deploy", "--from 2026.12.1 W/release steps=1 "},
        {"good_as",
         "as admin: timeout 5|as admin: timeout 5|as admin: timeout 5|as admin: env HOODRIDE_STEPS=1|"},
        {"good_work_left", "no"},
        {"good_status_mode", "644 0"},
        {"switched_back",
         "exit 1 | state=switched_back step=health from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|update: database changes|update: starting 2026.12.1|update: checking it answers|switched back: X|update: 2026.12.1 didn't answer. Switched back to 2026.12.0."},
        {"down",
         "exit 1 | state=down step=health from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|update: database changes|update: starting 2026.12.1|update: checking it answers|update: 2026.12.1 didn't answer. Switched back to 2026.12.0, which didn't answer."},
        {"changed_meanwhile",
         "exit 1 | state=interrupted step=health from=2026.12.0 to=2026.12.1 copy=20261225-000005 orig=20261225-000005 2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|database copied: /c/20261225-000005 (2 file(s))|update: database changes|update: starting 2026.12.1|update: checking it answers|update: the release in place was changed meanwhile (above) — nothing switched back. Which one the app's next start runs: readlink -f /opt/hoodride/current|update: if the app doesn't answer, the database from before: copy 20261225-000005, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"changes_failed",
         "exit 1 | state=switched_back step=changes from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|update: database changes|the new release's database changes failed|update: 2026.12.1's database changes failed. Switched back to 2026.12.0."},
        {"unchanged",
         "exit 1 | state=failed step=copy from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|couldn't copy the database|update: nothing switched, 2026.12.0 still in place — the app doesn't answer (SELF_HOSTING.md: If an update was stopped part way)"},
        {"deploy_stopped",
         "exit 1 | state=failed step=install from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|deploy: the tunnel's settings aren't this version's|update: nothing switched, 2026.12.0 still in place — the app doesn't answer (SELF_HOSTING.md: If an update was stopped part way)|update: to finish by hand: cd ~/hoodride && git fetch --tags && git checkout v2026.12.1 && sudo bash deploy/setup.sh, then sudo hoodride-update (a command named above is in the update's own copy, removed when it ends: run it from ~/hoodride)"},
        {"spoofed",
         "exit 0 | state=done step=health from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|update: checking it answers|update: 2026.12.1 is live"},
        {"fetch_download",
         "exit 1 | state=failed step=download from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|fetch: couldn't download"},
        {"fetch_verify",
         "exit 1 | state=failed step=verify from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: isn't signed with the project's key"},
        {"fetch_verify_setup", "no"},
        {"setup_failed",
         "exit 1 | state=failed step=settings from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: failed|update: the system settings step failed (above) — to finish by hand: cd ~/hoodride && git fetch --tags && git checkout v2026.12.1 && sudo bash deploy/setup.sh, then sudo hoodride-update (a command named above is in the update's own copy, removed when it ends: run it from ~/hoodride)"},
        {"setup_failed_deploy", "no"},
        {"github_unreachable",
         "exit 1 | state=failed step=check from=2026.12.0 to= | request=gone | update: finding the newest version|update: running 2026.12.0|update: couldn't ask GitHub for the newest version: curl: (37) Couldn't open file R/nothing-there.json"},
        {"github_junk",
         "exit 1 | state=failed step=check from=2026.12.0 to= | request=gone | update: finding the newest version|update: running 2026.12.0|update: GitHub's answer named no version"},
        {"github_odd_version",
         "exit 1 | state=failed step=check from=2026.12.0 to= | request=gone | update: finding the newest version|update: running 2026.12.0|update: GitHub's answer named no version"},
        {"github_no_v",
         "exit 1 | state=failed step=check from=2026.12.0 to= | request=gone | update: finding the newest version|update: running 2026.12.0|update: GitHub's answer named no version"},
        {"github_long_version",
         "exit 1 | state=failed step=check from=2026.12.0 to= | request=gone | update: finding the newest version|update: running 2026.12.0|update: GitHub's answer named no version"},
        {"github_too_big",
         "exit 1 | state=failed step=check from=2026.12.0 to= | request=gone | update: finding the newest version|update: running 2026.12.0|update: couldn't ask GitHub for the newest version: curl: (63) Exceeded the maximum allowed file size (1048576) with 1048576 bytes"},
        {"github_http",
         "exit 1 | state=failed step=check from=2026.12.0 to= | request=gone | update: finding the newest version|update: running 2026.12.0|update: couldn't ask GitHub for the newest version: curl: (1) Protocol \"http\" not supported or disabled in libcurl"},
        {"built_here",
         "exit 1 | state=built_here step=check from=2026.12.0 to= | request=gone | update: finding the newest version|update: the running version wasn't installed from a release (built on this server, or installed before updates) — update it as you installed it: deploy/deploy.sh (SELF_HOSTING.md)"},
        {"release_mismatch",
         "exit 1 | state=built_here step=check from=2026.12.0 to= | request=gone | update: finding the newest version|update: the running version wasn't installed from a release (built on this server, or installed before updates) — update it as you installed it: deploy/deploy.sh (SELF_HOSTING.md)"},
        {"no_release_file",
         "exit 1 | state=built_here step=check from=2026.12.0 to= | request=gone | update: finding the newest version|update: the running version wasn't installed from a release (built on this server, or installed before updates) — update it as you installed it: deploy/deploy.sh (SELF_HOSTING.md)"},
        {"start_data_link",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"start_data_link_as", "2"},
        {"release_link",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"request_link",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"request_link_target", "keep"},
        {"no_admin",
         "exit 1 | state=failed step=check from= to= | request=gone | update: finding the newest version|update: R/app/releases isn't a folder of the admin's (setup.sh makes it theirs; never a link)"},
        {"no_admin_unknown",
         "exit 1 | state=failed step=check from= to= | request=gone | update: finding the newest version|update: R/app/releases isn't a folder of the admin's (setup.sh makes it theirs; never a link)"},
        {"unexpected",
         "exit 1 | state=failed step=check from= to= | request=gone | update: finding the newest version|rm: cannot remove 'R/state/work/stuck/inner': Permission denied"},
        {"follow_good",
         "exit 0 | state=done step=health from=2026.12.0 to=2026.12.1 | request=gone |   finding the newest version|  downloading 2026.12.1|  checking its signature|  system settings|  installing 2026.12.1|  copying the database|  database changes|  starting 2026.12.1|  checking it answers|updated: 2026.12.1 is live"},
        {"follow_systemctl", "start --no-block hoodride-update.service"},
        {"follow_newest",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone |   finding the newest version|2026.12.0 is the newest version"},
        {"follow_switched_back",
         "exit 1 | state=switched_back step=health from=2026.12.0 to=2026.12.1 | request=gone |   finding the newest version|  downloading 2026.12.1|  checking its signature|  system settings|  installing 2026.12.1|  copying the database|  database changes|  starting 2026.12.1|  checking it answers|2026.12.1 didn't answer. Switched back to 2026.12.0. (journalctl -u hoodride-update)"},
        {"follow_never_started",
         "exit 1 | | request=left | update: it didn't start — see: systemctl status hoodride-update"},
        {"follow_never_started_orig",
         "exit 1 | state=failed step=download from=2026.12.0 to=2026.12.1 orig=20261225-000001 2026.12.0 | request=left | update: it didn't start — see: systemctl status hoodride-update|update: if the app doesn't answer, the database from before: copy 20261225-000001, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"usage", "exit 2 | | request=left | usage: sudo hoodride-update"},
        {"releases_link",
         "exit 1 | state=failed step=check from= to= | request=gone | update: finding the newest version|update: R/app/releases isn't a folder of the admin's (setup.sh makes it theirs; never a link)"},
        {"app_link",
         "exit 1 | state=failed step=check from= to= | request=gone | update: finding the newest version|update: R/app/releases isn't a folder of the admin's (setup.sh makes it theirs; never a link)"},
        {"start_data_fifo",
         "exit 1 | state=built_here step=check from= to= | request=gone | update: finding the newest version|update: the running version wasn't installed from a release (built on this server, or installed before updates) — update it as you installed it: deploy/deploy.sh (SELF_HOSTING.md)"},
        {"start_data_fifo_secs", "1"},
        {"start_data_junk",
         "exit 1 | state=built_here step=check from= to= | request=gone | update: finding the newest version|update: the running version wasn't installed from a release (built on this server, or installed before updates) — update it as you installed it: deploy/deploy.sh (SELF_HOSTING.md)"},
        {"request_dir",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"request_stuck",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=left | update: finding the newest version|rm: cannot remove 'R/req/locked/x': Permission denied|update: the request couldn't be removed — going on|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"deploy_locked",
         "exit 1 | state=failed step=settings from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|update: a deploy is running (deploy/deploy.sh) — nothing changed; update again once it's done"},
        {"deploy_locked_setup", "no"},
        {"term_ignored",
         "exit 0 | state=done step=health from=2026.12.0 to=2026.12.1 | update: 2026.12.1 is live"},
        {"hup_ignored",
         "exit 0 | state=done step=health from=2026.12.0 to=2026.12.1 | update: 2026.12.1 is live"},
        {"int_ignored",
         "exit 0 | state=done step=health from=2026.12.0 to=2026.12.1 | update: 2026.12.1 is live"},
        {"stopped_running",
         "exit 0 | state=interrupted step=copy from=2026.12.0 to=2026.12.1 | request=left | "},
        {"stopped_running_mode", "644 0"},
        {"stopped_done",
         "exit 0 | state=done step=health from=2026.12.0 to=2026.12.1 | request=left | "},
        {"boot_named",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"boot_line", "boot=aaaa-1111"},
        {"said_stopped_interrupted_changes_20261225120000",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-120000 2026.12.0 | request=gone | update: the update before this one was stopped at: database changes (from 2026.12.0 to 2026.12.1); its database copy: 20261225-120000|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-120000, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"said_stopped_interrupted_health_20261225120000",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-120000 2026.12.0 | request=gone | update: the update before this one was stopped at: checking it answers (from 2026.12.0 to 2026.12.1); its database copy: 20261225-120000|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-120000, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"said_stopped_running_download_",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: the update before this one was stopped at: downloading 2026.12.1 (from 2026.12.0 to 2026.12.1)|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"said_stopped_interrupted_copy_",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: the update before this one was stopped at: copying the database (from 2026.12.0 to 2026.12.1)|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"said_stopped_done_health_20261225120000",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"said_stopped_failed_changes_20261225120000",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"said_stopped_interrupted_bogus_20261225120000",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"said_stopped_interrupted_changes_x",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: the update before this one was stopped at: database changes (from 2026.12.0 to 2026.12.1)|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"said_stopped_interrupted_changes_20261225120000x",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: the update before this one was stopped at: database changes (from 2026.12.0 to 2026.12.1)|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"said_stopped_junk_versions",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: the update before this one was stopped at: starting ? (from ? to ?); its database copy: 20261225-120000|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"copy_kept",
         "exit 0 | state=done step=health from=2026.12.0 to=2026.12.1 copy=20261225-000001 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|database copied: /var/lib/hoodride-copies/20261225-000001 (2 file(s))|update: database changes|update: starting 2026.12.1|update: checking it answers|update: 2026.12.1 is live"},
        {"copy_kept_line", "copy=20261225-000001"},
        {"copy_junk",
         "exit 0 | state=done step=health from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|database copied: /x/../../etc (2 file(s))|update: database changes|update: starting 2026.12.1|update: checking it answers|update: 2026.12.1 is live"},
        {"copy_junk_line", "0"},
        {"copy_more",
         "exit 0 | state=done step=health from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|database copied: /var/lib/hoodride-copies/20261225-000001x (2 file(s))|update: database changes|update: starting 2026.12.1|update: checking it answers|update: 2026.12.1 is live"},
        {"copy_more_line", "0"},
        {"copy_then_cut",
         "exit 1 | state=failed step=changes from=2026.12.0 to=2026.12.1 copy=20261225-000002 orig=20261225-000002 2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|database copied: /var/lib/hoodride-copies/20261225-000002 (2 file(s))|update: database changes|update: nothing switched, 2026.12.0 still in place — the app doesn't answer (SELF_HOSTING.md: If an update was stopped part way)|update: if the app doesn't answer, the database from before: copy 20261225-000002, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"copy_then_cut_next",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-000002 2026.12.0 | request=gone | update: the update before this one was stopped at: database changes (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000002|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-000002, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"copy_then_kill_stopped",
         "exit 0 | state=interrupted step=copy from=2026.12.0 to=2026.12.1 copy=20261225-000003 | request=gone | "},
        {"copy_then_kill_next",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-000003 2026.12.0 | request=gone | update: the update before this one was stopped at: copying the database (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000003|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-000003, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"copy_then_power_cut",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-000004 2026.12.0 | request=gone | update: the update before this one was stopped at: copying the database (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000004|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-000004, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_two_stops",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-000001 2026.12.0 | request=gone | update: the update before this one was stopped at: downloading 2026.12.1 (from 2026.12.0 to 2026.12.1)|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-000001, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_carried_failed",
         "exit 1 | state=failed step=download from=2026.12.0 to=2026.12.1 orig=20261225-000001 2026.12.0 | request=gone | update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|fetch: couldn't download|update: if the app doesn't answer, the database from before: copy 20261225-000001, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_first_kept",
         "exit 1 | state=down step=health from=2026.12.0 to=2026.12.1 copy=20261225-000005 orig=20261225-000001 2026.12.0 | request=gone | update: the update before this one was stopped at: database changes (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000001|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|database copied: /c/20261225-000005 (2 file(s))|update: database changes|update: starting 2026.12.1|update: checking it answers|update: 2026.12.1 didn't answer. Switched back to 2026.12.0, which didn't answer.|update: if the app doesn't answer, the database from before: copy 20261225-000001, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_first_kept_mark", "kept"},
        {"orig_own_put_back",
         "exit 1 | state=switched_back step=health from=2026.12.0 to=2026.12.1 copy=20261225-000006 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|database copied: /c/20261225-000006 (2 file(s))|update: database changes|update: starting 2026.12.1|update: checking it answers|update: 2026.12.1 didn't answer. Switched back to 2026.12.0."},
        {"orig_own_left",
         "exit 1 | state=left_stopped step=health from=2026.12.0 to=2026.12.1 copy=20261225-000007 orig=20261225-000007 2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|database copied: /c/20261225-000007 (2 file(s))|update: database changes|update: starting 2026.12.1|update: checking it answers|update: 2026.12.1 didn't answer. The app was left stopped.|update: if the app doesn't answer, the database from before: copy 20261225-000007, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_live_gone",
         "exit 0 | state=done step=health from=2026.12.0 to=2026.12.1 copy=20261225-000008 | request=gone | update: the update before this one was stopped at: database changes (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000001|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|database copied: /c/20261225-000008 (2 file(s))|update: database changes|update: starting 2026.12.1|update: checking it answers|update: 2026.12.1 is live"},
        {"orig_live_gone_mark", "gone"},
        {"orig_junk_2026122500000199",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"orig_junk_x2026120",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"orig_junk_20261225000001x2026120",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"orig_junk_202612250000012026120x",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"orig_blessed",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: the update before this one was stopped at: checking it answers (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000001|update: checking the app answers|update: the app answers — nothing from an earlier update to put back|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"orig_blessed_mark", "gone"},
        {"orig_blessed_lock", "0"},
        {"orig_not_answering",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-000001 2026.12.0 | request=gone | update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-000001, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_starting_answers",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: checking the app answers|update: the app answers — nothing from an earlier update to put back|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"orig_starting_answers_tries", "3"},
        {"orig_starting_never",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-000001 2026.12.0 | request=gone | update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-000001, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_starting_never_tries", "30"},
        {"orig_stopped_once",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-000001 2026.12.0 | request=gone | update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-000001, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_stopped_once_tries", "1"},
        {"orig_booting_answers",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: checking the app answers|update: the app answers — nothing from an earlier update to put back|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"orig_booting_answers_tries", "3"},
        {"orig_booting_answers_spaced", "yes"},
        {"orig_asked_after_status",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: checking the app answers|update: the app answers — nothing from an earlier update to put back|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"orig_asked_after_status_saw", "running "},
        {"orig_asked_after_status_written", "(none)"},
        {"orig_settled_dropped",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"orig_gone_dropped",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"orig_cut_settled",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: the update before this one was stopped at: database changes (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000002|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"follow_never_started_settled",
         "exit 1 | state=failed step=download from=2026.12.0 to=2026.12.1 orig=20261225-000001 2026.12.0 | request=left | update: it didn't start — see: systemctl status hoodride-update"},
        {"started_settles",
         "exit 0 | state=interrupted step=changes from=2026.12.0 to=2026.12.1 copy=20261225-000001 | request=left | update: the app answers — copy 20261225-000001 settled"},
        {"started_settles_mark", "gone"},
        {"started_settles_mode", "644 0"},
        {"started_settles_lock", "0"},
        {"started_then_down",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: the update before this one was stopped at: database changes (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000001|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"started_cut_copy",
         "exit 0 | state=interrupted step=changes from=2026.12.0 to=2026.12.1 copy=20261225-000002 | request=left | update: the app answers — copy 20261225-000002 settled"},
        {"started_cut_copy_mark", "gone"},
        {"started_not_answering",
         "exit 0 | state=interrupted step=changes from=2026.12.0 to=2026.12.1 copy=20261225-000001 orig=20261225-000001 2026.12.0 | request=left | update: stopped before copy 20261225-000001 was settled — kept (SELF_HOSTING.md: If an update was stopped part way)"},
        {"started_not_answering_mark", "kept"},
        {"started_nothing",
         "exit 0 | state=done step=health from=2026.12.0 to=2026.12.1 copy=20261225-000003 | request=left | "},
        {"started_nothing_asked", "0"},
        {"started_no_status", "exit 0 | | request=left | "},
        {"started_waits",
         "exit 0 | state=interrupted step=changes from=2026.12.0 to=2026.12.1 copy=20261225-000001 | request=left | update: the app answers — copy 20261225-000001 settled"},
        {"started_waits_waited", "1"},
        {"started_waits_newer",
         "exit 0 | state=interrupted step=changes from=2026.12.0 to=2026.12.1 copy=20261225-000002 | request=left | update: the app answers — copy 20261225-000002 settled"},
        {"started_waits_newer_marks", "000001=kept 000002=gone"},
        {"started_slow",
         "exit 0 | state=interrupted step=changes from=2026.12.0 to=2026.12.1 copy=20261225-000001 | request=left | update: the app answers — copy 20261225-000001 settled"},
        {"started_slow_tries", "32"},
        {"started_then_stopped",
         "exit 0 | state=interrupted step=health from=2026.12.0 to=2026.12.1 copy=20261225-000002 | request=left | "},
        {"started_then_stopped_verify",
         "update: the app answers — copy 20261225-000002 settled|"},
        {"started_then_run",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: the update before this one was stopped at: database changes (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000001|update: checking the app answers|update: the app answers — nothing from an earlier update to put back|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"started_then_run_verify", "update: the status changed meanwhile — judged again|"},
        {"started_during_switched_back",
         "exit 1 | state=down step=health from=2026.12.0 to=2026.12.1 copy=20261225-000005 orig=20261225-000001 2026.12.0 | request=gone | update: the update before this one was stopped at: database changes (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000001|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|database copied: /c/20261225-000005 (2 file(s))|update: database changes|update: starting 2026.12.1|update: checking it answers|update: 2026.12.1 didn't answer. Switched back to 2026.12.0, which didn't answer.|update: if the app doesn't answer, the database from before: copy 20261225-000001, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"started_during_switched_back_verify",
         "update: the app answers — copy 20261225-000001 settled|"},
        {"started_during_switched_back_after", "orig= mark=gone"},
        {"started_run_while_asked",
         "exit 0 | state=interrupted step=changes from=2026.12.0 to=2026.12.1 copy=20261225-000002 | request=left | update: the status changed meanwhile — judged again|update: the app answers — copy 20261225-000002 settled"},
        {"started_run_while_asked_marks", "000001=kept 000002=gone"},
        {"started_settled_by_hand",
         "exit 0 | state=interrupted step=changes from=2026.12.0 to=2026.12.1 copy=20261225-000001 orig=20261225-000001 2026.12.0 | request=left | update: copy 20261225-000001 was put back or settled meanwhile — judged again"},
        {"started_settled_by_hand_own",
         "exit 0 | state=interrupted step=health from=2026.12.0 to=2026.12.1 copy=20261225-000002 | request=left | update: copy 20261225-000001 was put back or settled meanwhile — judged again|update: the app answers — copy 20261225-000002 settled"},
        {"started_settled_by_hand_own_marks", "000001=gone 000002=gone"},
        {"started_orig_and_own",
         "exit 0 | state=interrupted step=health from=2026.12.0 to=2026.12.1 copy=20261225-000002 | request=left | update: the app answers — copies 20261225-000001 and 20261225-000002 settled"},
        {"started_orig_and_own_marks", "000001=gone 000002=gone"},
        {"started_slow_past_300",
         "exit 0 | state=interrupted step=changes from=2026.12.0 to=2026.12.1 copy=20261225-000001 | request=left | update: the app answers — copy 20261225-000001 settled"},
        {"started_slow_past_300_mark", "gone asks=302 every1s=299 every10s=2"},
        {"started_stopped_while_asked",
         "exit 0 | state=interrupted step=changes from=2026.12.0 to=2026.12.1 copy=20261225-000001 orig=20261225-000001 2026.12.0 | request=left | update: stopped before copy 20261225-000001 was settled — kept (SELF_HOSTING.md: If an update was stopped part way)"},
        {"started_stopped_while_asked_mark", "kept asks=3"},
        {"started_stopped_after_settle",
         "exit 0 | state=interrupted step=changes from=2026.12.0 to=2026.12.1 copy=20261225-000001 | request=left | update: the app answers — copy 20261225-000001 settled"},
        {"started_stopped_after_settle_mark", "gone flocks=5"},
        {"started_stopped_before_settle",
         "exit 0 | state=interrupted step=changes from=2026.12.0 to=2026.12.1 copy=20261225-000001 orig=20261225-000001 2026.12.0 | request=left | update: stopped before copy 20261225-000001 was settled — kept (SELF_HOSTING.md: If an update was stopped part way)"},
        {"started_stopped_before_settle_mark", "kept flocks=3"},
        {"started_deploy_running",
         "exit 0 | state=interrupted step=changes from=2026.12.0 to=2026.12.1 copy=20261225-000001 orig=20261225-000001 2026.12.0 | request=left | update: stopped before copy 20261225-000001 was settled — kept (SELF_HOSTING.md: If an update was stopped part way)"},
        {"started_deploy_running_mark", "kept asks=2"},
        {"started_deploy_free",
         "exit 0 | state=interrupted step=changes from=2026.12.0 to=2026.12.1 copy=20261225-000001 | request=left | update: the app answers — copy 20261225-000001 settled"},
        {"started_deploy_free_mark", "gone"},
        {"killed_at_copy",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=TAG 2026.12.0 | request=gone | update: the update before this one was stopped at: copying the database (from 2026.12.0 to 2026.12.1); its database copy: TAG|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy TAG, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"killed_at_copy_named", "mine=1 later=0 carried=1"},
        {"cut_mid_copy",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: the update before this one was stopped at: copying the database (from 2026.12.0 to 2026.12.1)|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"cut_mid_copy_named", "0"},
        {"copy_refused_unnamed",
         "exit 1 | state=failed step=copy from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|couldn't copy the database|update: nothing switched, 2026.12.0 still in place — the app doesn't answer (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_asked_step",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-000001 2026.12.0 | request=gone | update: the update before this one was stopped at: checking it answers (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000001|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-000001, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_asked_step_at", "answers asks=30"},
        {"started_deploy_fifo",
         "exit 0 | state=interrupted step=changes from=2026.12.0 to=2026.12.1 copy=20261225-000001 | request=left | update: the app answers — copy 20261225-000001 settled"},
        {"started_deploy_fifo_mark", "gone"},
        {"started_no_admin",
         "exit 0 | state=interrupted step=changes from=2026.12.0 to=2026.12.1 copy=20261225-000001 | request=left | update: the app answers — copy 20261225-000001 settled"},
        {"started_no_admin_mark", "gone"},
        {"started_stopped_in_deploy",
         "exit 0 | state=interrupted step=changes from=2026.12.0 to=2026.12.1 copy=20261225-000001 orig=20261225-000001 2026.12.0 | request=left | update: stopped before copy 20261225-000001 was settled — kept (SELF_HOSTING.md: If an update was stopped part way)"},
        {"started_stopped_in_deploy_mark", "kept"},
        {"switch_killed_at_start",
         "exit 1 | state=interrupted step=start from=2026.12.0 to=2026.12.1 copy=20261225-000004 orig=20261225-000004 2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|update: database changes|update: starting 2026.12.1|update: the switch to 2026.12.1 was cut off — the app doesn't answer (SELF_HOSTING.md: If an update was stopped part way). Which version is in place: readlink -f /opt/hoodride/current|update: if the app doesn't answer, the database from before: copy 20261225-000004, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"switch_killed_at_health",
         "exit 1 | state=interrupted step=health from=2026.12.0 to=2026.12.1 copy=20261225-000004 orig=20261225-000004 2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|update: database changes|update: starting 2026.12.1|update: checking it answers|update: the switch to 2026.12.1 was cut off — the app doesn't answer (SELF_HOSTING.md: If an update was stopped part way). Which version is in place: readlink -f /opt/hoodride/current|update: if the app doesn't answer, the database from before: copy 20261225-000004, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"unchanged_answers",
         "exit 1 | state=failed step=copy from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|couldn't copy the database|update: nothing switched, 2026.12.0 still in place — the app answers"},
        {"started_stopped_after_one",
         "exit 0 | state=interrupted step=health from=2026.12.0 to=2026.12.1 copy=20261225-000002 | request=left | update: the app answers — copies 20261225-000001 and 20261225-000002 settled"},
        {"started_stopped_after_one_marks", "000001=gone 000002=gone"},
        {"started_marks_interrupted",
         "exit 0 | state=interrupted step=download from=2026.12.0 to=2026.12.1 | request=left | "},
        {"started_marks_interrupted_work", "gone"},
        {"orig_stale_dropped",
         "exit 1 | state=down step=health from=2026.12.0 to=2026.12.1 copy=20261225-000009 | request=gone | update: checking the app answers|update: the app answers — nothing from an earlier update to put back|update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|database copied: /c/20261225-000009 (2 file(s))|update: database changes|update: starting 2026.12.1|update: checking it answers|update: 2026.12.1 didn't answer. Switched back to 2026.12.0, which didn't answer."},
        {"orig_stale_own",
         "exit 1 | state=left_stopped step=health from=2026.12.0 to=2026.12.1 copy=20261225-000010 orig=20261225-000010 2026.12.0 | request=gone | update: checking the app answers|update: the app answers — nothing from an earlier update to put back|update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|database copied: /c/20261225-000010 (2 file(s))|update: database changes|update: starting 2026.12.1|update: checking it answers|update: 2026.12.1 didn't answer. The app was left stopped.|update: if the app doesn't answer, the database from before: copy 20261225-000010, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_cut_interrupted_copy",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-000002 2026.12.0 | request=gone | update: the update before this one was stopped at: copying the database (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000002|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-000002, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_cut_interrupted_changes",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-000002 2026.12.0 | request=gone | update: the update before this one was stopped at: database changes (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000002|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-000002, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_cut_interrupted_start",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-000002 2026.12.0 | request=gone | update: the update before this one was stopped at: starting 2026.12.1 (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000002|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-000002, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_cut_interrupted_health",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-000002 2026.12.0 | request=gone | update: the update before this one was stopped at: checking it answers (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000002|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-000002, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_cut_running_copy",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-000002 2026.12.0 | request=gone | update: the update before this one was stopped at: copying the database (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000002|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-000002, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_cut_running_changes",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-000002 2026.12.0 | request=gone | update: the update before this one was stopped at: database changes (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000002|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-000002, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_cut_running_start",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-000002 2026.12.0 | request=gone | update: the update before this one was stopped at: starting 2026.12.1 (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000002|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-000002, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_cut_running_health",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-000002 2026.12.0 | request=gone | update: the update before this one was stopped at: checking it answers (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000002|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-000002, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_cut_earlier_kept",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-000001 2026.12.0 | request=gone | update: the update before this one was stopped at: database changes (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000002|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-000001, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_own_not_stopped",
         "exit 1 | state=not_stopped step=health from=2026.12.0 to=2026.12.1 copy=20261225-000011 orig=20261225-000011 2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|database copied: /c/20261225-000011 (2 file(s))|update: database changes|update: starting 2026.12.1|update: checking it answers|update: 2026.12.1 didn't answer. The app couldn't be stopped, so nothing was switched back.|update: if the app doesn't answer, the database from before: copy 20261225-000011, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_changes_running",
         "exit 1 | state=failed step=install from=2026.12.0 to=2026.12.1 orig=20261225-000001 2026.12.0 | request=gone | update: the update before this one was stopped at: database changes (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000001|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: nothing switched — database changes left running from an earlier update couldn't be stopped: journalctl -u hoodride-migrate|update: if the app doesn't answer, the database from before: copy 20261225-000001, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"orig_junk_lead_x202612250000012026120",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"orig_junk_lead_202612250000012026120",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"follow_orig_junk",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone |   finding the newest version|2026.12.0 is the newest version"},
        {"follow_orig_asks",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: the update before this one was stopped at: database changes (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000001|  checking the app answers|  finding the newest version|2026.12.0 is the newest version"},
        {"follow_orig",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 orig=20261225-000001 2026.12.0 | request=gone | update: the update before this one was stopped at: database changes (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000001|  finding the newest version|2026.12.0 is the newest version|update: if the app doesn't answer, the database from before: copy 20261225-000001, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"follow_already_running",
         "exit 0 | state=done step=health from=2026.12.0 to=2026.12.1 | request=left | update: one is already running — following it|  finding the newest version|  downloading 2026.12.1|  checking its signature|  system settings|  installing 2026.12.1|  copying the database|  database changes|  starting 2026.12.1|  checking it answers|updated: 2026.12.1 is live"},
        {"follow_already_running_started", "0"},
        {"follow_earlier_boot",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: the update before this one was stopped at: copying the database (from 2026.12.0 to 2026.12.1)|  finding the newest version|2026.12.0 is the newest version"},
        {"follow_other_run",
         "exit 1 | state=newest step=check from=2026.12.1 to=2026.12.1 orig=20261225-000001 2026.12.0 | request=left | update: one is already running — following it|  finding the newest version|  downloading 2026.12.1|  checking its signature|  system settings|  installing 2026.12.1|  copying the database|update: the update followed ended and another began — see: journalctl -u hoodride-update|update: if the app doesn't answer, the database from before: copy 20261225-000001, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"follow_other_settled",
         "exit 1 | state=newest step=check from=2026.12.1 to=2026.12.1 orig=20261225-000001 2026.12.0 | request=left | update: one is already running — following it|  finding the newest version|  downloading 2026.12.1|  checking its signature|  system settings|  installing 2026.12.1|  copying the database|update: the update followed ended and another began — see: journalctl -u hoodride-update"},
        {"follow_end_kept",
         "exit 1 | state=failed step=download from=2026.12.0 to=2026.12.1 orig=20261225-000001 2026.12.0 | request=left | update: one is already running — following it|  finding the newest version|  downloading 2026.12.1|  checking its signature|  system settings|  installing 2026.12.1|  copying the database|not updated (journalctl -u hoodride-update)|update: if the app doesn't answer, the database from before: copy 20261225-000001, of version 2026.12.0 (SELF_HOSTING.md: If an update was stopped part way)"},
        {"follow_end_settled",
         "exit 1 | state=failed step=download from=2026.12.0 to=2026.12.1 orig=20261225-000001 2026.12.0 | request=left | update: one is already running — following it|  finding the newest version|  downloading 2026.12.1|  checking its signature|  system settings|  installing 2026.12.1|  copying the database|not updated (journalctl -u hoodride-update)"},
        {"follow_read_race",
         "exit 1 | state=newest step=check from=2026.12.7 to=2026.12.7 | request=left | update: one is already running — following it|  finding the newest version|  downloading 2026.12.1|  checking its signature|  system settings|  installing 2026.12.1|  copying the database|update: the update followed ended and another began — see: journalctl -u hoodride-update"},
        {"follow_start_race",
         "exit 0 | state=done step=health from=2026.12.0 to=2026.12.1 | request=left |   finding the newest version|  downloading 2026.12.1|  checking its signature|  system settings|  installing 2026.12.1|  copying the database|  database changes|  starting 2026.12.1|  checking it answers|updated: 2026.12.1 is live"},
        {"follow_end_race",
         "exit 1 | state=switched_back step=health from=2026.12.7 to=2026.12.8 | request=left | update: one is already running — following it|  finding the newest version|  downloading 2026.12.1|  checking its signature|  system settings|  installing 2026.12.1|  copying the database|  database changes|  starting 2026.12.1|  checking it answers|2026.12.1 didn't answer. Switched back to 2026.12.0. (journalctl -u hoodride-update)"},
        {"follow_end_down",
         "exit 1 | state=down step=health from=2026.12.0 to=2026.12.1 | request=left | update: one is already running — following it|  finding the newest version|  downloading 2026.12.1|  checking its signature|  system settings|  installing 2026.12.1|  copying the database|  database changes|  starting 2026.12.1|  checking it answers|2026.12.1 didn't answer. Switched back to 2026.12.0, which didn't answer. (journalctl -u hoodride-update)"},
        {"follow_end_built_here",
         "exit 1 | state=built_here step=health from=2026.12.0 to=2026.12.1 | request=left | update: one is already running — following it|  finding the newest version|  downloading 2026.12.1|  checking its signature|  system settings|  installing 2026.12.1|  copying the database|  database changes|  starting 2026.12.1|  checking it answers|not updated: the running version wasn't installed from a release — use deploy/deploy.sh"},
        {"follow_end_interrupted",
         "exit 1 | state=interrupted step=health from=2026.12.0 to=2026.12.1 | request=left | update: one is already running — following it|  finding the newest version|  downloading 2026.12.1|  checking its signature|  system settings|  installing 2026.12.1|  copying the database|  database changes|  starting 2026.12.1|  checking it answers|the update was stopped part way — see: journalctl -u hoodride-update and journalctl -u hoodride"},
        {"follow_end_failed",
         "exit 1 | state=failed step=health from=2026.12.0 to=2026.12.1 | request=left | update: one is already running — following it|  finding the newest version|  downloading 2026.12.1|  checking its signature|  system settings|  installing 2026.12.1|  copying the database|  database changes|  starting 2026.12.1|  checking it answers|not updated (journalctl -u hoodride-update)"},
        {"deploy_from_missing", "exit 2 | usage: deploy/deploy.sh [VERSION] [--downgrade]"},
        {"deploy_from_two", "exit 2 | usage: deploy/deploy.sh [VERSION] [--downgrade]"},
        {"deploy_refuses_activating",
         "exit 1 | deploy: an update is running (the admin panel's Update, or sudo hoodride-update) — run this again once it's done: journalctl -fu hoodride-update"},
        {"deploy_refuses_deactivating",
         "exit 1 | deploy: an update is running (the admin panel's Update, or sudo hoodride-update) — run this again once it's done: journalctl -fu hoodride-update"},
        {"deploy_refuses_active",
         "exit 1 | deploy: an update is running (the admin panel's Update, or sudo hoodride-update) — run this again once it's done: journalctl -fu hoodride-update"},
        {"deploy_refuses_reloading",
         "exit 1 | deploy: an update is running (the admin panel's Update, or sudo hoodride-update) — run this again once it's done: journalctl -fu hoodride-update"},
        {"deploy_refuses_inactive", "exit 0 | went on"},
        {"deploy_refuses_failed", "exit 0 | went on"},
        {"deploy_refuses_none",
         "exit 1 | deploy: couldn't tell whether an update is running (systemctl didn't answer) — try again in a moment"},
        {"deploy_refuses_own", "exit 0 | went on"},
        {"deploy_units_current", "exit 0 | went on"},
        {"deploy_units_verify_missing",
         "exit 1 | deploy: the updater's settings (hoodride-verify.service) aren't this version's — run first:|  sudo bash D/setup.sh"},
        {"deploy_units_service_old",
         "exit 1 | deploy: the updater's settings (hoodride-update.service) aren't this version's — run first:|  sudo bash D/setup.sh"},
        {"deploy_units_path_missing",
         "exit 1 | deploy: the updater's settings (hoodride-update.path) aren't this version's — run first:|  sudo bash D/setup.sh"},
        {"deploy_units_path_not_enabled",
         "exit 1 | deploy: the admin panel's Update button isn't heard (hoodride-update.path) — run first:|  sudo bash D/setup.sh"},
        {"deploy_units_path_not_watching",
         "exit 1 | deploy: the admin panel's Update button isn't heard (hoodride-update.path) — run first:|  sudo bash D/setup.sh"},
        {"deploy_units_first", "yes"},
        {"deploy_lock_fifo",
         "exit 1 | state=failed step=settings from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|update: a deploy is running (deploy/deploy.sh) — nothing changed; update again once it's done"},
        {"deploy_lock_fifo_secs", "1"},
        {"self_replaced",
         "exit 0 | state=done step=health from=2026.12.0 to=2026.12.1 | 0 | echo REPLACED-AND-RUN"},
        {"second_run",
         "exit 1 | state=running step=settings from=2026.12.0 to=2026.12.1 | request=left | update: an update is already running"},
        {"second_run_work", "theirs"},
        {"stopped_while_held",
         "exit 0 | state=running step=settings from=2026.12.0 to=2026.12.1 | request=left | "},
        {"stopped_while_held_work", "theirs"},
        {"stopped_lock_free",
         "exit 0 | state=interrupted step=settings from=2026.12.0 to=2026.12.1 | request=left | "},
        {"stopped_lock_free_work", "gone"},
        {"stopped_lock_free_mode", "644 0"},
        {"stopped_held_moment",
         "exit 0 | state=interrupted step=settings from=2026.12.0 to=2026.12.1 | request=left | "},
        {"lock_mode",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"lock_mode_after", "600"},
        {"state_loose",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"state_loose_after", "755"},
        {"no_current",
         "exit 1 | state=built_here step=check from= to= | request=gone | update: finding the newest version|update: the running version wasn't installed from a release (built on this server, or installed before updates) — update it as you installed it: deploy/deploy.sh (SELF_HOSTING.md)"},
        {"stopped_no_status", "exit 0 | | request=left | "},
        {"stopped_no_status_file", "none"},
        {"work_after_verify",
         "exit 1 | state=failed step=verify from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: isn't signed with the project's key"},
        {"work_after_verify_left", "no"},
        {"work_after_settings",
         "exit 1 | state=failed step=settings from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: failed|update: the system settings step failed (above) — to finish by hand: cd ~/hoodride && git fetch --tags && git checkout v2026.12.1 && sudo bash deploy/setup.sh, then sudo hoodride-update (a command named above is in the update's own copy, removed when it ends: run it from ~/hoodride)"},
        {"work_after_settings_left", "no"},
        {"work_after_switch",
         "exit 1 | state=switched_back step=health from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|update: checking it answers|update: 2026.12.1 didn't answer. Switched back to 2026.12.0."},
        {"work_after_switch_left", "no"},
        {"not_stopped",
         "exit 1 | state=not_stopped step=health from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|update: database changes|update: starting 2026.12.1|update: checking it answers|update: 2026.12.1 didn't answer. The app couldn't be stopped, so nothing was switched back."},
        {"left_stopped",
         "exit 1 | state=left_stopped step=health from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|update: database changes|update: starting 2026.12.1|update: checking it answers|update: 2026.12.1 didn't answer. The app was left stopped."},
        {"changes_running",
         "exit 1 | state=failed step=install from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: nothing switched — database changes left running from an earlier update couldn't be stopped: journalctl -u hoodride-migrate"},
        {"changes_switched_back",
         "exit 1 | state=switched_back step=changes from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|update: database changes|update: 2026.12.1's database changes failed. Switched back to 2026.12.0."},
        {"follow_end_not_stopped",
         "exit 1 | state=not_stopped step=health from=2026.12.0 to=2026.12.1 | request=left | update: one is already running — following it|  finding the newest version|  downloading 2026.12.1|  checking its signature|  system settings|  installing 2026.12.1|  copying the database|  database changes|  starting 2026.12.1|  checking it answers|2026.12.1 didn't answer. The app couldn't be stopped, so nothing was switched back. (journalctl -u hoodride-update)"},
        {"follow_end_left_stopped",
         "exit 1 | state=left_stopped step=health from=2026.12.0 to=2026.12.1 | request=left | update: one is already running — following it|  finding the newest version|  downloading 2026.12.1|  checking its signature|  system settings|  installing 2026.12.1|  copying the database|  database changes|  starting 2026.12.1|  checking it answers|2026.12.1 didn't answer. The app was left stopped. (journalctl -u hoodride-update)"},
        {"ending_changes_switched_back",
         "exit 1 | state=switched_back step=changes from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|update: database changes|update: 2026.12.1's database changes failed. Switched back to 2026.12.0."},
        {"ending_changes_down",
         "exit 1 | state=down step=changes from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|update: database changes|update: 2026.12.1's database changes failed. Switched back to 2026.12.0, which didn't answer."},
        {"ending_changes_not_stopped",
         "exit 1 | state=not_stopped step=changes from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|update: database changes|update: 2026.12.1's database changes failed. The app couldn't be stopped, so nothing was switched back."},
        {"ending_changes_left_stopped",
         "exit 1 | state=left_stopped step=changes from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|update: database changes|update: 2026.12.1's database changes failed. The app was left stopped."},
        {"ending_start_switched_back",
         "exit 1 | state=switched_back step=start from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|update: database changes|update: starting 2026.12.1|update: 2026.12.1 didn't start. Switched back to 2026.12.0."},
        {"ending_start_down",
         "exit 1 | state=down step=start from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|update: database changes|update: starting 2026.12.1|update: 2026.12.1 didn't start. Switched back to 2026.12.0, which didn't answer."},
        {"ending_start_not_stopped",
         "exit 1 | state=not_stopped step=start from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|update: database changes|update: starting 2026.12.1|update: 2026.12.1 didn't start. The app couldn't be stopped, so nothing was switched back."},
        {"ending_start_left_stopped",
         "exit 1 | state=left_stopped step=start from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|update: database changes|update: starting 2026.12.1|update: 2026.12.1 didn't start. The app was left stopped."},
        {"first_deploy",
         "exit 1 | no release before to switch back to — the app is left STOPPED|::result left_stopped| | current=R/fd/app/releases/20261225-000001"},
        {"in_place_linked",
         "exit 1 | couldn't stop the app — the database NOT put back (the new release is in place)"},
        {"deploy_lock_busy_activating",
         "exit 1 | deploy: an update is running (the admin panel's Update, or sudo hoodride-update) — run this again once it's done: journalctl -fu hoodride-update"},
        {"deploy_lock_busy_inactive",
         "exit 1 | deploy: another deploy is running — wait for it to finish"},
        {"deploy_lock_busy_none",
         "exit 1 | deploy: another deploy is running — wait for it to finish"},
        {"deploy_lock_busy_from",
         "exit 1 | deploy: a deploy by hand is running — nothing switched; update again once it's done"},
        {"runuser_real",
         "exit 0 | state=done step=health from=2026.12.0 to=2026.12.1 | request=gone | update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|copying...|update: database changes|update: starting 2026.12.1|update: checking it answers|live: X|update: 2026.12.1 is live"},
        {"runuser_lines",
         "runuser -u ADMIN -- timeout 5 head -c 64 -- R/app/current/releases/start_erl.data|runuser -u ADMIN -- timeout 5 head -c 32 -- R/app/current/RELEASE|runuser -u ADMIN -- timeout 5 flock -n R/app/.deploy.lock true|runuser -u ADMIN -- env HOODRIDE_STEPS=1 bash R/state/work/release/deploy/deploy.sh --from 2026.12.1 R/state/work/release|"},
        # (the 80-item check: A5, A12)
        {"started_one_answer_both",
         "exit 0 | state=interrupted step=health from=2026.12.0 to=2026.12.1 copy=20261225-000002 | request=left | update: the app answers — copies 20261225-000001 and 20261225-000002 settled"},
        {"started_one_answer_both_marks", "000001=gone 000002=gone"},
        {"started_other_run_carries",
         "exit 0 | state=down step=health from=2026.12.0 to=2026.12.1 copy=20261225-000005 | request=left | update: the app answers — copy 20261225-000001 settled"},
        {"started_other_run_carries_after", "orig= mark=gone"},
        # (the 80-item check: A3, A4/A9, A14, A28)
        {"run_held_moment",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"cut_own_blessed",
         "exit 0 | state=newest step=check from=2026.12.0 to=2026.12.0 | request=gone | update: the update before this one was stopped at: checking it answers (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000002|update: checking the app answers|update: the app answers — nothing from an earlier update to put back|update: finding the newest version|update: running 2026.12.0|update: 2026.12.0 is the newest version"},
        {"cut_own_blessed_marks", "000001=gone 000002=gone"},
        {"cut_own_live",
         "exit 0 | state=done step=health from=2026.12.0 to=2026.12.1 copy=20261225-000003 | request=gone | update: the update before this one was stopped at: checking it answers (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000002|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|database copied: /c/20261225-000003 (2 file(s))|update: database changes|update: starting 2026.12.1|update: checking it answers|update: 2026.12.1 is live"},
        {"cut_own_live_marks", "000001=gone 000002=gone"},
        {"switched_back_settles",
         "exit 1 | state=switched_back step=health from=2026.12.0 to=2026.12.1 copy=20261225-000005 | request=gone | update: the update before this one was stopped at: database changes (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000001|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: installing 2026.12.1|update: copying the database|database copied: /c/20261225-000005 (2 file(s))|update: database changes|update: starting 2026.12.1|update: checking it answers|update: 2026.12.1 didn't answer. Switched back to 2026.12.0."},
        {"switched_back_settles_mark", "gone"},
        {"answers_before_switch",
         "exit 1 | state=down step=health from=2026.12.0 to=2026.12.1 copy=20261225-000005 | request=gone | update: the update before this one was stopped at: checking it answers (from 2026.12.0 to 2026.12.1); its database copy: 20261225-000001|update: checking the app answers|update: finding the newest version|update: running 2026.12.0|update: downloading 2026.12.1|update: checking its signature|fetch: Hood Ride 2026.12.1, signed with the project's key|update: system settings|setup: done|update: the app answers — nothing from an earlier update to put back|update: installing 2026.12.1|update: copying the database|database copied: /c/20261225-000005 (2 file(s))|update: database changes|update: starting 2026.12.1|update: checking it answers|update: 2026.12.1 didn't answer. Switched back to 2026.12.0, which didn't answer."},
        {"answers_before_switch_mark", "gone"}
      }

      for {name, want} <- expected do
        assert cases[name] == want, "#{name}:\n got: #{cases[name]}\nwant: #{want}"
      end

      assert map_size(cases) == map_size(expected), out
    end

    test "version_check.sh: only that version's scripts, and never older unless asked" do
      {cases, out} = linux_cases("version_cases.sh")

      for name <- ~w(at_tag untracked_file newer_than_running same_as_running built_here_before
                     nothing_running older_downgrade ten_after_nine) do
        assert cases[name] == "exit 0 | ", "#{name}: #{cases[name]}"
      end

      for {name, says} <- [
            {"other_version",
             "isn't version 2026.12.1 (it's v2026.12.0) — check it out first:|  git fetch --tags && git checkout v2026.12.1"},
            {"untagged", "isn't version 2026.12.0 — check it out first:"},
            {"tagged_next", "isn't version 2026.12.0 (it's v2026.12.1)"},
            {"changed", "files of version 2026.12.0 were changed here — put them back first:"},
            # (round E12) a staged change too
            {"staged", "files of version 2026.12.0 were changed here — put them back first:"},
            {"older_than_running",
             "2026.12.0 is older than the running 2026.12.1 — an older version may not read a database a newer one changed.|  To go back anyway (a database copy is made first): deploy/deploy.sh 2026.12.0 --downgrade"},
            {"older_other_word", "2026.12.0 is older than the running 2026.12.1"},
            {"nine_after_ten", "2026.12.9 is older than the running 2026.12.10"},
            {"not_git", "isn't a git copy of the project — make one in its place:|  cd && mv "},
            # (round E3, git's own answer) a .git pointing nowhere, and a plain
            # copy inside another git copy: not this folder's own
            {"broken_git", "isn't a git copy of the project — make one in its place:"},
            # (GitHub's git 2.56) the same, in newer git's words
            {"broken_git_new", "isn't a git copy of the project — make one in its place:"},
            {"inside_other_repo", "/home/hoodride isn't a git copy of the project"},
            # git refusing the folder: its own words
            {"dubious", "git can't read "}
          ] do
        assert cases[name] =~ "exit 1 | ", "#{name}: #{cases[name]}"
        assert cases[name] =~ says, "#{name}: #{cases[name]}"
      end

      assert cases["typed_v"] ==
               ~s(exit 2 | deploy: the version without its "v": deploy/deploy.sh 2026.12.0)

      assert cases["a_flag"] ==
               ~s(exit 2 | deploy: "--downgrade" isn't a version (like 2026.12.0\))

      assert cases["a_word"] == ~s(exit 2 | deploy: "latest" isn't a version (like 2026.12.0\))

      # root's copy of the key: installed, kept, and a different one replaced only when told
      [_, a, b] = Regex.run(~r/^a=(\w+) b=(\w+)$/, cases["key_ids"])
      assert cases["key_first"] == "exit 0 | installed=a | release key: #{a}"
      assert cases["key_same"] == "exit 0 | installed=a | release key: #{a}"

      assert cases["key_other"] =~
               "exit 1 | installed=a | release key: the installed key (#{a}) isn't this version's (#{b}) — left as is."

      assert cases["key_other"] =~ "setup.sh --new-release-key"

      assert cases["key_other_flag"] =~
               "exit 0 | installed=b | release key: #{a} replaced with #{b}"

      # setup.sh's first question: never installs; stops only for a different key not asked for
      assert cases["check_none"] == "exit 0 | installed=none | "
      assert cases["check_same"] == "exit 0 | installed=a | "

      assert cases["check_other"] =~
               "exit 1 | installed=a | release key: the installed key (#{a})"

      assert cases["check_other_flag"] == "exit 0 | installed=a | "
      assert cases["a_typo"] =~ "exit 2 | installed=b | usage: release_key.sh"
      # the folder said quoted (a space in it), and what comes after
      assert cases["not_git"] =~ ~S"/my\ copy /"

      assert cases["not_git"] =~
               ~S"/my\ copy.old && git clone https://github.com/hoodride/hoodride.git "

      assert cases["not_git"] =~
               "|  then: sudo bash deploy/setup.sh && deploy/deploy.sh 2026.12.0"

      # a git worktree (.git a file) is a git copy
      assert cases["worktree"] == "exit 0 | "
      assert cases["no_project_key"] =~ "exit 1 | installed=b | release key: "
      assert cases["no_project_key"] =~ "release.pub is missing"
      assert cases["dubious"] =~ "fatal: detected dubious ownership in repository at"

      assert cases["prefix_tag"] =~
               "exit 1 | deploy: the project here isn't version 2026.12.1 (it's v2026.12.11)"

      for name <- ~w(commit_older commit_same commit_other_line_told),
          do: assert(cases[name] == "exit 0 | ", "#{name}: #{cases[name]}")

      # a commit this copy doesn't know: said, and the version numbers decide
      assert cases["commit_unknown"] ==
               "exit 0 | deploy: not checked against the running release's commit (aaaaaaaaaaaa) — no full git copy of this folder, or a commit it doesn't have"

      # (round E6) the hint names THIS version: `deploy.sh --downgrade` alone builds instead
      for {name, v} <- [{"commit_other_line", "2026.12.11"}, {"built_here_later", "2026.12.0"}] do
        assert cases[name] =~
                 ~r/^exit 1 \| deploy: the running release \(commit [0-9a-f]{12}\) is newer than #{Regex.escape(v)}, /,
               "#{name}: #{cases[name]}"

        assert String.ends_with?(cases[name], "deploy/deploy.sh #{v} --downgrade"),
               "#{name}: #{cases[name]}"
      end

      # (round E5) a build here: the same commit check
      assert cases["build_older_code"] =~ "exit 1 | deploy: the running release (commit "
      assert cases["build_older_code"] =~ "is newer than the project here"
      assert cases["build_older_code"] =~ "deploy/deploy.sh --downgrade"

      for name <- ~w(build_older_code_told build_newer_code build_none_running),
          do: assert(cases[name] == "exit 0 | ", "#{name}: #{cases[name]}")

      # a shallow copy: steps aside (git would wrongly say "not an ancestor")
      assert cases["shallow_skips"] =~
               ~r/^exit 0 \| deploy: not checked against the running release's commit \([0-9a-f]{12}\) .* \| shallow=true$/

      # (round E13) a shallow copy that HOLDS the running commit, cut off from
      # it: still steps aside (git's "not an ancestor" there is wrong)
      assert cases["shallow_has_running"] =~
               ~r/^exit 0 \| deploy: not checked against the running release's commit \([0-9a-f]{12}\) .* \| has=commit$/

      # (round E6) a build when the commits can't tell: this copy's version decides
      assert cases["plain_build_older_running"] ==
               "exit 1 | deploy: the running release (version 2026.12.9, this copy 2026.12.5) is newer than the project here, or from another line — an older version may not read a database a newer one changed.|  To go back anyway (a database copy is made first): deploy/deploy.sh --downgrade"

      for name <-
            ~w(plain_build_older_running_told plain_build_newer_running plain_build_same plain_build_before_releases),
          do: assert(cases[name] == "exit 0 | ", "#{name}: #{cases[name]}")

      assert cases["plain_build_commit_unknown"] =~
               "exit 1 | deploy: not checked against the running release's commit"

      assert cases["plain_build_commit_unknown"] =~ "(version 2026.12.9, this copy 2026.12.5)"
      # a copy inside another git copy: that history never read
      assert cases["nested_not_read"] =~
               "exit 0 | deploy: not checked against the running release's commit"

      # root's copy of the key: readable by all, written by its owner only — every time
      modes = for {name, v} <- cases, String.ends_with?(name, "_modes"), do: v
      assert length(modes) >= 8
      assert Enum.all?(modes, &(&1 == "644 755 ")), inspect(modes)
      assert cases["linked_folder"] =~ "exit 1 | made=no | release key: "
      assert cases["linked_folder"] =~ "is a link — not installed"

      # (round E7) by number, CRLF read, unreadable/odd versions said, junk commits never given to git
      assert cases["ten_built_nine_running"] == "exit 0 | "

      assert cases["nine_built_ten_running"] =~
               "exit 1 | deploy: the running release (version 2026.12.10, this copy 2026.12.9)"

      assert cases["crlf_mix_exs"] =~
               "exit 1 | deploy: the running release (version 2026.12.9, this copy 2026.12.5)"

      assert cases["unreadable_mix_exs"] ==
               "exit 0 | deploy: not checked against the running version (2026.12.9) — this copy's (unreadable in mix.exs) can't be compared"

      assert cases["running_rc"] =~
               "exit 0 | deploy: not checked against the running version (2026.12.0-rc1)"

      for name <- ~w(junk_commit_option junk_commit_word),
          do:
            assert(
              cases[name] =~ "exit 0 | deploy: not checked against the running release's commit (",
              "#{name}: #{cases[name]}"
            )

      # the owner's own branch: fine for a build; asked for the release, told to build theirs
      assert cases["own_branch_on_release"] == "exit 0 | "

      assert cases["own_branch_asked_release"] =~
               "|  Newer code than 2026.12.1 is checked out here (yours, or not yet released). To build it here instead: deploy/deploy.sh"

      # (round E8) the hint only when that version is in this copy's history
      for name <- ~w(untagged tagged_next),
          do: assert(cases[name] =~ "Newer code than 2026.12.0", name)

      for name <- ~w(other_version prefix_tag), do: refute(cases[name] =~ "Newer code than", name)
      assert cases["month_0"] =~ "exit 2 | deploy: \"2026.0.0\" isn't a version"

      # only a full commit id is ever compared (a short one git would expand)
      assert cases["short_commit_id"] =~
               ~r/^exit 0 \| deploy: not checked against the running release's commit \([0-9a-f]{12}\)/

      # (round E9) no temporary file left by version_check.sh
      assert cases["temp_left"] == "0"
      # (round E14) at an earlier tag than asked: not that version's scripts
      assert cases["earlier_scripts"] =~
               "exit 1 | deploy: the project here isn't version 2026.12.1 (it's v2026.12.0) — check it out first:"

      # (round E14 — git-restore(1)) the hint undoes staged changes too
      assert cases["staged"] =~ "git restore --source=HEAD --staged --worktree ."
      assert map_size(cases) == 79, out
    end

    defp run_cases(out) do
      for line <- String.split(out, "\n", trim: true),
          [_, name, rest] <- [Regex.run(~r/^case (\w+): (.*)$/, line)],
          into: %{},
          do: {name, rest}
    end

    defp tmp_dir(name) do
      dir = Path.join(System.tmp_dir!(), "hr_#{name}_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      dir
    end

    # (round E11) the build machine's downloads RUN with a stand-in curl: a
    # download not the published one stops before anything is unpacked or run
    # (a checksum check made `|| true`, or moved below the unpack, went through
    # a test that read only the text)
    test "install_beam.sh and checks.yml's gitleaks step: a wrong download stops before it's unpacked" do
      dir = tmp_dir("downloads")
      File.write!(Path.join(dir, "gl.sh"), step_script(@checks, "gitleaks (the secrets scan)"))
      proj = linux_path(File.cwd!())

      {out, 0} =
        linux([
          proj <> "/test/deploy/downloads_cases.sh",
          proj,
          linux_path(Path.join(dir, "gl.sh"))
        ])

      cases = run_cases(out)

      assert cases["beam_bad_otp"] ==
               "exit 1 | otp=no installed=no downloads=1 python=no elixir=no | otp.tar.gz: FAILED"

      assert cases["beam_otp_sha_set"] == "1"

      assert cases["beam_bad_elixir"] ==
               "exit 1 | otp=yes installed=yes downloads=2 python=no elixir=no | elixir.zip: FAILED"

      assert cases["gl_bad"] =~
               ~r/^exit 1 \| bin=no gitleaks=no path=0 \| .*gitleaks_[0-9.]+_linux_x64\.tar\.gz: FAILED$/

      assert cases["gl_good"] == "exit 0 | bin=yes gitleaks=yes path=1 | "
      assert map_size(cases) == 5, out
    end

    # publish's signing step RUN with a throwaway key and a stand-in `gh`
    # answering as GitHub would (round E1: its comment check removed went
    # through; round E3: the tag's commit and the key asked of GitHub)
    test "publish's signing step: only the built file, the tag's commit, the project's key" do
      dir = tmp_dir("sign")

      File.write!(
        Path.join(dir, "step.sh"),
        step_script(@release, "Sign, and check it against the project's key")
      )

      File.write!(Path.join(dir, "run.sh"), """
      set -u
      cd "$(dirname "$0")"
      M="$(command -v minisign || echo "$HOME/.local/minisign/usr/bin/minisign")"
      mkdir -p bin && ln -sf "$M" bin/minisign && export PATH="$PWD/bin:$PATH"
      minisign -G -W -p good.pub -s good.key >/dev/null
      minisign -G -W -p other.pub -s other.key >/dev/null
      C=1111111111111111111111111111111111111111
      # GitHub as `gh api` asks it: the tag's commit ($TAGGED), and
      # deploy/release.pub at commit C (another commit: no such file)
      cat > bin/gh <<'GH'
      #!/bin/bash
      case "$2" in
        # the TAG's commit (refs/tags/…, never a bare name a branch could take)
        repos/owner/repo/commits/refs/tags/v2026.12.0) [ "$3 $4" = "--jq .sha" ] && echo "$TAGGED" ;;
        # the key as a plain file only when asked in GitHub's raw form (else JSON)
        repos/owner/repo/contents/deploy/release.pub?ref=1111111111111111111111111111111111111111|repos/owner/repo/contents/deploy/release.pub?ref=HEAD)
          [ "$2" = "repos/owner/repo/contents/deploy/release.pub?ref=HEAD" ] && [ -z "${ANY_REF:-}" ] && { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
          if [ "$3 $4" = "-H Accept: application/vnd.github.raw" ]; then cat "$PWD/good.pub"; else echo '{"type":"file"}'; fi ;;
        # the installer at the tagged commit, in the raw form too
        repos/owner/repo/contents/deploy/install.sh?ref=1111111111111111111111111111111111111111)
          [ "$3 $4" = "-H Accept: application/vnd.github.raw" ] && cat "$PWD/$INSTALL" ;;
        *) echo "gh: not found: $2" >&2; exit 1 ;;
      esac
      GH
      chmod +x bin/gh
      f=hoodride-2026.12.0.tar.gz
      mkdir -p tmp
      # the project's own installer, with this test's key in place of its own
      sed "s|^  local KEY=.*|  local KEY=\\"$(sed -n 2p good.pub)\\"|" "$1" > real.sh
      sed 's|^  local VERSION=.*|  local VERSION="2026.1.0"|' real.sh > unstamped.sh
      (cat real.sh; echo '# @VERSION@') > twice.sh
      sed "s|^  local KEY=.*|  local KEY=\\"$(sed -n 2p other.pub)\\"|" "$1" > otherkey.sh
      (cat real.sh; echo 'if') > broken.sh
      one() { # NAME KEY SHA [COMMIT] [TAGGED]
        rm -rf dist && mkdir dist && echo release > "dist/$f"
        out="$(INSTALL="${7:-real.sh}" GITHUB_REF=refs/tags/v2026.12.0 GITHUB_REF_NAME=v2026.12.0 GITHUB_REPOSITORY=owner/repo MINISIGN_KEY="$(cat "$2")" \\
          BUILT_SHA256="$3" BUILT_COMMIT="${4:-$C}" TAGGED="${5:-$C}" ANY_REF="${6:-}" GH_TOKEN=x TMPDIR="$PWD/tmp" \\
          bash -eo pipefail step.sh 2>&1)"; code=$?
        echo "case $1: exit $code | signed=$([ -e "dist/$f.minisig" ] && grep -c "^trusted comment: hoodride 2026.12.0 hoodride-2026.12.0.tar.gz $C\\$" "dist/$f.minisig" || echo no) sums=$([ -e "dist/$f.sha256" ] && echo yes || echo no) | $(tail -n 1 <<<"$out")"
        [ -e "dist/$f.sha256" ] && echo "case $1_sums: $(cat "dist/$f.sha256")"
      }
      sha="$(echo release | sha256sum | cut -d' ' -f1)"
      one good good.key "$sha"
      one other_built good.key 0000000000000000000000000000000000000000000000000000000000000000
      one other_key other.key "$sha"
      one no_commit good.key "$sha" HEAD
      # GitHub agreeing in every way (the key served for "HEAD" too): only the
      # commit form check can stop it
      one head_both good.key "$sha" HEAD HEAD yes
      one tag_elsewhere good.key "$sha" "$C" 2222222222222222222222222222222222222222
      # the tag and the build agree on a commit GitHub has no key file at
      one no_key_file good.key "$sha" 3333333333333333333333333333333333333333 3333333333333333333333333333333333333333
      one good2 good.key "$sha"
      # the stamped installer: the same but for its one line, and it runs as
      # this version
      echo "case installer: $(diff real.sh dist/install.sh | grep '^[<>]' | tr '\n' '|') $(bash -n dist/install.sh && echo reads)"
      for bad in unstamped twice otherkey broken missing; do
        one "install_$bad" good.key "$sha" "$C" "$C" "" "$bad.sh"
      done
      echo "case keys_left: $(find tmp -mindepth 1 | wc -l)"
      """)

      {out, 0} =
        linux([
          linux_path(Path.join(dir, "run.sh")),
          linux_path(Path.join(File.cwd!(), "deploy/install.sh"))
        ])

      cases = run_cases(out)

      # the one-command installer: the commit's own, one line stamped
      assert cases["installer"] ==
               ~s(<   local VERSION="@VERSION@"|>   local VERSION="2026.12.0"| reads),
             out

      # no line to stamp, two, another project's key, one bash can't read, or
      # none at that commit: nothing is signed
      for bad <- ~w(unstamped twice otherkey broken missing) do
        assert cases["install_" <> bad] =~ ~r/^exit [12] \| signed=no sums=no/, "#{bad}: #{out}"
      end

      assert cases["good"] =~ ~r/^exit 0 \| signed=1 sums=yes \| /, out
      # a file other than the one built: never signed
      assert cases["other_built"] =~ ~r/^exit 1 \| signed=no sums=no/, out
      # a key other than the project's (as GitHub has it): signed, but the check stops it
      assert cases["other_key"] =~ ~r/^exit 1 \| signed=1 sums=no/, out
      # no commit handed over from the build: never signed
      assert cases["no_commit"] =~ ~r/^exit 1 \| signed=no sums=no/, out
      # (round E8) not a commit at all, even where GitHub would agree: never signed
      assert cases["head_both"] =~ ~r/^exit 1 \| signed=no sums=no/, out
      # the build names another commit than the tag's: never signed
      assert cases["tag_elsewhere"] =~
               ~r/^exit 1 \| signed=no sums=no \| built 1{40}, but v2026\.12\.0 is 2{40}$/,
             out

      # the checksum file names the file, as `sha256sum -c` beside it reads it
      assert cases["good_sums"] ==
               "#{:crypto.hash(:sha256, "release\n") |> Base.encode16(case: :lower)}  hoodride-2026.12.0.tar.gz"

      # no key file at that commit: never signed
      assert cases["no_key_file"] =~ ~r/^exit 1 \| signed=no sums=no/, out

      # the key's file and GitHub's copy of the key removed, whatever happened
      assert cases["keys_left"] == "0", out
    end

    # the Pack step RUN (round E3: `-C "$RUNNER_TEMP" app` instead of
    # `-C "$RUNNER_TEMP/app" .`, or the SHA-256 output cut wrong, went
    # through), and its file taken by fetch_release.sh: the whole chain
    test "the Pack step's file: the same every time, owner 0, nothing others may write — and installable" do
      dir = tmp_dir("pack")
      File.write!(Path.join(dir, "pack.sh"), step_script(@release, "Pack"))
      proj = linux_path(File.cwd!())

      File.write!(Path.join(dir, "run.sh"), """
      set -u
      # in Linux's own files (a Windows folder seen from WSL keeps no modes)
      W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
      cp "$(dirname "$0")/pack.sh" "$W/"; cd "$W"
      M="$(command -v minisign || echo "$HOME/.local/minisign/usr/bin/minisign")"
      mkdir -p bin && ln -sf "$M" bin/minisign && export PATH="$W/bin:$PATH"
      # a built release, as build_release.sh leaves it: owner-only and
      # anyone-writable modes in it, as a build machine might leave them
      A="$W/runner/app"; V=2026.12.0
      mkdir -p "$A/bin" "$A/lib/hoodride-$V/priv"
      printf '#!/bin/sh\\necho hoodride\\n' > "$A/bin/hoodride"; chmod 0700 "$A/bin/hoodride"
      echo x > "$A/lib/hoodride-$V/priv/open"; chmod 0666 "$A/lib/hoodride-$V/priv/open"
      chmod 0777 "$A/lib/hoodride-$V/priv"
      # the checkout the step runs in
      git init -q repo && git -C repo -c user.name=t -c user.email=t@t commit -q --allow-empty -m one
      pack() {
        rm -rf repo/dist; : > "$W/out"; : > "$W/summary"
        (cd repo && VERSION=$V RUNNER_TEMP="$W/runner" GITHUB_OUTPUT="$W/out" GITHUB_STEP_SUMMARY="$W/summary" \\
          bash -eo pipefail "$W/pack.sh") >/dev/null 2>&1 || echo "case pack_failed: $?"
      }
      F="repo/dist/hoodride-$V.tar.gz"
      pack
      first="$(sha256sum "$F" | cut -d' ' -f1)"
      echo "case output_sha: $([ "$(sed -n 's/^sha256=//p' out)" = "$first" ] && echo same || echo differs)"
      echo "case output_commit: $([ "$(sed -n 's/^commit=//p' out)" = "$(git -C repo rev-parse HEAD)" ] && echo same || echo differs)"
      echo "case summary: $(grep -c "$first" summary)"
      # the same again, with every file's time changed
      touch -d '2001-01-01' "$A/bin/hoodride" "$A/lib/hoodride-$V/priv/open"
      pack
      echo "case again: $([ "$(sha256sum "$F" | cut -d' ' -f1)" = "$first" ] && echo same || echo differs)"
      echo "case listing: $(tar tzvf "$F" | awk '{print $1, $2, $6}' | sort | tr '\\n' ';')"
      # signed as publish signs it, and taken by the server's own check
      minisign -G -W -p k.pub -s k.key >/dev/null
      C="$(git -C repo rev-parse HEAD)"
      mkdir -p "served/v$V" && cp "$F" "served/v$V/"
      minisign -S -s k.key -m "served/v$V/hoodride-$V.tar.gz" -t "hoodride $V hoodride-$V.tar.gz $C" >/dev/null
      out="$(HOODRIDE_TEST=1 HOODRIDE_RELEASE_KEY="$W/k.pub" HOODRIDE_RELEASES="file://$W/served" \\
        bash "#{proj}/deploy/fetch_release.sh" "$V" "$W/installed" "$C" 2>&1)"
      echo "case installed: exit $? | $out | $(stat -c '%a' "$W/installed/bin/hoodride" "$W/installed/lib/hoodride-$V/priv/open" 2>/dev/null | tr '\\n' ' ')"
      """)

      {out, 0} = linux([linux_path(Path.join(dir, "run.sh"))])
      cases = run_cases(out)

      refute Map.has_key?(cases, "pack_failed"), out
      assert cases["output_sha"] == "same", out
      assert cases["output_commit"] == "same", out
      assert cases["summary"] == "1", out
      assert cases["again"] == "same", out

      entries = cases["listing"] |> String.split(";", trim: true)
      assert length(entries) >= 6, out

      for entry <- entries do
        [mode, owner, path] = String.split(entry, " ")
        assert owner == "0/0", entry
        assert String.starts_with?(path, "./"), entry
        # nothing others may write
        refute String.at(mode, 5) == "w" or String.at(mode, 8) == "w", entry
      end

      assert cases["listing"] =~ "-rwxr-xr-x 0/0 ./bin/hoodride;"

      assert cases["installed"] ==
               "exit 0 | fetch: Hood Ride 2026.12.0, signed with the project's key | 755 644 ",
             out
    end

    # (the 80-item check, A38) the health check asks the app the way its
    # traffic reaches it: its socket, else the tunnel's TCP address (step 8's
    # fallback) — against real listeners
    test "hoodride-socket-get: the socket when the app listens there, else 127.0.0.1:4000" do
      {cases, out} = linux_cases("socket_get_cases.sh")
      assert cases["tcp_status"] == "200", out
      assert cases["tcp_body"] == "by tcp", out
      assert cases["socket_status"] == "404", out
      assert cases["socket_body"] == "by socket", out
      assert cases["none_status"] == "000", out
    end

    # setup.sh's first lines RUN (round E3: $HERE used before it was set
    # stopped every run, while a test read only the text)
    test "setup.sh starts: unknown flags stop it, a different key stops it before any change" do
      {cases, out} = linux_cases("setup_cases.sh")
      assert cases["a_typo"] =~ "exit 2 | reached=no | usage: sudo deploy/setup.sh", out

      for name <- ~w(no_key_yet harden_no_key_yet same_key other_key_told other_key_told_harden) do
        # past its first lines to its first change (which this ordinary user can't make)
        assert cases[name] =~ "| reached=yes | == users:", "#{name}: #{cases[name]}"
        refute cases[name] =~ "unbound variable", "#{name}: #{cases[name]}"
      end

      assert cases["other_key"] =~ "exit 1 | reached=no | release key: the installed key (", out

      # (round E16 — TUF) a key change nobody announced: don't install, report it
      assert cases["other_key"] =~
               "|  Otherwise — no new key announced on the releases page: don't install it, report it (SECURITY.md).",
             out

      # the folder said quoted: a space in it stays one word
      assert cases["other_key"] =~ ~S"my\ deploy/setup.sh --new-release-key"
      assert cases["installed_after"] == "b-unchanged"

      # (round E9) setup.sh's own flag lines RUN: --harden turns hardening on
      assert cases["flags_none"] == "exit 0 | harden=[] new_key=[]"
      assert cases["flags_harden"] == "exit 0 | harden=[1] new_key=[]"
      assert cases["flags_both"] == "exit 0 | harden=[1] new_key=[--new-release-key]"
      assert cases["flags_key_only"] == "exit 0 | harden=[] new_key=[--new-release-key]"
      assert cases["flags_typo"] =~ "exit 2 | usage: sudo deploy/setup.sh"

      # (review, 2026-12-30) every port SSH answers on let in, before the
      # firewall is on: moved to another, its owner was locked out
      for {name, port} <- [plain: "", set_to: "2222", socket: "2223", held: "2224", forward: ""] do
        more = if port == "", do: "", else: "ufw limit #{port}/tcp|"

        assert cases["firewall_#{name}"] ==
                 "exit 0 | ufw limit OpenSSH|#{more}ufw --force enable|"
      end

      # the page its message names is there
      assert File.read!("SELF_HOSTING.md") =~ "\n### Turning SSH passwords off later\n"

      # both scripts look for those ports the same way
      [in_install, in_setup] =
        for file <- ~w(install setup) do
          [body] =
            Regex.run(~r/^ *ssh_ports\(\) \{\n.*?^ *\}$/ms, File.read!("deploy/#{file}.sh"))

          String.replace(body, ~r/^ +/m, "")
        end

      assert in_install == in_setup
      # (wizard part 3) setup.sh's own SSH lines RUN: passwords off only once a
      # key was really used to log in; refused settings never left in place
      off = "PasswordAuthentication no,KbdInteractiveAuthentication no,PermitRootLogin "

      used_never = fn who ->
        "exit 0 | file= | reloads=0 |    SKIPPED: no key listed for #{who} has been used to log in (as far as ssh's log goes back) — passwords left on.|   Once you have: https://github.com/hoodride/hoodride/blob/main/SELF_HOSTING.md#turning-ssh-passwords-off-later"
      end

      put_back =
        "|    sshd didn't take the new settings — put back as they were, passwords left as they were. Check R/ssh/etc/sshd_config.d, then run this again."

      for {name, says} <- [
            {"user_key_used",
             "exit 0 | file=#{off}no, | reloads=1 |    passwords off, root login off"},
            {"user_key_used_often",
             "exit 0 | file=#{off}no, | reloads=1 |    passwords off, root login off"},
            {"user_key_never_used", used_never.("ann")},
            {"user_only_root_used_one", used_never.("ann")},
            {"user_used_key_gone", used_never.("ann")},
            {"root_console_key", used_never.("root")},
            {"user_certificate", used_never.("ann")},
            {"user_no_key",
             "exit 0 | file= | reloads=0 |    SKIPPED: ann has no key in R/ssh/home/.ssh/authorized_keys — passwords left on"},
            # a server that only has root: root keeps its key login
            {"root_key_used",
             "exit 0 | file=#{off}prohibit-password, | reloads=1 |    passwords off: root logs in with a key only"},
            {"root_key_never_used", used_never.("root")},
            {"root_no_key",
             "exit 0 | file= | reloads=0 |    SKIPPED: root has no key in R/ssh/roothome/.ssh/authorized_keys — passwords left on"},
            {"already_off", "exit 0 | file=#{off}no, | reloads=0 |    passwords already off"},
            {"not_in_effect", "exit 1 | file= | reloads=0 " <> put_back}
          ] do
        assert cases["ssh_" <> name] == says, "ssh_#{name}: #{cases["ssh_" <> name]}"
      end

      for {name, file} <- [
            {"refused_settings", ""},
            {"refused_settings_before", "PermitRootLogin no,"}
          ] do
        assert cases["ssh_" <> name] =~
                 "exit 1 | file=#{file} | reloads=0 | bad configuration option|",
               cases["ssh_" <> name]
      end

      # (round E10) setup.sh's own "released versions" lines RUN: root's key
      # installed with no flag as with --harden; replaced only when told
      assert cases["released_plain"] =~ ~r/^exit 0 \| installed=a \| apt=1 \| release key: /
      assert cases["released_harden"] =~ ~r/^exit 0 \| installed=a \| apt=1 \| release key: /
      assert cases["released_same"] =~ ~r/^exit 0 \| installed=a \| apt=1 \| release key: /
      assert cases["released_new_key"] =~ ~r/^exit 0 \| installed=a \| apt=1 \| release key: /

      assert cases["released_apt_fails"] =~
               "exit 1 | installed=none | apt=0 | couldn't install minisign (apt's message above). If apt couldn't find it: it's in Ubuntu's \"universe\" section — sudo add-apt-repository universe && sudo apt update"

      # (round E10) deploy.sh's own key lines RUN: the message fits what's installed
      assert cases["keymsg_none"] ==
               "exit 1 | deploy: the project's release key isn't installed — run first:|  sudo bash D/setup.sh"

      # (round E11) ids exact, read from the keys (a regex of 16 digits failed
      # at random: minisign's comment drops leading zeros)
      [a, b] = String.split(cases["key_ids"])

      assert cases["keymsg_other"] ==
               "exit 1 | deploy: this version is signed with ANOTHER key than the one installed (#{b} → #{a}).|  Only if the project announced a new key: sudo bash D/setup.sh --new-release-key|  Otherwise — no new key announced on the releases page: don't install it, report it (SECURITY.md)."

      # a key file whose comment names another key: its id is the key's own
      assert cases["key_id_lying"] == b

      assert cases["keymsg_lying"] ==
               "exit 1 | deploy: this version is signed with ANOTHER key than the one installed (#{b} → #{a}).|  Only if the project announced a new key: sudo bash D/setup.sh --new-release-key|  Otherwise — no new key announced on the releases page: don't install it, report it (SECURITY.md)."

      # (the 80-item check, A1) a release that never went live: its folder
      # removed, the deploy stopped there; the one left in place (live): kept
      assert cases["switch_failed"] == "exit 1 | 20261201-000001 | switched back"

      assert cases["switch_failed_in_place"] ==
               "exit 1 | 20261201-000001 20261202-000002 | couldn't stop the app"

      # (test-gap review, 2026-12-29) "changed meanwhile": the app runs from
      # NEW — kept, never removed under it; the deploy stopped all the same
      assert cases["switch_changed_meanwhile"] ==
               "exit 1 | 20261201-000001 20261202-000003 | changed meanwhile"

      # (the same review — Capistrano #1922) the app running from NEW: kept,
      # whatever the switch said; none running: removed
      assert cases["switch_failed_in_use"] ==
               "exit 1 | 20261201-000001 20261202-000005 | switched back"

      assert cases["switch_failed_none_running"] ==
               "exit 1 | 20261201-000001 | switched back"

      # (review of 2026.12.6) nor while database changes run from it
      for how <- ~w(active deactivating silent),
          do:
            assert(
              String.trim(cases["switch_failed_changes_#{how}"]) ==
                "exit 1 | 20261201-000001 20261202-000007"
            )

      # (the same review) one that can't be removed: said, with how
      assert cases["switch_failed_unremovable"] ==
               "exit 1 | 20261201-000001 20261202-000004 | switched back|deploy: couldn't remove the release that didn't go live, A/releases/20261202-000004. To remove it: chmod -R u+rwX A/releases/20261202-000004 && rm -rf A/releases/20261202-000004"

      # (round E11) deploy.sh's pruning: 3 real releases kept, a leftover .part not counted
      assert String.trim(cases["prune_left"]) ==
               "20261202-000001 20261203-000001 20261204-000001 20261205-000001.part"

      # (round E12, owner: never removed by a deploy) a leftover .part: only told about
      assert cases["prune_said"] ==
               "exit 0 | deploy: a stopped download or build left A/releases/20261205-000001.part — it isn't used. To free its space: chmod -R u+rwX A/releases/20261205-000001.part && rm -rf A/releases/20261205-000001.part"

      # (round E12) no release folder at all: nothing done, nothing failed
      assert cases["prune_none"] == "exit 0 | "

      # (round E12) a key file that can't be read: "unreadable", nothing else said
      assert cases["key_id_bad"] == "[unreadable] [unreadable] [unreadable]"
      assert cases["key_id_bad_deploy"] == "[unreadable] [unreadable]"

      # (round E12) building here without Erlang/Elixir: told what to run
      assert cases["build_nobeam"] ==
               "exit 1 | deploy: building here needs Erlang and Elixir — run first: D/install_beam.sh (SELF_HOSTING.md, step 3) | N=no part=no"

      # (round E13) built into FOLDER.part, renamed once whole; a build that
      # stopped half way leaves only FOLDER.part (told about, never counted)
      assert cases["build_beam"] == "exit 0 | env loaded|built R/N.part | N=yes part=no"
      assert cases["build_fails"] == "exit 1 | env loaded|built R/N.part | N=no part=yes"
      # (wizard part 2) the updater's form: root's checked folder copied,
      # renamed whole, readable by all and written only by this account;
      # root's own copy unchanged
      assert cases["build_from"] ==
               "exit 0 |  | N=yes part=no | 755 644 755 | root's: 700 666 "

      assert cases["build_from_gone"] == "exit 1 | N=no"

      # (round P1 — CERT POS01-C, CVE-2017-16933) /opt/hoodride's lines, run:
      # made when missing (releases AS the admin), again harmless; a link in
      # place of either folder refused — the folder it points to untouched
      assert cases["opt_fresh"] == "exit 0 | == R/opt/hoodride: releases, built by ADMIN"

      assert cases["opt_fresh_made"] ==
               "yes runuser -u ADMIN -- mkdir -p R/opt/hoodride/releases|"

      assert cases["opt_again"] == "exit 0 | == R/opt/hoodride: releases, built by ADMIN"

      assert cases["opt_releases_link"] ==
               "exit 1 | == R/opt/hoodride: releases, built by ADMIN|R/opt/hoodride/releases is a link — refused (it must be a folder of its own)"

      assert cases["opt_releases_link_victim"] == "700"

      assert cases["opt_app_link"] ==
               "exit 1 | == R/opt/hoodride: releases, built by ADMIN|R/opt/hoodride is a link — refused (it must be a folder of its own)"

      assert cases["opt_app_link_victim"] == "700 0"

      # (round P2) the apt lines run: always waiting for apt's lock; the
      # package lists tried 3 times, 30 s apart, then said — stopped there
      lock = "apt-get -o DPkg::Lock::Timeout=600"

      assert cases["apt_first"] ==
               "exit 0 |  | #{lock} update -qq|#{lock} install -y -qq cloudflared|"

      assert cases["apt_third"] ==
               "exit 0 |  | #{lock} update -qq|sleep 30|#{lock} update -qq|sleep 30|#{lock} update -qq|#{lock} install -y -qq cloudflared|"

      assert cases["apt_never"] ==
               "exit 1 | couldn't update apt's package lists (apt's message above) | #{lock} update -qq|sleep 30|#{lock} update -qq|sleep 30|#{lock} update -qq|"

      # (round E13) the app folder reached through a link: the live release kept
      assert cases["prune_linked_app"] ==
               "20261201-000001 20261203-000001 20261204-000001 20261205-000001 | current=ok"

      # (round E13) a name with a line break: nothing outside releases/ removed
      # (round E14: the odd name isn't a deploy's — kept, listed on two lines)
      assert cases["prune_newline"] == "lib=kept left=5"

      # (round E14) folders parked by hand: never counted, never removed
      assert String.trim(cases["prune_parked"]) ==
               "20261203-000001 20261204-000001 20261205-000001 backup old copy"

      # (round E14) an old release that can't be removed: said, the deploy not failed
      # (round E15) rm's own reason, then the command
      assert cases["prune_rm_fails"] ==
               "exit 0 | rm: cannot remove 'A/releases/20261201-000001/ro/f': Permission denied|deploy: couldn't remove the old release A/releases/20261201-000001 — the new release is live. To remove it: chmod -R u+rwX A/releases/20261201-000001 && rm -rf A/releases/20261201-000001"

      # (round E12) the live release, older than the newest 3 after a rollback: kept
      assert String.trim(cases["prune_rolled_back"]) ==
               "20261201-000001 20261203-000001 20261204-000001 20261205-000001"

      assert cases["keymsg_same"] == "exit 0 | passed"
      assert map_size(cases) == 78, out
    end

    # the Publish step RUN with a stand-in `gh` that keeps GitHub's state and
    # answers only the exact calls the real one would get (round E5: the
    # file check, the --jq and the final publish could be undone unnoticed;
    # round E6: a published release must never be deleted, drafts go by id)
    test "publish: a draft, its four files checked, then published — leftover drafts cleared by id, a published one never touched" do
      dir = tmp_dir("publish")
      File.write!(Path.join(dir, "step.sh"), step_script(@release, "Publish"))

      File.write!(Path.join(dir, "run.sh"), """
      set -u
      cd "$(dirname "$0")"
      mkdir -p bin
      # GitHub: "published" (yes|no), "drafts" (id tag, one a line), the
      # draft's "assets"; each call's first words written down; anything
      # unexpected fails loudly
      cat > bin/gh <<'GH'
      #!/bin/bash
      R=repos/owner/repo
      echo "$1 $2 $3" >> calls
      if [ "$*" = "api $R/releases/tags/v2026.12.0 --jq .assets[].name" ]; then
        [ -n "${API_ERROR:-}" ] && { echo "gh: Server Error (HTTP 500)" >&2; exit 1; }
        # (round E8) GitHub's order isn't sorted: listed here out of order
        [ "$(cat published)" = yes ] && { printf '%s\n' ${PUBLISHED_ASSETS:-hoodride-2026.12.0.tar.gz.sha256 hoodride-2026.12.0.tar.gz hoodride-2026.12.0.tar.gz.minisig install.sh}; exit 0; }
        echo "gh: Not Found (HTTP 404)" >&2; exit 1
      elif [ "$*" = "api --paginate $R/releases --jq .[] | select(.draft) | \\"\\\\(.id) \\\\(.tag_name)\\"" ]; then
        cat drafts
      elif [ "$1 $2" = "api -X" ] && [ "$3" = DELETE ]; then
        id="${4##*/}"
        [ "$4" = "$R/releases/$id" ] || { echo "bad delete $4" >&2; exit 1; }
        [ "$id" = 99 ] && echo yes > deleted_published
        grep -q "^$id " drafts || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
        grep -v "^$id " drafts > d; mv d drafts
      elif [ "$1 $2 $3" = "release create v2026.12.0" ]; then
        [[ " $* " == *" --repo owner/repo --draft --verify-tag "* ]] || { echo "bad create: $*" >&2; exit 1; }
        echo "7 v2026.12.0" >> drafts
        if [ -n "${ASSETS:-}" ]; then printf '%s\\n' $ASSETS > assets; else printf '%s\\n' "$6" "$4" "$7" "$5" | sed 's|^dist/||' > assets; fi
      elif [ "$*" = "release view v2026.12.0 --repo owner/repo --json assets --jq .assets[].name" ]; then
        cat assets
      elif [ "$*" = "release edit v2026.12.0 --repo owner/repo --draft=false" ]; then
        echo yes > published; grep -v "^7 " drafts > d; mv d drafts
      else
        echo "unexpected: gh $*" >&2; exit 1
      fi
      GH
      chmod +x bin/gh
      export PATH="$PWD/bin:$PATH"
      f=hoodride-2026.12.0.tar.gz
      one() { # NAME PUBLISHED DRAFTS [ASSETS] [API_ERROR] [PUBLISHED_ASSETS]
        rm -f calls deleted_published assets; echo "$2" > published; printf '%b' "$3" > drafts; mkdir -p tmp
        out="$(GITHUB_REF_NAME=v2026.12.0 GITHUB_REPOSITORY=owner/repo GH_TOKEN=x RUNNER_TEMP="$PWD/tmp" \\
          ASSETS="${4:-}" API_ERROR="${5:-}" PUBLISHED_ASSETS="${6:-}" bash -eo pipefail step.sh 2>&1)"; code=$?
        echo "case $1: exit $code | published=$(cat published) drafts=$(cut -d' ' -f1 drafts | tr '\\n' ',') deleted_published=$(cat deleted_published 2>/dev/null || echo no) | calls=$(cut -d' ' -f1,2 calls | tr '\\n' ',') | $(head -n 1 <<<"$out")"
      }
      one clean no ""
      one missing_sums no "" "$f $f.minisig install.sh"
      one missing_installer no "" "$f $f.minisig $f.sha256"
      one extra_file no "" "$f $f.minisig $f.sha256 install.sh other.txt"
      one leftover_drafts no "5 v2026.12.0\\n6 v2026.12.0\\n8 v2026.12.1\\n"
      one already_published yes ""
      one published_and_draft yes "5 v2026.12.0\\n"
      one api_error no "5 v2026.12.0\\n" "" yes
      one published_other_files yes "" "" "" "hoodride-2026.12.0.tar.gz other.txt"
      """)

      {out, 0} = linux([linux_path(Path.join(dir, "run.sh"))])
      cases = run_cases(out)

      assert cases["clean"] =~
               ~r/^exit 0 \| published=yes drafts= deleted_published=no \| calls=api repos\/owner\/repo\/releases\/tags\/v2026\.12\.0,api --paginate,release create,release view,release edit, \|/,
             out

      for name <- ~w(missing_sums missing_installer extra_file) do
        # never published: no `release edit`
        assert cases[name] =~
                 ~r/^exit 1 \| published=no drafts=7, deleted_published=no \| calls=api repos\/owner\/repo\/releases\/tags\/v2026\.12\.0,api --paginate,release create,release view, \|/,
               "#{name}: #{cases[name]}"
      end

      # this tag's leftover drafts removed by id (5, 6), another tag's kept (8)
      assert cases["leftover_drafts"] =~
               ~r/^exit 0 \| published=yes drafts=8, deleted_published=no \| calls=api repos\/owner\/repo\/releases\/tags\/v2026\.12\.0,api --paginate,api -X,api -X,release create,release view,release edit, \|/,
             out

      # already published: nothing to do — nothing deleted, nothing made
      for name <- ~w(already_published published_and_draft) do
        assert cases[name] =~
                 ~r/^exit 0 \| published=yes .*deleted_published=no \| calls=api repos\/owner\/repo\/releases\/tags\/v2026\.12\.0, \| v2026\.12\.0 is already published: nothing to do/,
               "#{name}: #{cases[name]}"
      end

      assert cases["published_and_draft"] =~ "drafts=5,"
      # (round E7) published, but not with this release's four files: said, never passed
      assert cases["published_other_files"] =~
               ~r/^exit 1 \| published=yes .*deleted_published=no \| calls=api repos\/owner\/repo\/releases\/tags\/v2026\.12\.0, \| v2026\.12\.0 is published, but its files are: /,
             out

      # GitHub not answering: stop, change nothing
      assert cases["api_error"] =~
               ~r/^exit 1 \| published=no drafts=5, deleted_published=no \| calls=api repos\/owner\/repo\/releases\/tags\/v2026\.12\.0, \| GitHub didn't answer: /,
             out
    end

    # build_release.sh RUN with a stand-in `mix` (round E5: its COMMIT file
    # was never written by any test)
    test "build_release.sh: the commit built kept with the release, no cookie copy" do
      dir = tmp_dir("build")
      proj = linux_path(File.cwd!())

      File.write!(Path.join(dir, "run.sh"), """
      set -u
      W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
      mkdir -p "$W/bin"
      # mix: every call written down with its MIX_ENV; `release … --path OUT`
      # makes a release's folders and its cookie — or fails, when asked to
      cat > "$W/bin/mix" <<'MIX'
      #!/bin/bash
      echo "MIX_ENV=${MIX_ENV:-} $*" >> "$MIXLOG"
      if [ "$1" = release ]; then
        [ -n "${FAIL_RELEASE:-}" ] && exit 1
        out="${@: -1}"; mkdir -p "$out/lib/hoodride-0/priv/static" "$out/releases"; echo c > "$out/releases/COOKIE"
        # (a stale deploy/ in the folder, as a re-used one may have)
        mkdir -p "$out/deploy"; echo old > "$out/deploy/stale.sh"
      fi
      MIX
      chmod +x "$W/bin/mix"
      export PATH="$W/bin:$PATH"
      # (round E6) a plain copy inside ANOTHER git copy (a home folder kept in git)
      git init -q "$W/outer" && git -C "$W/outer" -c user.name=t -c user.email=t@t commit -q --allow-empty -m outer
      export MIXLOG="$W/mixlog"
      for kind in git plain outer/nested; do
        mkdir -p "$W/$kind/deploy"; cp "#{proj}/deploy/build_release.sh" "$W/$kind/deploy/"
        echo "set -e" > "$W/$kind/deploy/update.sh"
        if [ "$kind" = git ]; then
          git -C "$W/$kind" init -q && git -C "$W/$kind" -c user.name=t -c user.email=t@t add -A && git -C "$W/$kind" -c user.name=t -c user.email=t@t commit -qm one
        fi
        bash "$W/$kind/deploy/build_release.sh" "$W/out-$kind" "$W/cache" >/dev/null 2>&1; code=$?
        head="$(git -C "$W/$kind" rev-parse HEAD 2>/dev/null || echo none)"
        commit="$(cat "$W/out-$kind/COMMIT" 2>/dev/null || echo none)"
        echo "case ${kind#outer/}: exit $code | commit=$commit head=$head | cookie=$([ -e "$W/out-$kind/releases/COOKIE" ] && echo yes || echo no)"
      done
      # (wizard part 2 — round P1) the server scripts IN the release (the
      # updater installs a release with its own): the project's deploy/
      # copied whole, a stale one's leftovers gone
      echo "case deploy_in_release: $(ls "$W/out-git/deploy" | tr '\n' ' ')"
      # (round E8) what it asked mix to do, for the git copy's build
      echo "case calls: $(sed -n 1,3p "$MIXLOG" | sed "s|$W|W|g" | tr '\n' ';')"
      # (round E9) no cache given (deploy.sh gives none): ~/.cache/hoodride
      rm -f "$MIXLOG"
      HOME="$W/home" bash "$W/git/deploy/build_release.sh" "$W/out-nocache" >/dev/null 2>&1
      echo "case default_cache: $(grep -o -- '--keep [^ ]*' "$MIXLOG" | sed "s|$W|W|g")"
      # a failed `mix release`: stops — no minify, no COMMIT, not exit 0
      rm -f "$MIXLOG"
      FAIL_RELEASE=1 bash "$W/git/deploy/build_release.sh" "$W/out-failed" "$W/cache" >/dev/null 2>&1; code=$?
      echo "case failed_release: exit $code | commit=$([ -e "$W/out-failed/COMMIT" ] && echo yes || echo no) | calls=$(cut -d' ' -f2 "$MIXLOG" | tr '\n' ',')"
      """)

      {out, 0} = linux([linux_path(Path.join(dir, "run.sh"))])
      cases = run_cases(out)
      # a git copy: its commit kept with the release
      assert [_, c, c] =
               Regex.run(
                 ~r/^exit 0 \| commit=([0-9a-f]{40}) head=([0-9a-f]{40}) \| cookie=no$/,
                 cases["git"]
               ),
             out

      # not a git copy: no COMMIT (nothing to tell), the build still made
      assert cases["plain"] == "exit 0 | commit=none head=none | cookie=no", out
      # inside another git copy: never that copy's commit
      assert cases["nested"] =~ ~r/^exit 0 \| commit=none head=[0-9a-f]{40} \| cookie=no$/, out

      # (round E8) built for production, the minify in the release's own files
      assert cases["calls"] ==
               "MIX_ENV=prod deps.get --only prod;MIX_ENV=prod release --overwrite --path W/out-git;MIX_ENV=prod hoodride.minify --in-place W/out-git/lib/hoodride-0/priv/static --keep W/cache;",
             out

      assert cases["default_cache"] == "--keep W/home/.cache/hoodride", out
      assert cases["deploy_in_release"] == "build_release.sh update.sh ", out

      # a failed build stops there: nothing after it, no COMMIT, not success
      assert cases["failed_release"] =~
               ~r/^exit [1-9]\d* \| commit=no \| calls=deps.get,release,$/,
             out
    end
  end
end
