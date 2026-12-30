defmodule HoodrideWeb.AdminUpdateTest do
  # Wizard part 2 (owner, 2026-12-25): the admin panel's Updates tab — the
  # running version, Check for updates (GitHub's newest release), Update
  # (the newest only; sudo mode; recorded) which only ASKS — an empty file
  # the root-owned updater's path unit watches — and the updater's steps,
  # read from its status file (only its own words; never a link, never a
  # big file), for every admin. The updater itself: test/deploy/update_cases.sh.
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Admin, Repo, Updates}
  alias HoodrideWeb.AdminAuth

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")
    Repo.delete_all("admin_actions")
    Admin.forget_settings()
    Updates.forget_check()
    Updates.forget_ask()

    dir = Path.join(System.tmp_dir!(), "hoodride_update_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "state"))
    File.mkdir_p!(Path.join(dir, "app"))
    File.mkdir_p!(Path.join(dir, "release"))

    paths = [
      request: Path.join(dir, "app/update-request"),
      status: Path.join(dir, "state/status"),
      release: Path.join(dir, "release/RELEASE")
    ]

    boot = Path.join(dir, "boot_id")
    File.write!(boot, "aaaa-1111\n")
    Application.put_env(:hoodride, :update_boot_id, boot)
    Application.put_env(:hoodride, :updates, paths)
    Application.put_env(:hoodride, :update_req, plug: {Req.Test, Hoodride.Updates})

    on_exit(fn ->
      Application.delete_env(:hoodride, :updates)
      Application.delete_env(:hoodride, :update_req)
      Application.delete_env(:hoodride, :update_boot_id)
      Updates.forget_check()
      Updates.forget_ask()
      Admin.forget_settings()
      File.rm_rf!(dir)
    end)

    {:ok, paths: Map.new(paths), dir: dir}
  end

  defp running, do: Updates.running()

  defp released(paths), do: File.write!(paths.release, running() <> "\n")

  # (the 80-item check, C3) a page asked for right after Update: the run
  # before, and when it was tapped (the redirect's own form)
  defp started(before), do: "/admin/update?started=#{before}&at=#{System.os_time(:millisecond)}"

  # the redirect after Update: waiting on the run BEFORE, from now
  defp waits_on?(to, before), do: to =~ ~r{\A/admin/update\?started=#{before}&at=\d+\z}

  defp status(paths, fields) do
    text = Enum.map_join(fields, "", fn {k, v} -> "#{k}=#{v}\n" end)
    File.write!(paths.status, text)
  end

  defp run(state, step, extra \\ []) do
    Keyword.merge(
      [
        id: "1766620000-42",
        state: state,
        step: step,
        from: running(),
        to: "2099.1.0",
        at: "1",
        boot: "aaaa-1111",
        # (round P16) update.sh's status line for its database copy — empty
        # until the copy is made
        copy: "",
        # (round P17) what to put back if nothing answers — "COPY FROM"
        orig: ""
      ],
      extra
    )
  end

  defp github(version_or_fun) do
    Req.Test.stub(Hoodride.Updates, fn conn ->
      case version_or_fun do
        f when is_function(f) -> f.(conn)
        v -> Req.Test.json(conn, %{"tag_name" => v, "name" => "x"})
      end
    end)
  end

  defp google_user(sub, name) do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: sub, name: name})
    :ok = Accounts.agree_to_terms(u.id)
    Accounts.get_user(u.id)
  end

  defp make_admin(identity),
    do:
      Repo.insert_all("admins", [%{identity: identity, inserted_at: System.os_time(:second)}],
        on_conflict: :nothing
      )

  # an admin signed in; their Google confirmation `opened_ago` seconds ago
  defp admin_conn(opened_ago \\ 0) do
    u = google_user("g-ann", "Ann")
    make_admin("google:g-ann")
    now = System.os_time(:second)
    token = AdminAuth.new_session("google:g-ann", now - opened_ago, now)

    session =
      Hoodride.TestHelpers.session_for(u.id)
      |> Map.put("terms_version", Hoodride.Terms.version())
      |> Map.put("admin_token", token)

    init_test_session(build_conn(), session)
  end

  defp token_from(html),
    do: Regex.run(~r/name="_csrf_token" value="([^"]+)"/, html) |> List.last()

  # the Updates page, then one of its forms posted
  defp press(conn, path) do
    conn = get(conn, "/admin/update")
    html = html_response(conn, 200)

    recycle(conn)
    |> put_req_header("content-type", "application/x-www-form-urlencoded")
    |> post(path, URI.encode_query(%{"_csrf_token" => token_from(html)}))
  end

  describe "the status file (Hoodride.Updates.status/0)" do
    test "the updater's words, read", %{paths: paths} do
      status(paths, run("running", "download"))

      assert Updates.status() == %{
               id: "1766620000-42",
               state: "running",
               step: "download",
               from: running(),
               to: "2099.1.0",
               boot: "aaaa-1111"
             }
    end

    test "anything not the updater's words: no status at all", %{paths: paths} do
      for bad <- [
            run("hacked", "download"),
            run("running", "evil"),
            run("running", "check", to: "<script>"),
            run("running", "check", from: "2026.12"),
            run("running", "check", id: "x y"),
            run("running", "check", boot: "<b>"),
            Keyword.delete(run("running", "check"), :id)
          ] do
        status(paths, bad)
        assert Updates.status() == nil, inspect(bad)
      end
    end

    test "a link, or a big file, in its place: never read", %{paths: paths, dir: dir} do
      real = Path.join(dir, "elsewhere")
      File.write!(real, Enum.map_join(run("done", "health"), "", fn {k, v} -> "#{k}=#{v}\n" end))

      case File.ln_s(real, paths.status) do
        :ok -> assert Updates.status() == nil
        # (a Windows PC without the right to make links: shown by the size case)
        {:error, _} -> :ok
      end

      File.rm(paths.status)
      File.write!(paths.status, String.duplicate("x", 2000))
      assert Updates.status() == nil
      # (round P5) a folder in its place — never read, on every OS (a link
      # can't be made on a Windows PC without the right)
      File.rm!(paths.status)
      File.mkdir_p!(paths.status)
      assert Updates.status() == nil
      File.rm_rf!(paths.status)
    end

    # (round P1 — a stale "in progress" told by the boot it began in) a run
    # still "running" from an EARLIER boot was cut off by a reboot or power
    # loss: interrupted; this boot's: running
    test "running from an earlier boot: interrupted", %{paths: paths} do
      status(paths, run("running", "copy", boot: "bbbb-2222"))
      assert Updates.status().state == "interrupted"
      # (round P3) "down" kept as it is — said in the past tense, true
      # whatever came after (a reboot included)
      status(paths, run("down", "health", boot: "bbbb-2222"))
      assert Updates.status().state == "down"
      # (round P2) this boot's id unreadable: never called stopped on a guess
      Application.put_env(:hoodride, :update_boot_id, "/no/such/boot_id")
      status(paths, run("running", "copy", boot: "bbbb-2222"))
      assert Updates.status().state == "running"

      Application.put_env(
        :hoodride,
        :update_boot_id,
        Path.join(Path.dirname(paths.request), "../boot_id")
      )

      status(paths, run("running", "copy"))
      assert Updates.status().state == "running"
      # (a status from before the boot was written: as it says)
      status(paths, Keyword.delete(run("running", "copy"), :boot))
      assert Updates.status().state == "running"
      status(paths, run("done", "health", boot: "bbbb-2222"))
      assert Updates.status().state == "done"
    end

    test "none yet: nil", %{paths: paths} do
      refute File.exists?(paths.status)
      assert Updates.status() == nil
    end
  end

  describe "set up, and installed from a release" do
    test "set up: the updater's folder there, and the app told where to ask", %{dir: dir} do
      assert Updates.set_up?()
      File.rm_rf!(Path.join(dir, "state"))
      refute Updates.set_up?()
      Application.delete_env(:hoodride, :updates)
      refute Updates.set_up?()
    end

    test "released: its RELEASE file names this version — else built on the server", %{
      paths: paths,
      dir: dir
    } do
      refute Updates.released?()
      released(paths)
      assert Updates.released?()
      File.write!(paths.release, "2026.11.0\n")
      refute Updates.released?()
      # (round P2) a link in its place: never read
      real = Path.join(dir, "elsewhere_release")
      File.write!(real, running() <> "\n")
      File.rm!(paths.release)

      case File.ln_s(real, paths.release) do
        :ok -> refute Updates.released?()
        {:error, _} -> :ok
      end

      # (round P5) a folder in its place: not a release's file, on every OS
      File.rm(paths.release)
      File.mkdir_p!(paths.release)
      refute Updates.released?()
      File.rm_rf!(paths.release)
    end
  end

  describe "Check for updates (GitHub's newest release)" do
    test "its tag's version — only a version", _ do
      github("v2099.1.0")
      assert Updates.check() == {:ok, "2099.1.0"}
      assert {{:ok, "2099.1.0"}, _at} = Updates.last_check()

      for bad <- ["2099.1.0", "v2099.1", "vlatest", "v2099.1.0; rm -rf /", "v2099.13.0"] do
        github(bad)
        assert Updates.check() == :error, bad
      end
    end

    test "GitHub answering anything else, or not at all: :error" do
      github(fn conn -> Plug.Conn.send_resp(conn, 404, ~s({"message":"Not Found"})) end)
      assert Updates.check() == :error
      github(fn conn -> Plug.Conn.send_resp(conn, 200, "<html>rate limited</html>") end)
      assert Updates.check() == :error
      github(fn conn -> Req.Test.transport_error(conn, :timeout) end)
      assert Updates.check() == :error
      # (round P1 — GitHub: a renamed project's API address redirects, 301
      # or 307: followed) — a few hops, never for good
      github(fn conn ->
        if conn.request_path == "/repos/hoodride/hoodride/releases/latest",
          do:
            conn
            |> Plug.Conn.put_resp_header(
              "location",
              "https://api.github.com/repositories/1/releases/latest"
            )
            |> Plug.Conn.send_resp(301, ""),
          else: Req.Test.json(conn, %{"tag_name" => "v2099.2.0"})
      end)

      assert Updates.check() == {:ok, "2099.2.0"}

      github(fn conn ->
        conn
        |> Plug.Conn.put_resp_header("location", "https://api.github.com/loop")
        |> Plug.Conn.send_resp(307, "")
      end)

      assert Updates.check() == :error
    end

    # (owner, 2026-12-29: Check pressed at 9:05 still said "Last checked
    # 9:03" — an answer under 2 minutes old was shown again) a tap asks:
    # WordPress's "Check Again" passes its cache by the same way
    test "Check for updates always asks GitHub: the time and the version of this tap" do
      Application.put_env(:hoodride, :update_refused_wait_s, 120)
      on_exit(fn -> Application.put_env(:hoodride, :update_refused_wait_s, 0) end)
      github("v2099.2.0")
      # (one just got, 5 seconds ago)
      old = System.os_time(:second) - 5
      :ets.insert(:hoodride_update_check, {:last, {:ok, "2099.1.0"}, old})

      assert Updates.check() == {:ok, "2099.2.0"}
      assert {{:ok, "2099.2.0"}, at} = Updates.last_check()
      assert at > old
    end

    test "newer: number by number" do
      assert Updates.newer?("2026.12.10", "2026.12.9")
      assert Updates.newer?("2027.1.0", "2026.12.9")
      refute Updates.newer?("2026.12.0", "2026.12.0")
      refute Updates.newer?("2026.11.0", "2026.12.0")
      refute Updates.newer?("x", "2026.12.0")
    end
  end

  describe "the Updates tab" do
    test "admins only: signed out, or signed in but no admin — no page, no status, nothing asked",
         %{paths: paths} do
      released(paths)
      # (round P4: no run going — nothing else would refuse the start)
      status(paths, run("done", "health"))
      assert redirected_to(get(build_conn(), "/admin/update")) =~ "/admin"

      u = google_user("g-bo", "Bo")

      plain =
        init_test_session(
          build_conn(),
          Map.put(
            Hoodride.TestHelpers.session_for(u.id),
            "terms_version",
            Hoodride.Terms.version()
          )
        )

      assert redirected_to(get(plain, "/admin/update")) =~ "/admin"
      # (the page's own asks: a 401, never a redirect — AdminSessionsTest)
      assert get(plain, "/admin/update/status").status == 401
      # (round P3) the card, and Check for updates — GitHub never asked
      assert get(plain, "/admin/update/card").status == 401
      me = self()

      github(fn conn ->
        send(me, :github_asked)
        Req.Test.json(conn, %{"tag_name" => "v2099.1.0"})
      end)

      assert redirected_to(
               plain
               |> put_req_header("content-type", "application/x-www-form-urlencoded")
               |> post("/admin/update/check", "")
             ) =~ "/admin"

      refute_received :github_asked

      assert redirected_to(
               plain
               |> put_req_header("content-type", "application/x-www-form-urlencoded")
               |> post("/admin/update/start", "")
             ) == "/admin"

      refute File.exists?(paths.request)
      assert Admin.actions() == []
    end

    test "the running version; not set up: said how", _ do
      Application.delete_env(:hoodride, :updates)
      html = admin_conn() |> get("/admin/update") |> html_response(200)
      assert html =~ ~s(<bdi id="update-running">#{running()}</bdi>)
      assert html =~ ~s(id="update-setup")
      refute html =~ ~s(id="update-check")
    end

    test "built on the server: said, no Check, no Update" do
      html = admin_conn() |> get("/admin/update") |> html_response(200)
      assert html =~ ~s(id="update-built")
      assert html =~ "installed before updates existed"
      refute html =~ ~s(id="update-check")
    end

    test "checked: a newer release offered; the same one: the newest", %{paths: paths} do
      released(paths)
      github("v2099.1.0")
      conn = press(admin_conn(), "/admin/update/check")
      assert redirected_to(conn) == "/admin/update?checked=1"
      html = admin_conn() |> get("/admin/update") |> html_response(200)
      assert html =~ "Newest release: <bdi>2099.1.0</bdi>"
      assert html =~ ~s(id="update-start")

      github("v" <> running())
      press(admin_conn(), "/admin/update/check")
      html = admin_conn() |> get("/admin/update") |> html_response(200)
      assert html =~ ~s(id="update-newest")
      refute html =~ ~s(id="update-start")
    end

    # (the 80-item check, C15 — reproduced: "This is the newest version."
    # stood, present tense, for as long as the app ran — weeks — after one
    # check. Ubuntu's update-manager: "was up to date when the last check
    # occurred"; Windows Update: "Last checked") when it was checked, said
    test "the answer says when it was checked", %{paths: paths} do
      released(paths)
      github("v" <> running())
      press(admin_conn(), "/admin/update/check")
      {_, at} = Updates.last_check()
      iso = at |> DateTime.from_unix!() |> DateTime.to_iso8601()
      html = admin_conn() |> get("/admin/update") |> html_response(200)
      assert html =~ ~r/id="update-checked">Last checked <time datetime="#{iso}" data-clock>/
      github("v2099.1.0")
      press(admin_conn(), "/admin/update/check")
      html = admin_conn() |> get("/admin/update") |> html_response(200)
      assert html =~ ~s(id="update-checked">Last checked <time)
    end

    # (the 80-item check, C4 — reproduced: back from Google's confirmation,
    # "tap Update again" said with no Update to tap — the check gone with a
    # restart, or a run begun) said only beside the Update button
    test "'Confirmed — tap Update again' only where Update is offered", %{paths: paths} do
      released(paths)
      html = admin_conn() |> get("/admin/update?confirmed=1") |> html_response(200)
      refute html =~ "tap Update again"
      github("v2099.1.0")
      Updates.check()
      html = admin_conn() |> get("/admin/update?confirmed=1") |> html_response(200)
      assert html =~ "Confirmed — tap Update again."
      assert html =~ ~s(id="update-start")
      status(paths, run("running", "download"))
      html = admin_conn() |> get("/admin/update?confirmed=1") |> html_response(200)
      refute html =~ "tap Update again"
    end

    # (the 80-item check, C5 — reproduced: "Update to X" from an older check
    # installed Y, released since — the updater installs the newest) the
    # version tapped is the version asked for: a newer one out meanwhile is
    # shown, and nothing asked until Update is tapped again
    test "Update to an older check's version: the newer one shown, nothing asked",
         %{paths: paths} do
      released(paths)
      github("v2099.1.0")
      conn = admin_conn() |> get("/admin/update")
      Updates.check()
      html = admin_conn() |> get("/admin/update") |> html_response(200)
      assert html =~ ~s(name="version" value="2099.1.0")
      github("v2099.2.0")

      conn =
        recycle(conn)
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> post(
          "/admin/update/start",
          URI.encode_query(%{"_csrf_token" => token_from(html), "version" => "2099.1.0"})
        )

      assert redirected_to(conn) == "/admin/update?newer=1"
      refute File.exists?(paths.request)
      assert Admin.actions() == []
      html = admin_conn() |> get("/admin/update?newer=1") |> html_response(200)
      assert html =~ "<bdi>2099.2.0</bdi> is out now — tap Update again."
      assert html =~ "Update to <bdi>2099.2.0</bdi>"

      # the shown version tapped: asked
      conn = admin_conn() |> get("/admin/update")

      html = html_response(conn, 200)

      conn =
        recycle(conn)
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> post(
          "/admin/update/start",
          URI.encode_query(%{"_csrf_token" => token_from(html), "version" => "2099.2.0"})
        )

      assert redirected_to(conn) =~ "/admin/update?started="
      assert File.exists?(paths.request)
    end

    # (test-gap review, 2026-12-29) Update tapped right after a check, a
    # newer one released in between: GitHub asked again for a tap (CWE-367:
    # the check made at the act) — shown, not asked
    test "a newer one released moments after the check: shown, nothing asked", %{paths: paths} do
      released(paths)
      github("v2099.1.0")
      Updates.check()
      conn = admin_conn() |> get("/admin/update")
      html = html_response(conn, 200)
      github("v2099.2.0")

      conn =
        recycle(conn)
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> post(
          "/admin/update/start",
          URI.encode_query(%{"_csrf_token" => token_from(html), "version" => "2099.1.0"})
        )

      assert redirected_to(conn) == "/admin/update?newer=1"
      refute File.exists?(paths.request)
    end

    # (review of 2026.12.6 — reproduced: another admin's update begun while
    # this tap's GitHub answer was on its way) neither "tap Update again" nor
    # "confirm, then tap Update again" without an Update to tap
    test "a run going, asked for, or unreadable: never told to tap Update again", %{paths: paths} do
      released(paths)
      github("v2099.2.0")
      Updates.check()

      for query <- ["newer=1", "confirm=1", "confirmed=1"] do
        html = admin_conn() |> get("/admin/update?" <> query) |> html_response(200)
        assert html =~ "tap Update again", query
        assert html =~ ~s(id="update-start"), query
      end

      for state <- ["running", "strangestate"],
          query <- ["newer=1", "confirm=1", "confirmed=1"] do
        status(paths, run(state, "download"))
        html = admin_conn() |> get("/admin/update?" <> query) |> html_response(200)
        refute html =~ "tap Update again", "#{state} #{query}"
      end
    end

    # (review of 2026.12.6 — GitHub: wait only when it says so, 403 or 429;
    # facts: "couldn't get" said for an ask never made) any other failure is
    # asked again at once; and a tap's failure never replaces a good answer
    test "GitHub failing once: asked again; refusing (403, 429): waited for" do
      Application.put_env(:hoodride, :update_refused_wait_s, 120)
      on_exit(fn -> Application.put_env(:hoodride, :update_refused_wait_s, 0) end)
      fails = fn code -> github(fn conn -> Plug.Conn.send_resp(conn, code, "") end) end

      fails.(500)
      assert Updates.check() == :error
      github("v2099.1.0")
      assert Updates.check() == {:ok, "2099.1.0"}

      fails.(502)
      assert Updates.check_now() == :error
      assert {{:ok, "2099.1.0"}, _} = Updates.last_check()

      for code <- [403, 429] do
        Updates.forget_check()
        fails.(code)
        assert Updates.check() == :error
        github("v2099.1.0")
        assert Updates.check() == :error, "#{code}: asked again at once"
      end
    end

    # (test-gap review of 2026.12.8) GitHub refusing: Check waits, no longer
    # than its time (a clock set back: not at all) — and not once GitHub has
    # answered again
    test "a refusal waited out: over after its time, and once GitHub answers again", %{
      paths: paths
    } do
      Application.put_env(:hoodride, :update_refused_wait_s, 120)
      on_exit(fn -> Application.put_env(:hoodride, :update_refused_wait_s, 0) end)
      now = System.os_time(:second)
      github("v2099.1.0")

      for {at, expected} <- [
            {now - 60, :error},
            {now - 121, {:ok, "2099.1.0"}},
            {now + 3600, {:ok, "2099.1.0"}}
          ] do
        Updates.forget_check()
        :ets.insert(:hoodride_update_check, {:refused, at})
        assert Updates.check() == expected, "refused #{now - at} s ago"
      end

      # Update tapped while Check waits: GitHub asked all the same — a newer
      # one shown, not installed — and, it having answered, Check asks too
      released(paths)
      Updates.forget_check()
      Updates.check()
      html = admin_conn() |> get("/admin/update") |> html_response(200)
      assert html =~ ~s(id="update-start")
      :ets.insert(:hoodride_update_check, {:refused, now})
      github("v2099.2.0")
      conn = admin_conn() |> get("/admin/update")

      conn =
        recycle(conn)
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> post(
          "/admin/update/start",
          URI.encode_query(%{
            "_csrf_token" => token_from(html_response(conn, 200)),
            "version" => "2099.1.0"
          })
        )

      assert redirected_to(conn) == "/admin/update?newer=1"
      refute File.exists?(paths.request)
      assert Updates.check() == {:ok, "2099.2.0"}
    end

    # (test-gap review) "?newer=1" with none newer known (a restart since):
    # nothing said that isn't so
    test "the 'out now' note only with one newer", %{paths: paths} do
      released(paths)
      html = admin_conn() |> get("/admin/update?newer=1") |> html_response(200)
      refute html =~ "is out now"
      refute html =~ ~s(id="update-start")
    end

    # (test-gap review — C4) "tap Update again" only beside an Update to
    # tap: never while one is asked for, unreadable, or not a release
    test "'Confirmed — tap Update again' never without an Update to tap", %{paths: paths} do
      says = fn path ->
        html = admin_conn() |> get(path) |> html_response(200)
        {html =~ "tap Update again", html =~ ~s(id="update-start")}
      end

      released(paths)
      github("v2099.1.0")
      Updates.check()
      assert says.("/admin/update?confirmed=1") == {true, true}
      assert says.(started("none") <> "&confirmed=1") == {false, false}
      status(paths, run("strangestate", "download"))
      assert says.("/admin/update?confirmed=1") == {false, false}
      File.rm!(paths.status)
      File.rm!(paths.release)
      assert says.("/admin/update?confirmed=1") == {false, false}
      released(paths)
      github("v" <> running())
      Updates.check()
      assert says.("/admin/update?confirmed=1") == {false, false}
    end

    # (test-gap review — C3's edges) when Update was tapped, as the address
    # says: a whole number, not to come, not over — anything else: no wait
    test "the wait after Update: only a real moment, not to come, not over", %{paths: paths} do
      released(paths)
      now = System.os_time(:millisecond)
      over = Hoodride.Limits.admin_update_start_ms() + 1000

      waits = fn started, at ->
        q = URI.encode_query(%{"started" => started, "at" => at})
        admin_conn() |> get("/admin/update?" <> q) |> html_response(200) =~ "data-start-ms"
      end

      assert waits.("none", "#{now}")
      refute waits.("none", "#{now - over}")
      refute waits.("none", "#{now + 60_000}")

      for junk <- ["", "-5", "+", "1e9", "12abc", String.duplicate("9", 400)],
          do: refute(waits.("none", junk), inspect(junk))

      refute waits.("<b>", "#{now}")
    end

    # (test-gap review — C11) cut off while asking the app: that step named
    test "an update stopped while checking the app answers: said as that", %{paths: paths} do
      released(paths)
      status(paths, run("interrupted", "answers", to: ""))
      html = admin_conn() |> get("/admin/update") |> html_response(200)
      assert html =~ "Checking the app answers"
      refute html =~ "Finding the newest version"
    end

    test "GitHub not reached: said", %{paths: paths} do
      released(paths)
      github(fn conn -> Plug.Conn.send_resp(conn, 500, "") end)
      conn = press(admin_conn(), "/admin/update/check")
      assert redirected_to(conn) == "/admin/update?error=check"
    end
  end

  describe "Update (it only asks — sudo mode first, recorded)" do
    test "a recent Google confirmation: the request made, recorded, the page waits for a NEW run",
         %{paths: paths} do
      released(paths)
      status(paths, run("done", "health"))
      github("v2099.1.0")
      Updates.check()
      conn = press(admin_conn(), "/admin/update/start")
      # (round P1: the run before, as read BEFORE asking — the page waits for another)
      assert waits_on?(redirected_to(conn), "1766620000-42")
      assert File.exists?(paths.request)
      # (the file says nothing: the updater reads nothing in it)
      assert File.read!(paths.request) == ""

      assert [%{action: "update", by: "google:g-ann", target: nil, note: "2099.1.0"}] =
               Admin.actions()

      html = admin_conn() |> get(started("1766620000-42")) |> html_response(200)
      assert html =~ ~s(data-watch data-before="1766620000-42")
      assert html =~ ~s(id="update-waiting">)
      # (round P8) the run before's steps and ending cleared — never beside
      # "Starting…" as if this one's
      refute html =~ ~s(id="update-steps")
      refute html =~ "Updated to 2099.1.0."
    end

    # (round P1) the updater begins within milliseconds of the request — its
    # status already the NEW run when the page is drawn: the page still
    # waits on the run BEFORE (the redirect carries it), and so moves on
    test "the new run already begun when the page is drawn: still told from the one before",
         %{paths: paths} do
      released(paths)
      status(paths, run("done", "health"))
      github("v2099.1.0")
      conn = press(admin_conn(), "/admin/update/start")
      to = redirected_to(conn)
      assert waits_on?(to, "1766620000-42")
      # the updater began meanwhile: that run, watched as any running one —
      # (round P2) never "Starting…" beside its steps
      status(paths, run("running", "check", id: "1766620099-43"))
      html = admin_conn() |> get(to) |> html_response(200)
      assert html =~ ~s(data-watch data-before="")
      assert html =~ ~s(data-shown="1766620099-43 check running")
      assert html =~ ~s(id="update-waiting" hidden>)
      # …or already over (a quick "newest"): nothing to wait for
      status(paths, run("newest", "check", id: "1766620099-43", to: running()))
      html = admin_conn() |> get(to) |> html_response(200)
      refute html =~ "data-watch"
      # …and a crafted link naming a run that isn't the last one: no waiting either
      html = admin_conn() |> get(started("1-1")) |> html_response(200)
      refute html =~ "data-watch"
    end

    # (round P2 — CWE-367) the check before asking takes a while: another
    # admin's update begun meanwhile — never a second asked on top of it
    test "an update begun during the GitHub check: nothing more asked", %{paths: paths} do
      released(paths)
      status(paths, run("done", "health"))

      github(fn conn ->
        status(paths, run("running", "download", id: "1766620500-50"))
        Req.Test.json(conn, %{"tag_name" => "v2099.1.0"})
      end)

      conn = press(admin_conn(), "/admin/update/start")
      assert redirected_to(conn) == "/admin/update"
      refute File.exists?(paths.request)
      assert Admin.actions() == []
    end

    # (round P11/P12) its status turned unreadable during the GitHub check:
    # refused the same — never a request on top of what may be a run
    test "a status turned unreadable during the GitHub check: nothing more asked", %{paths: paths} do
      released(paths)
      status(paths, run("done", "health"))

      github(fn conn ->
        File.write!(paths.status, "id=1766620500-50\nstate=someword\nstep=download\nat=1\n")
        Req.Test.json(conn, %{"tag_name" => "v2099.1.0"})
      end)

      conn = press(admin_conn(), "/admin/update/start")
      assert redirected_to(conn) == "/admin/update"
      refute File.exists?(paths.request)
      assert Admin.actions() == []
    end

    test "no run before: started=none — any run is new; anything else isn't a run" do
      html = admin_conn() |> get(started("none")) |> html_response(200)
      assert html =~ ~s(data-watch data-before="")
      html = admin_conn() |> get(started("%3Cscript%3E")) |> html_response(200)
      refute html =~ "data-watch"
    end

    # (the 80-item check, C3 — reproduced: the status deleted by hand, then
    # a ?started= page reloaded or restored by the browser — "Starting the
    # update…", then a false "The update didn't start") the wait counted
    # from the tap (the redirect's at=, the server's clock): only within the
    # time a run has to begin, and only what's left of it; a link without
    # its time, or older, is no wait
    test "a started= link waits only within the start time from the tap, never from a reload",
         %{paths: paths} do
      released(paths)
      status(paths, run("done", "health"))
      github("v2099.1.0")
      conn = press(admin_conn(), "/admin/update/start")
      to = redirected_to(conn)
      assert [_, at] = Regex.run(~r{\A/admin/update\?started=1766620000-42&at=(\d+)\z}, to)
      now = System.os_time(:millisecond)
      assert String.to_integer(at) in (now - 5_000)..now

      start_ms = Hoodride.Limits.admin_update_start_ms()
      File.rm!(paths.status)

      for link <- [
            "/admin/update?started=none",
            "/admin/update?started=none&at=#{now - start_ms - 1}",
            "/admin/update?started=none&at=junk",
            "/admin/update?started=none&at=#{now + 60_000}"
          ] do
        html = admin_conn() |> get(link) |> html_response(200)
        refute html =~ "data-watch", link
        refute html =~ ~s(id="update-waiting">), link
      end

      html =
        admin_conn()
        |> get("/admin/update?started=none&at=#{now - 10_000}")
        |> html_response(200)

      assert html =~ ~s(data-watch data-before="")
      assert [_, left] = Regex.run(~r/data-start-ms="(\d+)"/, html)
      assert String.to_integer(left) in (start_ms - 15_000)..(start_ms - 10_000)
    end

    test "the request can't be made: said — the attempt already recorded", %{
      dir: dir,
      paths: paths
    } do
      released(paths)
      github("v2099.1.0")
      File.rm_rf!(Path.join(dir, "app"))
      conn = press(admin_conn(), "/admin/update/start")
      assert redirected_to(conn) == "/admin/update?error=request"
      # (round P2 — facts: the attempt, then its outcome)
      assert [
               %{action: "update_not_started", note: "2099.1.0"},
               %{action: "update", note: "2099.1.0"}
             ] =
               Admin.actions()

      html = admin_conn() |> get("/admin/activity") |> html_response(200)
      assert html =~ "Update couldn&#39;t be started"
      html = admin_conn() |> get("/admin/update?error=request") |> html_response(200)
      assert html =~ "Couldn&#39;t start the update — try again."

      # (round P7) and "try again" is true: the claim let go — the next press asks
      File.mkdir_p!(Path.join(dir, "app"))
      conn = press(admin_conn(), "/admin/update/start")
      assert redirected_to(conn) =~ "/admin/update?started="
      assert File.exists?(paths.request)
      assert [_, _, _] = Admin.actions()
    end

    test "the version built on the server: never asked", %{paths: paths} do
      File.write!(paths.release, "2026.1.0\n")
      conn = press(admin_conn(), "/admin/update/start")
      assert redirected_to(conn) == "/admin/update"
      refute File.exists?(paths.request)
      assert Admin.actions() == []
    end

    test "GitHub not reached at Update: asked anyway (the updater asks again), no version noted",
         %{paths: paths} do
      released(paths)
      github(fn conn -> Plug.Conn.send_resp(conn, 500, "") end)
      press(admin_conn(), "/admin/update/start")
      assert File.exists?(paths.request)
      assert [%{action: "update", note: nil}] = Admin.actions()
    end

    test "the Activity note: the newest asked again at Update — not an old check's", %{
      paths: paths
    } do
      released(paths)
      github("v2099.1.0")
      Updates.check()
      github("v2099.3.0")
      press(admin_conn(), "/admin/update/start")
      assert [%{note: "2099.3.0"}] = Admin.actions()
    end

    test "no recent confirmation: asked for one — nothing asked of the server", %{paths: paths} do
      released(paths)
      conn = press(admin_conn(20 * 60), "/admin/update/start")
      assert redirected_to(conn) == "/admin/update?confirm=1"
      refute File.exists?(paths.request)
      assert Admin.actions() == []
      assert get_session(conn, :admin_return) == "/admin/update?confirmed=1"
    end

    # (round P6 — an idempotent claim: one atomic add-if-absent, before any
    # side effect) two admins pressing Update about together: the first's
    # request already taken by systemd, its run not yet "running" — the
    # second asks nothing more (a second run would retry an update that
    # switched back), and waits on the same run
    test "two admins at once: one request, one Activity note — both wait on the same run",
         %{paths: paths} do
      released(paths)
      status(paths, run("done", "health"))
      github("v2099.1.0")
      conn = press(admin_conn(), "/admin/update/start")
      assert waits_on?(redirected_to(conn), "1766620000-42")
      # systemd took the request; the run hasn't written its status yet
      File.rm!(paths.request)

      conn = press(admin_conn(), "/admin/update/start")
      assert waits_on?(redirected_to(conn), "1766620000-42")
      refute File.exists?(paths.request)
      assert [%{action: "update"}] = Admin.actions()

      # that run seen (and over): Update asked for afresh
      status(paths, run("switched_back", "health", id: "1766620100-43"))
      conn = press(admin_conn(), "/admin/update/start")
      assert waits_on?(redirected_to(conn), "1766620100-43")
      assert File.exists?(paths.request)
      assert [_, _] = Admin.actions()
    end

    # (round P7 — CWE-772: released on every way out) the Activity note
    # refused (the database down): the claim let go — the next press asks
    test "the Activity note refused: no claim left behind — the next press asks", %{paths: paths} do
      released(paths)
      status(paths, run("done", "health"))
      github("v2099.1.0")
      Repo.query!("ALTER TABLE admin_actions RENAME TO admin_actions_away")
      conn = press(admin_conn(), "/admin/update/start")
      assert redirected_to(conn) == "/admin?error=failed"
      refute File.exists?(paths.request)
      Repo.query!("ALTER TABLE admin_actions_away RENAME TO admin_actions")

      conn = press(admin_conn(), "/admin/update/start")
      assert waits_on?(redirected_to(conn), "1766620000-42")
      assert File.exists?(paths.request)
      assert [%{action: "update"}] = Admin.actions()
    end

    # (no run seen within the time a run has to begin — the page's own
    # "didn't start" — the claim no longer holds: asked again; a new run
    # seen ends it at once)
    test "the claim: one at a time, until its run is seen or the start time is over" do
      start = Hoodride.Limits.admin_update_start_ms()
      assert {:ok, _} = Updates.claim("1-1", 1_000)
      assert Updates.claim("1-1", 1_000 + start - 1) == :already
      assert {:ok, _} = Updates.claim("1-1", 1_000 + start)
      # another run seen meanwhile (the run before now another): a new claim
      assert {:ok, two} = Updates.claim("2-2", 1_000 + start + 1)
      assert Updates.claim("2-2", 1_000 + start + 2) == :already
      # the request couldn't be made: let go — asked again at once
      Updates.unclaim(two)
      assert {:ok, _} = Updates.claim("2-2", 1_000 + start + 3)
      # (round P7) another claim's reference let go: never this one
      Updates.unclaim(make_ref())
      assert Updates.claim("2-2", 1_000 + start + 4) == :already
    end

    # (round P7) a claim already there for another run is replaced — the
    # table then holds the new one. (Round P8: the compare-and-swap's own
    # losing side, and a claim let go between lookup and swap, happen only
    # when two admins race inside microseconds — not reached here)
    test "the claim: a stale one replaced, the new one held" do
      Updates.forget_ask()
      assert {:ok, _} = Updates.claim("1-1", 0)
      # a new run seen: this claim replaces the old (no plain insert next to it)
      assert {:ok, _} = Updates.claim("3-3", 10)
      assert Updates.claim("3-3", 11) == :already
      assert {:ok, _} = Updates.claim("1-1", 12)
      assert Updates.claim("1-1", 13) == :already
      assert {:ok, _} = Updates.claim("3-3", 14)
    end

    # (round P8) a claim's own release never ends another admin's later one
    # for the same run: A's Activity note stalls past the hold, B claims
    # afresh and asks, A's note then fails and A lets go — B's claim stays
    test "letting go of an old claim never ends a newer one for the same run" do
      start = Hoodride.Limits.admin_update_start_ms()
      Updates.forget_ask()
      assert {:ok, a} = Updates.claim("5-5", 0)
      assert {:ok, _b} = Updates.claim("5-5", start + 1)
      Updates.unclaim(a)
      assert Updates.claim("5-5", start + 2) == :already
    end

    test "one running: no second request", %{paths: paths} do
      released(paths)
      status(paths, run("running", "copy"))
      conn = press(admin_conn(), "/admin/update/start")
      assert redirected_to(conn) == "/admin/update"
      refute File.exists?(paths.request)
      assert Admin.actions() == []
    end

    test "not set up here: said, nothing asked", %{dir: dir, paths: paths} do
      released(paths)
      File.rm_rf!(Path.join(dir, "state"))
      conn = press(admin_conn(), "/admin/update/start")
      assert redirected_to(conn) == "/admin/update?error=setup"
      refute File.exists?(paths.request)

      # (precommit, WCAG 3.3.1) the refusal said as the tap's result —
      # admin.js's corner says it — and said once
      html = admin_conn() |> get("/admin/update?error=setup") |> html_response(200)
      assert html =~ ~r/role="alert" data-result>Updates aren&#39;t set up on this server/
      assert length(String.split(html, "Updates aren&#39;t set up")) == 2
    end

    test "never without the form's token", %{paths: paths} do
      released(paths)

      # (Phoenix's test conns skip the forgery check — turned back on here)
      assert_error_sent 403, fn ->
        admin_conn()
        |> Plug.Conn.put_private(:plug_skip_csrf_protection, false)
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> post("/admin/update/start", "")
      end

      refute File.exists?(paths.request)
    end

    test "Activity says it" do
      Admin.record!("google:g-ann", "update", nil, "2099.1.0")
      html = admin_conn() |> get("/admin/activity") |> html_response(200)
      # (round P3 — facts: recorded when asked, before the server is asked)
      assert html =~ "Update asked for"
      assert html =~ "2099.1.0"
    end
  end

  describe "the steps, for every admin" do
    test "running: done ✓, now …, still to come — and the page watches", %{paths: paths} do
      released(paths)
      status(paths, run("running", "copy"))
      html = admin_conn() |> get("/admin/update") |> html_response(200)
      assert html =~ ~s(data-shown="1766620000-42 copy running")
      assert html =~ ~s(<li data-step="install" class="update-done">Installing 2099.1.0</li>)
      assert html =~ ~s(<li data-step="copy" class="update-now">Copying the database</li>)
      assert html =~ ~s(<li data-step="health" class="update-todo">Checking it answers</li>)
      # (while it runs: no Check, no Update)
      refute html =~ ~s(id="update-check")
      refute html =~ ~s(id="update-start")
    end

    test "each ending said as a fact", %{paths: paths} do
      released(paths)

      for {state, step, says, mark} <- [
            {"done", "health", "Updated to 2099.1.0.", "update-done"},
            # (round P5 — one rule for every way a rollback ends: what became
            # of the new version, by the step it ended at, then what was done;
            # facts in the past tense)
            {"switched_back", "health",
             "2099.1.0 didn&#39;t answer. Switched back to #{running()}.", "update-stopped"},
            {"down", "health",
             "2099.1.0 didn&#39;t answer. Switched back to #{running()}, which didn&#39;t answer. On the server: journalctl -u hoodride-update",
             "update-stopped"},
            {"not_stopped", "health",
             "2099.1.0 didn&#39;t answer. The app couldn&#39;t be stopped, so nothing was switched back. On the server: journalctl -u hoodride-update",
             "update-stopped"},
            {"left_stopped", "health",
             "2099.1.0 didn&#39;t answer. The app was left stopped. On the server: journalctl -u hoodride-update",
             "update-stopped"},
            {"switched_back", "changes",
             "2099.1.0&#39;s database changes failed. Switched back to #{running()}.",
             "update-stopped"},
            {"down", "changes",
             "2099.1.0&#39;s database changes failed. Switched back to #{running()}, which didn&#39;t answer. On the server: journalctl -u hoodride-update",
             "update-stopped"},
            {"left_stopped", "changes",
             "2099.1.0&#39;s database changes failed. The app was left stopped. On the server: journalctl -u hoodride-update",
             "update-stopped"},
            {"not_stopped", "changes",
             "2099.1.0&#39;s database changes failed. The app couldn&#39;t be stopped, so nothing was switched back. On the server: journalctl -u hoodride-update",
             "update-stopped"},
            {"switched_back", "start",
             "2099.1.0 didn&#39;t start. Switched back to #{running()}.", "update-stopped"},
            {"down", "start",
             "2099.1.0 didn&#39;t start. Switched back to #{running()}, which didn&#39;t answer. On the server: journalctl -u hoodride-update",
             "update-stopped"},
            {"failed", "verify",
             "Not updated — stopped at: Checking its signature. On the server: journalctl -u hoodride-update",
             "update-stopped"},
            {"interrupted", "copy",
             "The update was stopped part way. On the server: journalctl -u hoodride-update",
             "update-stopped"}
          ] do
        status(paths, run(state, step))
        html = admin_conn() |> get("/admin/update") |> html_response(200)
        assert html =~ says, state
        assert html =~ ~s(<li data-step="#{step}" class="#{mark}">), state
        refute html =~ "data-watch", state
        # (never .admin-ok: admin.js shows that as a passing toast and removes it)
        refute html =~ ~s(id="update-result" class="admin-ok"), state
      end
    end

    # (round P5) the newest not known yet — still asking GitHub, or it ended
    # there: the first step alone, never a step named without its version
    test "the newest not known yet: no step named without its version", %{paths: paths} do
      released(paths)

      for state <- ["running", "failed"] do
        status(paths, run(state, "check", to: ""))
        html = admin_conn() |> get("/admin/update") |> html_response(200)
        assert html =~ ~s(<li data-step="check"), state
        refute html =~ ~s(data-step="download"), state
        refute html =~ "Downloading ", state
      end
    end

    # (the 80-item check, C11 — reproduced: up to 30 s of asking the app
    # said as "Finding the newest version") a run asking the app first says
    # so — its own step, alone (nothing else known yet); stopped there, the
    # same step named
    test "a run asking the app if it answers says so", %{paths: paths} do
      released(paths)

      for state <- ["running", "failed"] do
        status(paths, run(state, "answers", to: ""))
        html = admin_conn() |> get("/admin/update") |> html_response(200)
        assert html =~ ~s(<li data-step="answers"), state
        assert html =~ "Checking the app answers", state
        refute html =~ ~s(data-step="check"), state
        refute html =~ "Finding the newest version", state
      end
    end

    # (round P15 — "up to date" tied to its check) a run that found nothing
    # newer, then a later check that does: never "is the newest" beside the
    # offer of a newer one — the run's ending said in the past tense
    test "a run that found nothing newer, then a later check that does: no stale claim",
         %{paths: paths} do
      released(paths)
      status(paths, run("newest", "check", to: running()))
      github("v2099.1.0")
      Updates.check()
      html = admin_conn() |> get("/admin/update") |> html_response(200)
      assert html =~ ~s(id="update-start")
      assert html =~ "No update: #{running()} was the newest version."
      refute html =~ "is the newest version."
    end

    test "nothing to do: no list of steps not taken", %{paths: paths} do
      released(paths)
      status(paths, run("newest", "check", to: running()))
      html = admin_conn() |> get("/admin/update") |> html_response(200)
      assert html =~ "No update: #{running()} was the newest version."
      refute html =~ ~s(id="update-steps")
      # (round P2) refused as built on the server: said as it is
      status(paths, run("built_here", "check", to: ""))
      html = admin_conn() |> get("/admin/update") |> html_response(200)

      assert html =~
               "Not updated: this version wasn&#39;t installed by an update — update it once with deploy/deploy.sh on the server."

      refute html =~ ~s(id="update-steps")
    end

    # (round P1 — OWASP: background polling never extends the idle time) the
    # page asking for the steps isn't the admin using the panel
    test "asking for the steps — or the card drawn again — leaves the admin's idle clock alone",
         %{paths: paths} do
      status(paths, run("running", "start"))
      conn = admin_conn()

      Repo.update_all("admin_sessions", set: [seen_at: System.os_time(:second) - 60])
      rows = fn -> Repo.query!("SELECT token_hash, seen_at FROM admin_sessions").rows end
      before = rows.()
      assert get(conn, "/admin/update/status") |> json_response(200)
      # (round P2: the card the page draws itself again with)
      assert get(conn, "/admin/update/card") |> html_response(200) =~ ~s(id="update")
      assert rows.() == before
    end

    # (round P3 — phx.gen.auth's maybe_store_return_to) signed out (idle or
    # over its time during a long update): the Updates page asked
    # for by its address is gone back to after signing in — never a page's
    # own background asks
    test "signed out: the page asked for remembered for after signing in — background asks never",
         %{paths: paths} do
      status(paths, run("running", "start"))
      conn = admin_conn()
      Repo.delete_all("admin_sessions")
      asked = get(conn, "/admin/update")
      assert redirected_to(asked) == "/admin"
      assert get_session(asked, :admin_return) == "/admin/update"
      # (round P4: and when — sign-in takes it only while recent)
      assert_in_delta get_session(asked, :admin_return_at), System.os_time(:second), 5

      # (round P4) only a page of the menu — never the error log's download
      # (a file: the browser stays where it was)
      conn = admin_conn()
      Repo.delete_all("admin_sessions")
      log = get(conn, "/admin/log")
      assert redirected_to(log) == "/admin"
      assert get_session(log, :admin_return) == nil

      conn = admin_conn()
      Repo.delete_all("admin_sessions")

      for path <- ["/admin/update/status", "/admin/update/card"] do
        polled = get(conn, path)
        assert polled.status == 401, path
        assert get_session(polled, :admin_return) == nil, path
      end
    end

    # (round P11 — an unknown status is not an ending, reported as it is) a
    # status file there that can't be read: watched, no Update offered, the
    # fact said; Update refused; its script told
    test "a status that can't be read: watched, never Update — the fact said", %{paths: paths} do
      released(paths)
      github("v2099.1.0")
      Updates.check()
      File.write!(paths.status, "id=1-1\nstate=someword\nstep=copy\nat=1\n")
      html = admin_conn() |> get("/admin/update") |> html_response(200)
      assert html =~ "data-watch"

      assert html =~
               ~s(id="update-unreadable">The update&#39;s progress can&#39;t be read right now — still asking. On the server: journalctl -u hoodride-update</p>)

      refute html =~ ~s(id="update-start")
      conn = press(admin_conn(), "/admin/update/start")
      assert redirected_to(conn) == "/admin/update"
      refute File.exists?(paths.request)
      assert Admin.actions() == []
      # (round P13) refused before sudo mode is even asked for — no Google
      # confirmation sought for an Update that can't be made
      conn = press(admin_conn(3600), "/admin/update/start")
      assert redirected_to(conn) == "/admin/update"
      json = admin_conn() |> get("/admin/update/status") |> json_response(200)
      assert json["status"] == nil and json["unreadable"] == true
      # none there at all: no run — not "unreadable"
      File.rm!(paths.status)
      json = admin_conn() |> get("/admin/update/status") |> json_response(200)
      assert json["unreadable"] == false
      # (round P12: the sentence there, hidden — its script shows it if a
      # watched run's status turns unreadable)
      html = admin_conn() |> get("/admin/update") |> html_response(200)
      assert html =~ ~s(id="update-unreadable" hidden>)
    end

    test "every page carries the signed-out words (hidden — admin.js shows them)", %{paths: paths} do
      status(paths, run("running", "start"))
      html = admin_conn() |> get("/admin/update") |> html_response(200)

      assert html =~
               ~s(<p class="admin-note" id="update-signedout" hidden>Signed out of the admin panel — sign in again to see the update. <a href="/admin/update">Sign in with Google</a></p>)

      # (round P9 — facts: what happened, never a guessed reason)
      assert html =~
               ~s(<p class="admin-note" id="update-restarting" hidden>No answer from the server — still asking.</p>)

      # (the 80-item check, C9 — RFC 9110: a 500 is the server's own answer)
      assert html =~
               ~s(<p class="admin-note" id="update-error" hidden>The server answered with an error — still asking.</p>)
    end

    # (round P16) the copy's name kept in the status (update.sh) — never the
    # panel's: the same page and answer with a name, or junk, there
    test "a status naming its database copy (and what to put back): read as without it", %{
      paths: paths
    } do
      released(paths)
      github("v2099.1.0")
      Updates.check()

      pages =
        for {copy, orig} <- [
              {"20261225-120000", "20261225-120000 2026.12.0"},
              {"../../x=y", "a=b c"},
              {"", ""},
              {"\u0000\xff", " x"},
              {"20261225-120000", "\u0000\xff"}
            ] do
          status(paths, run("interrupted", "changes", copy: copy, orig: orig))
          html = admin_conn() |> get("/admin/update") |> html_response(200)
          assert html =~ "The update was stopped part way."
          json = admin_conn() |> get("/admin/update/status") |> json_response(200)
          refute inspect(json) =~ "copy"
          refute inspect(json) =~ "orig"
          refute inspect(json) =~ "20261225-120000"
          [result] = Regex.run(~r/id="update-result".*?<\/p>/s, html)
          {result, json}
        end

      assert pages |> Enum.uniq() |> length() == 1
    end

    test "after an interrupted run: Update offered again", %{paths: paths} do
      released(paths)
      status(paths, run("running", "copy", boot: "bbbb-2222"))
      github("v2099.1.0")
      Updates.check()
      html = admin_conn() |> get("/admin/update") |> html_response(200)
      assert html =~ ~s(id="update-start")
      assert html =~ "The update was stopped part way."
      # (round P4) …and pressed: asked — a stopped run never blocks the next
      conn = press(admin_conn(), "/admin/update/start")
      assert waits_on?(redirected_to(conn), "1766620000-42")
      assert File.exists?(paths.request)
    end

    test "GET /admin/update/status: the run, and the version answering", %{paths: paths} do
      status(paths, run("running", "start"))
      body = admin_conn() |> get("/admin/update/status") |> json_response(200)
      assert body["running"] == running()
      assert body["status"]["step"] == "start"
      assert body["status"]["state"] == "running"
    end
  end
end
