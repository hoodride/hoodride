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

  @doc """
  `address` (as `address/1` gives it) connected with `key`, through the
  tunnel called `name`, opened with `secret` (base64, 32 bytes): both made
  by the installer and kept, so a second run finds the same one.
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
      {:ok, %{account: zone.account, id: id}}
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
        if method == :get and not is_list(result), do: strange(), else: {:ok, result}

      {:ok, %{status: status, body: body}} when status >= 300 ->
        if status in [401, 403] or (status == 400 and code(body) in @key_codes),
          do:
            {:error,
             "Cloudflare refused this key (#{said(body, status)}). It needs the permission: #{right}."},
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
