defmodule Hoodride.Tunnel do
  @moduledoc """
  A new server's address connected through Cloudflare (wizard part 3): its
  tunnel made, and the address pointed at it. Run once, by the installer
  (deploy/install.sh), with a limited key the person pastes — never kept.

  The tunnel's settings stay on the server (`config_src: local`), as a
  tunnel made by hand (SELF_HOSTING.md): one kind of tunnel, one service
  file, one way to update, on every server.

  It never changes or removes anything already there: an address in use is
  said, and left as it is — looked at BEFORE the tunnel is made. Safe to run
  again: the tunnel is found by its name, the address by where it points.

  And the bot check on sign-in (Turnstile — owner, 2026-12-31: on from the
  start, nothing more for the person to do), made for that address. Last,
  and never in the way: without it the site works, and why is said.
  """

  @api "https://api.cloudflare.com/client/v4"
  @tunnels "cfargotunnel.com"
  # the records that say where an address goes (a mail or text record beside
  # them doesn't)
  @goes ~w(A AAAA CNAME)
  # a 400 about the key itself, not about what was asked (its header not
  # readable, or not signed in): the codes seen from Cloudflare
  @key_codes [6003, 6111, 9106, 9109, 10_000, 10_001]

  @doc """
  The address as typed → `{:ok, "rides.example.com"}`: small letters, no
  `https://` nor the slash after it. `:error`: not a name a site can have.
  """
  def address(typed) when is_binary(typed) do
    name =
      typed
      |> String.trim()
      |> String.downcase()
      |> String.replace(~r{\Ahttps?://}, "")
      |> String.replace_suffix("/", "")

    labels = String.split(name, ".")

    if byte_size(name) <= 253 and length(labels) >= 2 and
         Enum.all?(labels, &(&1 =~ ~r/\A[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\z/)) and
         List.last(labels) =~ ~r/[a-z]/,
       do: {:ok, name},
       else: :error
  end

  # Cloudflare's own form for a key (its "Token formats" page, 2026-12-31):
  # cfut_ (a person's) or cfat_ (an account's), 40 letters and numbers, a
  # checksum of 8. Older ones say nothing: 40 characters
  # (never on into the next one: a key pasted twice is that key, twice)
  @says_so ~r/cf[au]t_(?:(?!cf[au]t_)[A-Za-z0-9]){48,64}/
  @bearer ~r/\bBearer\s+([A-Za-z0-9_-]{40})(?![A-Za-z0-9_-])/
  @old ~r/\A([A-Za-z0-9_-]{40})\1*\z/
  @global ~r/\A(?:.*\bBearer\s+)?cfk_/s

  @doc """
  The limited key in what was pasted → `{:ok, key}`: alone, pasted twice,
  or with what was copied around it (Cloudflare's page has two copy
  buttons; the lower one copies an example command with the key in it).
  `:global`: the account's all-powerful key, never used here. `:error`: no
  whole key in it, or more than one.
  """
  def key(typed) when is_binary(typed) do
    typed = if String.valid?(typed), do: typed |> String.trim() |> unquoted(), else: ""

    found =
      cond do
        typed =~ @says_so -> Regex.scan(@says_so, typed)
        typed =~ @global -> [["cfk_"]]
        typed =~ ~r/cf[au]t_/ -> []
        typed =~ @old -> Regex.scan(@old, typed, capture: :all_but_first)
        true -> Regex.scan(@bearer, typed, capture: :all_but_first)
      end

    case found |> List.flatten() |> Enum.uniq() do
      ["cfk_"] -> :global
      [key] -> {:ok, key}
      _ -> :error
    end
  end

  # (quotes, and the marks a terminal can put around a paste)
  defp unquoted(typed),
    do:
      typed
      |> String.replace(~r/\e\[20[01]~/, "")
      |> String.trim()
      |> String.trim("\"")
      |> String.trim("'")

  @doc """
  `address` (as `address/1` gives it) connected with `key`, through the
  tunnel called `name`, opened with `secret` (base64, 32 bytes): both made
  by the installer and kept, so a second run finds the same one. → with
  `check`: the bot check's two keys, or `{:error, why}`.
  """
  def connect(address, key, name, secret) do
    with {:ok, zone} <- zone(address, key),
         :ok <- active(zone),
         :ok <- certificate(address, zone),
         {:ok, records} <- records(address, zone, key),
         {:ok, found} <- find(name, zone, key),
         :ok <- free(address, records, found),
         {:ok, id} <- tunnel(found, name, secret, zone, key),
         :ok <- point(address, records, id, zone, key) do
      {:ok, %{account: zone.account, id: id, check: check(address, zone, key)}}
    end
  end

  # ---------- the steps ----------

  # the domain the address is in: the longest name this key can see
  defp zone(address, key) do
    labels = String.split(address, ".")

    names = for n <- length(labels)..2//-1, do: labels |> Enum.take(-n) |> Enum.join(".")

    Enum.reduce_while(names, none(address), fn name, none ->
      case ask(:get, "/zones", key, [params: [name: name]], "Zone Read") do
        {:ok, [%{"id" => id, "name" => ^name, "account" => %{"id" => account}} = z | _]}
        when is_binary(id) and is_binary(account) ->
          {:halt,
           {:ok, %{id: id, name: name, account: account, status: z["status"], type: z["type"]}}}

        {:ok, []} ->
          {:cont, none}

        {:ok, _} ->
          {:halt, strange()}

        error ->
          {:halt, error}
      end
    end)
  end

  defp none(address),
    do:
      {:error,
       "This key can't see a domain for #{address}. The domain must be on your Cloudflare account, and the key must be allowed to use it (Zone policy)."}

  defp active(%{status: "active"}), do: :ok

  defp active(%{name: name, status: status}),
    do:
      {:error,
       "#{name} isn't active on Cloudflare yet (#{clean(status)}). Finish adding it on Cloudflare first."}

  # Cloudflare's free certificate covers the domain and one level under it
  # (Universal SSL); a partial setup gets one per address
  defp certificate(_, %{type: "partial"}), do: :ok

  defp certificate(address, %{name: name}) do
    if length(String.split(address, ".")) - length(String.split(name, ".")) <= 1,
      do: :ok,
      else:
        {:error,
         "#{address} is too deep for Cloudflare's free certificate: use #{name}, or one part before #{name}, like rides.#{name}."}
  end

  defp records(address, zone, key) do
    with {:ok, list} <-
           ask(
             :get,
             "/zones/#{zone.id}/dns_records",
             key,
             [params: [name: address]],
             "DNS Write"
           ) do
      if Enum.all?(list, &is_map/1),
        do: {:ok, Enum.filter(list, &goes?(&1, address != zone.name))},
        else: strange()
    end
  end

  # (NS under the domain: that name is another service's to answer for. The
  # domain's own NS say who answers for the domain, not where it goes)
  defp goes?(%{"type" => "NS"}, under), do: under
  defp goes?(record, _), do: record["type"] in @goes

  defp find(name, zone, key) do
    path = "/accounts/#{zone.account}/cfd_tunnel"

    case ask(:get, path, key, [params: [name: name, is_deleted: false]], tunnel_right()) do
      {:ok, list} ->
        found =
          Enum.find(list, &match?(%{"name" => ^name, "id" => id} when is_binary(id), &1))

        {:ok, found && found["id"]}

      error ->
        error
    end
  end

  # nothing there, or our own tunnel already
  defp free(_address, [], _id), do: :ok

  defp free(address, records, id) do
    if id && Enum.all?(records, &ours?(&1, id)) do
      :ok
    else
      there = Enum.map_join(records, ", ", &clean("#{&1["type"]} #{&1["content"]}"))

      {:error,
       "#{address} is already in use: it points to #{there}. Nothing was changed. Use another address — or, if nothing needs it any more, delete that DNS record on Cloudflare, then run this again."}
    end
  end

  defp ours?(record, id),
    do: record["type"] == "CNAME" and record["content"] == "#{id}.#{@tunnels}"

  defp tunnel(id, _, _, _, _) when is_binary(id), do: {:ok, id}

  defp tunnel(nil, name, secret, zone, key) do
    body = %{name: name, config_src: "local", tunnel_secret: secret}

    case ask(:post, "/accounts/#{zone.account}/cfd_tunnel", key, [json: body], tunnel_right()) do
      {:ok, %{"id" => id}} when is_binary(id) -> {:ok, id}
      {:ok, _} -> strange()
      error -> error
    end
  end

  defp point(_address, [_ | _], _id, _zone, _key), do: :ok

  defp point(address, [], id, zone, key) do
    body = %{type: "CNAME", name: address, content: "#{id}.#{@tunnels}", proxied: true}

    with {:ok, _} <-
           ask(:post, "/zones/#{zone.id}/dns_records", key, [json: body], "DNS Write"),
         do: :ok
  end

  defp tunnel_right, do: "Cloudflare Tunnel Write"

  # the bot check: the one made here before (its name and its address), or a
  # new one (GOOGLE_SETUP.md: the same by hand). Any other is left alone
  defp check(address, zone, key) do
    path = "/accounts/#{zone.account}/challenges/widgets"
    name = "#{address} sign-in"
    body = %{name: name, domains: [address], mode: "managed"}

    with {:ok, list} <- ask(:get, path, key, [params: [per_page: 1000]], check_right()),
         {:ok, widget} <- widget(Enum.find(list, &made?(&1, name, address)), path, key, body) do
      case widget do
        %{"sitekey" => site, "secret" => secret} ->
          if key?(site) and key?(secret),
            do: {:ok, %{site: site, secret: secret}},
            else: strange()

        _ ->
          strange()
      end
    end
    |> then(fn
      # (never "run this again" nor "copy it again": the installer goes on,
      # this step behind it — the key worked for all the others)
      {:error, why} ->
        {:error,
         why
         |> String.replace(~r/ (Run|Check) this .*\z/s, "")
         |> String.replace(~r/ Copy it again.*\z/s, " It needs the permission: #{check_right()}.")}

      made ->
        made
    end)
  end

  # (the list doesn't show its secret; asked for by itself, it does)
  defp widget(%{"sitekey" => site}, path, key, _) do
    if key?(site), do: ask(:get, "#{path}/#{site}", key, [], check_right()), else: strange()
  end

  defp widget(nil, path, key, body), do: ask(:post, path, key, [json: body], check_right())

  defp made?(%{"name" => name, "domains" => [address], "sitekey" => _}, name, address), do: true
  defp made?(_, _, _), do: false

  # (they go into the server's settings: letters, numbers, - and _ alone)
  defp key?(text), do: is_binary(text) and text =~ ~r/\A[A-Za-z0-9_-]{1,200}\z/

  defp check_right, do: "Turnstile Sites Write"

  # ---------- one ask ----------

  # `right`: the permission this step needs, said when Cloudflare refuses it
  defp ask(method, path, key, opts, right) do
    # (a POST never sent twice by itself: run again, it finds what it made)
    opts =
      [
        method: method,
        url: @api <> path,
        auth: {:bearer, key},
        retry: method == :get && :transient
      ] ++
        [retry_delay: 1_000, max_retries: 2, receive_timeout: 20_000, redirect: false] ++
        opts ++ Application.get_env(:hoodride, :tunnel_req, [])

    case Req.request(opts) do
      {:ok, %{status: status, body: %{"success" => true, "result" => result}}}
      when status in 200..299 and (is_list(result) or is_map(result)) ->
        # (one thing asked for by its own key is a map; a search is a list)
        if method == :get and opts[:params] != nil and not is_list(result),
          do: strange(),
          else: {:ok, result}

      {:ok, %{status: status, body: body}} when status >= 300 ->
        if status in [401, 403] or (status == 400 and code(body) in @key_codes),
          do:
            {:error,
             "Cloudflare refused this key (#{said(body, status)}). " <>
               if(unreadable?(body),
                 do: "Copy it again, with the small button right beside it — or make a new one.",
                 else: "It needs the permission: #{right}."
               )},
          else:
            {:error,
             "Cloudflare couldn't do it (#{said(body, status)}). Run this again in a moment."}

      {:ok, _} ->
        strange()

      {:error, _} ->
        {:error, "Cloudflare didn't answer. Check this server's connection, then run this again."}
    end
  end

  defp strange,
    do: {:error, "Cloudflare's answer couldn't be read. Run this again in a moment."}

  defp code(%{"errors" => [%{"code" => code} | _]}), do: code
  defp code(_), do: nil

  # the key itself not one it knows: nothing to do with what it may do (9109
  # is also said of one that's fine but may not do this: by its words)
  defp unreadable?(%{
         "errors" => [%{"code" => 9109, "message" => "Invalid access token" <> _} | _]
       }),
       do: true

  defp unreadable?(body), do: code(body) in [6003, 6111]

  defp said(%{"errors" => [%{"message" => message} | _]}, _) when is_binary(message),
    do: clean(message)

  defp said(_, status), do: "error #{status}"

  # what came from outside, safe for a terminal: no control characters, short
  defp clean(text) when is_binary(text) do
    if String.valid?(text),
      do: text |> String.replace(~r/[[:cntrl:]]/u, "") |> String.slice(0, 200),
      else: "?"
  end

  defp clean(_), do: "?"
end
