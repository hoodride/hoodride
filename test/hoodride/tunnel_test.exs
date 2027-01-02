defmodule Hoodride.TunnelTest do
  # wizard part 3: a new server's address connected through Cloudflare
  # (Hoodride.Tunnel, run by the installer). Cloudflare is a stand-in here,
  # with its answers' shape from its API reference; each test says what the
  # account already has.
  use ExUnit.Case, async: true

  alias Hoodride.Tunnel

  @secret Base.encode64(String.duplicate("s", 32))
  @id "11111111-2222-3333-4444-555555555555"

  setup do
    {:ok, cf} =
      Agent.start_link(fn ->
        %{
          zones: [zone("example.com")],
          records: [],
          tunnels: [],
          widgets: [],
          asked: [],
          refuse: nil
        }
      end)

    test = self()

    Req.Test.stub(Tunnel, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      body = if body == "", do: nil, else: Jason.decode!(body)
      conn = Plug.Conn.fetch_query_params(conn)
      path = String.replace_prefix(conn.request_path, "/client/v4", "")
      ask = {conn.method, path, conn.query_params, body}
      Agent.update(cf, &%{&1 | asked: &1.asked ++ [ask]})
      send(test, {:auth, Plug.Conn.get_req_header(conn, "authorization")})

      case Agent.get(cf, & &1.refuse) do
        {^path, status, code, says} ->
          answer(conn, status, %{
            "success" => false,
            "errors" => [%{"code" => code, "message" => says}],
            "result" => nil
          })

        _ ->
          cloudflare(conn, cf, ask)
      end
    end)

    %{cf: cf}
  end

  defp zone(name, more \\ %{}) do
    Map.merge(
      %{
        "id" => "zone-" <> name,
        "name" => name,
        "status" => "active",
        "type" => "full",
        "account" => %{"id" => "acc1", "name" => "Ann"}
      },
      more
    )
  end

  defp ok(conn, result),
    do: answer(conn, 200, %{"success" => true, "errors" => [], "result" => result})

  defp answer(conn, status, map), do: conn |> Plug.Conn.put_status(status) |> Req.Test.json(map)

  defp cloudflare(conn, cf, {"GET", "/zones", %{"name" => name}, _}),
    do: ok(conn, Agent.get(cf, &Enum.filter(&1.zones, fn z -> z["name"] == name end)))

  defp cloudflare(conn, cf, {"GET", "/zones/" <> _, %{"name" => name}, _}),
    do: ok(conn, Agent.get(cf, &Enum.filter(&1.records, fn r -> r["name"] == name end)))

  defp cloudflare(conn, cf, {"POST", "/zones/" <> _, _, record}) do
    Agent.update(cf, &%{&1 | records: &1.records ++ [record]})
    ok(conn, record)
  end

  defp cloudflare(conn, cf, {"GET", "/accounts/acc1/cfd_tunnel", %{"name" => name}, _}),
    do: ok(conn, Agent.get(cf, &Enum.filter(&1.tunnels, fn t -> t["name"] == name end)))

  defp cloudflare(conn, cf, {"POST", "/accounts/acc1/cfd_tunnel", _, body}) do
    tunnel = %{"id" => @id, "name" => body["name"]}
    Agent.update(cf, &%{&1 | tunnels: [tunnel | &1.tunnels]})
    ok(conn, tunnel)
  end

  # the bot check on sign-in (Turnstile): the list comes without its secret,
  # one asked for by its site key has it (Cloudflare's API reference)
  defp cloudflare(conn, cf, {"GET", "/accounts/acc1/challenges/widgets", _, _}),
    do: ok(conn, Agent.get(cf, &Enum.map(&1.widgets, fn w -> Map.delete(w, "secret") end)))

  defp cloudflare(conn, cf, {"GET", "/accounts/acc1/challenges/widgets/" <> site, _, _}),
    do: ok(conn, Agent.get(cf, &Enum.find(&1.widgets, fn w -> w["sitekey"] == site end)))

  defp cloudflare(conn, cf, {"POST", "/accounts/acc1/challenges/widgets", _, body}) do
    widget = Map.merge(body, %{"sitekey" => "0x4AAsite", "secret" => "0x4AAsecret"})
    Agent.update(cf, &%{&1 | widgets: [widget | &1.widgets]})
    ok(conn, widget)
  end

  @widgets "/accounts/acc1/challenges/widgets"
  # what was asked for besides the bot check
  defp tunnel_changes(cf), do: Enum.reject(changes(cf), &(elem(&1, 0) == @widgets))

  defp set(cf, more), do: Agent.update(cf, &Map.merge(&1, Map.new(more)))
  defp asked(cf), do: Agent.get(cf, & &1.asked)
  defp changes(cf), do: for({"POST", path, _, body} <- asked(cf), do: {path, body})

  defp connect(address, token \\ "key-1"),
    do: Tunnel.connect(address, token, "hoodride-ab12", @secret)

  test "a new address: its tunnel made, the address pointed at it", %{cf: cf} do
    assert {:ok, %{account: "acc1", id: @id}} = connect("rides.example.com")

    # (settings kept on the server, as hoodride.app's — "local")
    assert tunnel_changes(cf) == [
             {"/accounts/acc1/cfd_tunnel",
              %{"name" => "hoodride-ab12", "config_src" => "local", "tunnel_secret" => @secret}},
             {"/zones/zone-example.com/dns_records",
              %{
                "type" => "CNAME",
                "name" => "rides.example.com",
                "content" => @id <> ".cfargotunnel.com",
                "proxied" => true
              }}
           ]

    # the key only ever in its header
    assert_received {:auth, ["Bearer key-1"]}
    refute inspect(asked(cf)) =~ "key-1"
  end

  test "the domain itself, and a domain of three parts (co.uk)", %{cf: cf} do
    assert {:ok, _} = connect("example.com")
    set(cf, zones: [zone("rides.co.uk")], records: [], tunnels: [])
    assert {:ok, _} = connect("www.rides.co.uk")
    assert {:ok, _} = connect("rides.co.uk")
  end

  test "run again: the same tunnel, the same record — nothing made twice", %{cf: cf} do
    assert {:ok, first} = connect("rides.example.com")
    made = changes(cf)
    assert connect("rides.example.com") == {:ok, first}
    assert changes(cf) == made
  end

  test "stopped between the two: carried on", %{cf: cf} do
    set(cf, tunnels: [%{"id" => @id, "name" => "hoodride-ab12"}])
    assert {:ok, %{id: @id}} = connect("rides.example.com")
    assert [{"/zones/zone-example.com/dns_records", _}] = tunnel_changes(cf)
  end

  test "an address already in use: said, never changed — and no tunnel left behind", %{cf: cf} do
    for {type, content} <- [
          {"A", "203.0.113.5"},
          {"AAAA", "2001:db8::1"},
          {"CNAME", "shop.example.net"},
          # another tunnel's, a tunnel deleted since too
          {"CNAME", "99999999-2222-3333-4444-555555555555.cfargotunnel.com"}
        ] do
      set(cf,
        asked: [],
        records: [%{"type" => type, "name" => "rides.example.com", "content" => content}]
      )

      assert {:error, said} = connect("rides.example.com")
      assert said =~ "rides.example.com is already in use"
      assert said =~ "#{type} #{content}"
      assert changes(cf) == []
    end
  end

  test "mail and text records beside the address don't stop it", %{cf: cf} do
    set(cf,
      records: [
        %{"type" => "MX", "name" => "example.com", "content" => "mail.example.net"},
        %{"type" => "TXT", "name" => "example.com", "content" => "v=spf1"}
      ]
    )

    assert {:ok, _} = connect("example.com")
  end

  test "a domain this key can't see, or not active yet: said, nothing changed", %{cf: cf} do
    assert {:error, said} = connect("rides.other.com")
    assert said =~ "can't see a domain for rides.other.com"

    set(cf, zones: [zone("example.com", %{"status" => "pending"})])
    assert {:error, said} = connect("rides.example.com")
    assert said =~ "example.com isn't active on Cloudflare yet (pending)"
    assert changes(cf) == []
  end

  test "two levels under the domain: no certificate on the free plan — refused", %{cf: cf} do
    assert {:error, said} = connect("a.rides.example.com")
    assert said =~ "one part before example.com"
    assert changes(cf) == []
    # (a partial setup: a certificate per address, any depth)
    set(cf, zones: [zone("example.com", %{"type" => "partial"})])
    assert {:ok, _} = connect("a.rides.example.com")
  end

  test "Cloudflare refusing a step: which permission it needs, and Cloudflare's own words", %{
    cf: cf
  } do
    for {path, needs} <- [
          {"/zones", "Zone Read"},
          {"/zones/zone-example.com/dns_records", "DNS Write"},
          {"/accounts/acc1/cfd_tunnel", "Cloudflare Tunnel Write"}
        ],
        status <- [401, 403] do
      set(cf, refuse: {path, status, 10_000, "Authentication error"})
      assert {:error, said} = connect("rides.example.com")
      assert said =~ needs
      assert said =~ "Authentication error"
      refute said =~ "key-1"
    end
  end

  test "a request it won't take isn't a refused key; a key it can't read is", %{cf: cf} do
    set(cf, refuse: {"/accounts/acc1/cfd_tunnel", 400, 1003, "tunnel name is too long"})
    assert {:error, said} = connect("rides.example.com")
    assert said =~ "tunnel name is too long"
    refute said =~ "refused this key"

    set(cf, refuse: {"/zones", 400, 6003, "Invalid request headers"})
    assert {:error, said} = connect("rides.example.com")
    assert said =~ "refused this key"
  end

  test "an address handed to other name servers: in use, said before anything is made", %{cf: cf} do
    ns = %{"type" => "NS", "name" => "rides.example.com", "content" => "ns1.other.net"}
    set(cf, records: [ns])
    assert {:error, said} = connect("rides.example.com")
    assert said =~ "already in use: it points to NS ns1.other.net"
    refute Enum.any?(Agent.get(cf, & &1.asked), &(elem(&1, 0) == "POST"))

    # (the domain's own name servers say nothing about its web address)
    set(cf, records: [%{ns | "name" => "example.com"}])
    assert {:ok, _} = connect("example.com")
  end

  test "any other failure: Cloudflare's own words; no answer: said", %{cf: cf} do
    set(cf, refuse: {"/accounts/acc1/cfd_tunnel", 500, 1000, "Internal\e[31m error\n"})
    assert {:error, said} = connect("rides.example.com")
    assert said =~ "Internal[31m error"
    # (never a control character on the terminal)
    refute said =~ "\e"

    Req.Test.stub(Tunnel, &Req.Test.transport_error(&1, :timeout))
    assert {:error, said} = connect("rides.example.com")
    assert said =~ "didn't answer"
  end

  test "an answer that isn't Cloudflare's: said, never a crash" do
    for body <- [%{}, %{"success" => true, "result" => nil}, %{"result" => [1]}, []] do
      Req.Test.stub(Tunnel, &Req.Test.json(&1, body))
      assert {:error, said} = connect("rides.example.com")
      assert is_binary(said)
    end
  end

  # (owner, 2026-12-31: "it gotta be mandatory no?") the bot check on sign-in,
  # made with the same key — nothing more to do for the person installing
  describe "the bot check on sign-in (Turnstile)" do
    test "made for this address", %{cf: cf} do
      assert {:ok, %{check: {:ok, %{site: "0x4AAsite", secret: "0x4AAsecret"}}}} =
               connect("rides.example.com")

      assert {@widgets,
              %{
                "name" => "rides.example.com sign-in",
                "domains" => ["rides.example.com"],
                "mode" => "managed"
              }} in changes(cf)

      # last: nothing about it can stop the address from being connected
      assert {@widgets, _} = List.last(changes(cf))
    end

    test "run again: the same one, never a second", %{cf: cf} do
      {:ok, first} = connect("rides.example.com")
      assert {:ok, ^first} = connect("rides.example.com")
      assert Enum.count(changes(cf), &(elem(&1, 0) == @widgets)) == 1
    end

    test "someone else's checks are left alone, whatever they're called", %{cf: cf} do
      others = [
        %{
          "name" => "rides.example.com sign-in",
          "domains" => ["other.example"],
          "sitekey" => "0xa",
          "secret" => "a"
        },
        %{
          "name" => "My shop",
          "domains" => ["rides.example.com"],
          "sitekey" => "0xb",
          "secret" => "b"
        }
      ]

      set(cf, widgets: others)
      assert {:ok, %{check: {:ok, %{site: "0x4AAsite"}}}} = connect("rides.example.com")
      assert Enum.all?(others, &(&1 in Agent.get(cf, fn s -> s.widgets end)))
    end

    test "it can't be made: the address is connected all the same, and why is said", %{cf: cf} do
      for {status, code, says, told} <- [
            {403, 10_000, "Authentication error", "Turnstile Sites Write"},
            {403, 9109, "Invalid access token", "Turnstile Sites Write"},
            {400, 10_400, "too many widgets", "too many widgets"},
            {500, 1, "oops", "oops"}
          ] do
        set(cf, refuse: {@widgets, status, code, says}, records: [], tunnels: [])
        assert {:ok, %{id: @id, check: {:error, why}}} = connect("rides.example.com")
        assert why =~ told
        # (run again, the installer has this step behind it)
        refute why =~ "again"
        assert [_] = Agent.get(cf, & &1.records)
      end
    end

    test "keys that don't look like keys are never handed on", %{cf: cf} do
      for bad <- ["a b", "a/b", "$(id)", "", nil, "a\nb"] do
        set(cf,
          widgets: [
            %{
              "name" => "rides.example.com sign-in",
              "domains" => ["rides.example.com"],
              "sitekey" => "0xa",
              "secret" => bad
            }
          ]
        )

        assert {:ok, %{check: {:error, _}}} = connect("rides.example.com")
      end
    end
  end

  # what the installer runs: everything on its input, one line back
  test "the installer's command: read from its input, one line of answer", %{cf: cf} do
    # (as Cloudflare makes them now: cfut_, 40 letters and numbers, a checksum)
    key = "cfut_" <> String.duplicate("k", 40) <> "0a1b2c3d"

    run = fn lines ->
      {:ok, io} = StringIO.open(Enum.join(lines, "\n") <> "\n")
      Hoodride.Release.connect_tunnel(io)
    end

    assert run.([" https://Rides.example.com/", key, "hoodride-ab12", @secret]) ==
             "connected rides.example.com acc1 #{@id} 0x4AAsite 0x4AAsecret"

    # no bot check: connected all the same, and why in its place
    set(cf, widgets: [], refuse: {@widgets, 403, 10_000, "Authentication error"})

    assert "connected rides.example.com acc1 #{@id} - Cloudflare refused this key" <> why =
             run.(["rides.example.com", key, "hoodride-ab12", @secret])

    assert why =~ "Turnstile Sites Write"
    set(cf, refuse: nil)

    before = length(asked(cf))
    assert run.(["rides", key, "n", @secret]) =~ "no That isn't a web address"

    # ("key ": the installer asks for the key alone again, not the address)
    for bad <- ["", "short", "not a key at all", "http://" <> String.duplicate("k", 40)],
        do: assert(run.(["rides.example.com", bad, "n", @secret]) =~ "key That doesn't look like")

    # the account's own all-powerful key: never used, whatever it could do
    global = "cfk_" <> String.duplicate("k", 40) <> "0a1b2c3d"
    assert run.(["rides.example.com", global, "n", @secret]) =~ "key That's your Global API Key"

    assert run.([]) =~ "no That isn't a web address"
    # (none of those asked Cloudflare anything)
    assert length(asked(cf)) == before

    assert run.(["rides.other.com", key, "n", @secret]) =~ "no This key can't see a domain"

    # a key Cloudflare won't take: the key's own trouble
    set(cf, refuse: {"/zones", 403, 9109, "Invalid access token"})

    assert run.(["rides.example.com", key, "n", @secret]) =~
             "key Cloudflare refused this key (Invalid access token). Copy it again"

    # (the same number, said of a key that's fine but may not do this)
    set(cf, refuse: {"/zones", 403, 9109, "Unauthorized to access requested resource"})

    assert run.(["rides.example.com", key, "n", @secret]) ==
             "key Cloudflare refused this key (Unauthorized to access requested resource). It needs the permission: Zone Read."
  end

  # (2026-12-31, seen) Cloudflare's page has a second copy button: an example
  # command with the key in it. What's pasted holds the key — that's enough
  test "the key, in whatever was copied with it" do
    new = "cfut_" <> String.duplicate("Ab1", 13) <> "z" <> "0a1b2c3d"
    account = "cfat_" <> String.duplicate("Ab1", 13) <> "z" <> "0a1b2c3d"
    old = String.duplicate("a_b-C1", 7) |> binary_part(0, 40)

    example = fn key ->
      ~s(curl -X GET "https://api.cloudflare.com/client/v4/user/tokens/verify"   -H "Authorization: Bearer #{key}")
    end

    for key <- [new, account, old] do
      for typed <- [
            key,
            "  #{key}\t",
            ~s("#{key}"),
            "'#{key}'",
            "Bearer #{key}",
            "Authorization: Bearer #{key}",
            example.(key),
            example.(key) <> "\r",
            # (a terminal that marks a paste)
            "\e[200~#{key}\e[201~"
          ],
          do: assert(Tunnel.key(typed) == {:ok, key}, inspect(typed))
    end

    # (copied with words around it: only a key that says what it is)
    assert Tunnel.key("Hood Ride setup: #{new}, made today") == {:ok, new}

    for bad <- [
          "",
          "a b",
          "Hood Ride setup: #{old}",
          "https://dash.cloudflare.com/profile/api-tokens",
          example.(""),
          "cfut_short",
          # half copied (Cloudflare's own lengths: its "Token formats" page)
          binary_part(new, 0, 30),
          binary_part(new, 0, 45),
          binary_part(old, 0, 39),
          example.(binary_part(new, 0, 45)),
          # two different ones: which?
          "#{new} #{account}",
          <<255, 254>>
        ],
        do: assert(Tunnel.key(bad) == :error, inspect(bad))

    assert Tunnel.key("cfk_" <> String.duplicate("k", 48)) == :global
    # the same one twice is one
    assert Tunnel.key("#{new} #{new}") == {:ok, new}
    # (pasted twice: nothing shows after the first, so it's pasted again)
    for key <- [new, account, old],
        twice <- [key <> key, "\e[200~#{key}\e[201~\e[200~#{key}\e[201~", key <> key <> key],
        do: assert(Tunnel.key(twice) == {:ok, key}, inspect(twice))

    assert Tunnel.key(new <> account) == :error
  end

  test "the address as people type it" do
    for {typed, is} <- [
          {"Rides.Example.com", "rides.example.com"},
          {" https://rides.example.com/ ", "rides.example.com"},
          {"http://rides.example.com", "rides.example.com"},
          {"xn--bcher-kva.example", "xn--bcher-kva.example"}
        ],
        do: assert(Tunnel.address(typed) == {:ok, is}, typed)

    for bad <- [
          "",
          "rides",
          "192.0.2.1",
          "rides.example.com/app",
          "rides example.com",
          "-a.example.com",
          "a-.example.com",
          "a..com",
          "bücher.example",
          "rides.example.com:8080",
          "me@example.com",
          "$(id).example.com",
          "a.com\nb.com",
          String.duplicate("a", 64) <> ".com",
          String.duplicate("abcdefgh.", 30) <> "com"
        ],
        do: assert(Tunnel.address(bad) == :error, inspect(bad))
  end
end
