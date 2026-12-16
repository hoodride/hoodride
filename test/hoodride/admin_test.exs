defmodule Hoodride.AdminTest do
  # the admin panel's rules (Hoodride.Admin): who is an admin, the one-time
  # admin link, the settings
  use Hoodride.DataCase, async: false

  alias Hoodride.Admin
  alias Hoodride.Repo

  setup do
    Admin.forget_settings()
    on_exit(&Admin.forget_settings/0)
    :ok
  end

  describe "who can be an admin" do
    test "a Google account by its permanent id — never an email; Facebook never" do
      assert Admin.identity("google", "1234567890") == "google:1234567890"
      assert Admin.identity("facebook", "99") == nil
      assert Admin.identity("google", "") == nil
      assert Admin.identity("google", nil) == nil
    end

    test "this machine's dev sign-in only while dev login is on (dev, tests)" do
      assert Admin.identity("dev", "Ann") == "dev:Ann"
      was = Application.get_env(:hoodride, :dev_login)
      Application.put_env(:hoodride, :dev_login, false)
      on_exit(fn -> Application.put_env(:hoodride, :dev_login, was) end)
      assert Admin.identity("dev", "Ann") == nil
    end
  end

  describe "the one-time admin link" do
    test "makes an admin once; only its hash is kept" do
      code = Admin.new_claim_code()
      assert byte_size(Base.url_decode64!(code, padding: false)) == 32

      [[hash]] = Repo.query!("SELECT hash FROM admin_claims").rows
      assert hash == :crypto.hash(:sha256, Base.url_decode64!(code, padding: false))
      # the whole row: nothing of the code itself, in any column
      [row] = Repo.query!("SELECT * FROM admin_claims").rows
      raw = Base.url_decode64!(code, padding: false)
      refute Enum.any?(row, &(&1 in [code, raw]))

      refute Admin.admin?("google:1")
      assert Admin.claim(code, "google:1") == :ok
      assert Admin.admin?("google:1")

      assert Repo.query!("SELECT count(*) FROM admin_claims WHERE hash = ?", [hash]).rows == [[0]],
             "used: gone"

      assert Admin.claim(code, "google:2") == :invalid, "once only"
      refute Admin.admin?("google:2")
    end

    test "a newer link replaces an older one not yet used" do
      old = Admin.new_claim_code()
      new = Admin.new_claim_code()
      assert Admin.claim(old, "google:1") == :invalid
      assert Admin.claim(new, "google:1") == :ok
    end

    test "15 minutes less half a minute: still works" do
      code = Admin.new_claim_code()
      # (30 s of margin: a busy full run can take seconds between the two)
      Repo.query!("UPDATE admin_claims SET inserted_at = ?", [
        System.os_time(:second) - 15 * 60 + 30
      ])

      assert Admin.claim(code, "google:1") == :ok
    end

    test "older than 15 minutes: no longer works" do
      code = Admin.new_claim_code()

      Repo.query!("UPDATE admin_claims SET inserted_at = ?", [
        System.os_time(:second) - 15 * 60 - 1
      ])

      assert Admin.claim(code, "google:1") == :invalid
      refute Admin.admin?("google:1")
    end

    test "made up, cut short, or not text: nothing" do
      _ = Admin.new_claim_code()

      for bad <- ["", "abc", String.duplicate("A", 43), "!!!", nil, 42] do
        assert Admin.claim(bad, "google:1") == :invalid, inspect(bad)
      end

      refute Admin.admin?("google:1")
    end

    test "the claim checks and uses the code in ONE delete (the test database runs claims one at a time: read)" do
      src = File.read!("lib/hoodride/admin.ex")

      assert src =~
               ~r/Repo\.delete_all\(\s*from\(c in "admin_claims", where: c\.hash == \^hash and c\.inserted_at > \^since\)/

      assert src =~ "if n == 1 do"
    end

    test "two claims of one link at once: only one wins" do
      code = Admin.new_claim_code()
      parent = self()

      results =
        for i <- 1..8 do
          Task.async(fn ->
            Ecto.Adapters.SQL.Sandbox.allow(Repo, parent, self())
            Admin.claim(code, "google:#{i}")
          end)
        end
        |> Enum.map(&Task.await/1)

      assert Enum.count(results, &(&1 == :ok)) == 1
      # (only these eight: rows another run left can't change the count)
      assert Enum.count(1..8, &Admin.admin?("google:#{&1}")) == 1
    end
  end

  describe "the server's admin link (deploy/admin_link.sh → Release.admin_link)" do
    test "a link to this site with a working code — from a separate VM, no connection to the app" do
      Admin.forget_settings()
      link = Hoodride.Release.admin_link()
      [_, code] = Regex.run(~r|^https?://[^/]+/admin/claim\?code=([A-Za-z0-9_-]{43})$|, link)
      assert Admin.claim(code, "google:1") == :ok
    end

    test "the helper never asks the running app (rpc puts its cookie on the command line)" do
      sh = File.read!("deploy/admin_link.sh")
      refute sh =~ " rpc "
      assert sh =~ "bin/hoodride eval 'IO.puts(Hoodride.Release.admin_link())'"
      # the eval VM's own cookie: random, thrown away — it joins nothing
      assert sh =~ ~s|RELEASE_COOKIE="$(openssl rand -hex 32)"|
    end
  end

  # (review round 6) the dashboard's OS page needs Erlang's os_mon — whose
  # memsup, by default, walks EVERY process each minute for the biggest one
  # (memsup docs: costly with many processes; ours: one per person),
  # dashboard open or not. System memory only
  test "os_mon checks system memory only — never every process, every minute" do
    assert Application.get_env(:os_mon, :memsup_system_only) == true
  end

  # (review round 7) os_mon serves only the admin's OS page: if it ever gives
  # up (its supervisor: 4 restarts an hour), it mustn't take the whole app
  # down — Mix's default for an app is :permanent
  test "in the release, os_mon is temporary — its failure never stops the app" do
    apps = Mix.Project.config()[:releases][:hoodride][:applications]
    assert apps[:os_mon] == :temporary
  end

  describe "settings" do
    test "the currency: USD until the admin picks one" do
      assert Admin.currency() == "USD"
      assert :ok = Admin.put_setting("currency", "EUR")
      assert Admin.currency() == "EUR"
      assert :ok = Admin.put_setting("currency", "JPY")
      assert Admin.currency() == "JPY"
      Admin.forget_settings()
      Admin.reload_settings()
      assert Admin.currency() == "JPY", "kept in the database"
    end

    test "a currency code is three capital letters" do
      assert Admin.currency_code?("USD")
      for bad <- ["usd", "US", "USDX", "", "U$D", nil], do: refute(Admin.currency_code?(bad))
    end
  end
end
