defmodule Hoodride.Updates do
  @moduledoc """
  Updates from the admin panel (wizard part 2, owner 2026-12-25): the app
  only ASKS — it never runs anything as root (hoodride.service:
  NoNewPrivileges). Asking is one empty file in its own folder
  (`/var/lib/hoodride/update-request`); systemd sees it
  (deploy/hoodride-update.path) and starts the root-owned updater
  (deploy/update.sh), which removes it and installs the NEWEST release,
  writing each step to a status file in its own folder
  (`/var/lib/hoodride-update/status`) — read here, never written.

  The paths come from the config (`:updates` — set in config/runtime.exs
  for a server; none: updates aren't set up here, a developer's machine).
  """

  @steps ~w(check download verify settings install copy changes start health)
  # (the 80-item check, C11) a run carrying a copy first asks the app if it
  # answers — its own step, before the list (update.sh's "answers")
  @all_steps ["answers" | @steps]
  @states ~w(running done newest switched_back down not_stopped left_stopped failed built_here
              interrupted)
  # the last Check for updates' answer (round P1 — ETS, not persistent_term:
  # Erlang's docs keep that for terms that rarely change — each put is a
  # global GC)
  @checked :hoodride_update_check
  @version ~r/\A20\d{2}\.(1[0-2]|[1-9])\.(0|[1-9]\d*)\z/
  # GitHub's newest release of the project (its REST API: no key needed)
  @latest "https://api.github.com/repos/hoodride/hoodride/releases/latest"

  @doc "The last check's table — made once, at the app's start (Hoodride.Application)."
  def init_table do
    Hoodride.ETS.new(@checked, [:named_table, :public, :set, read_concurrency: true])
    :ok
  end

  @doc "The updater's steps, in order (deploy/update.sh's)."
  def steps, do: @steps

  @doc "This running app's version (mix.exs)."
  def running, do: to_string(Application.spec(:hoodride, :vsn))

  @doc """
  Updates set up on this server: the updater's status folder there
  (setup.sh makes it) and this app told where to ask.
  """
  def set_up? do
    case paths() do
      %{status: status, request: request} when is_binary(status) and is_binary(request) ->
        File.dir?(Path.dirname(status))

      _ ->
        false
    end
  end

  @doc """
  This version was installed from a release (fetch_release.sh's RELEASE
  file names it) — the updater updates only these: a version built on the
  server is the admin's own code (deploy.sh).
  """
  def released? do
    with %{release: path} when is_binary(path) <- paths(),
         {:ok, text} <- read_small(path) do
      String.trim(text) == running()
    else
      _ -> false
    end
  end

  @doc """
  The updater's last run, as its status file says — only its known words
  (anything else in it: no status at all) → a map, or nil. A run still
  "running" from an EARLIER boot (its boot_id isn't this one's) was cut
  off by a reboot or power loss: "interrupted" (round P1 — a stale "in
  progress" told by the boot it began in).
  """
  def status do
    with %{status: path} when is_binary(path) <- paths(),
         {:ok, text} <- read_small(path),
         %{} = s <- parse(text) do
      # Never when this boot's id can't be read: a live update is never
      # called stopped on a guess. ("down" stays as it is — said in the past
      # tense, true whatever came after: round P3)
      now = boot_id()

      if s.state == "running" and s.boot != "" and now != "" and s.boot != now,
        do: %{s | state: "interrupted"},
        else: s
    else
      _ -> nil
    end
  end

  # this boot's id (the kernel's; config :update_boot_id for the tests)
  # (reviewed for Sobelow: a fixed path from config, never from a request)
  # sobelow_skip ["Traversal.FileModule"]
  defp boot_id do
    path = Application.get_env(:hoodride, :update_boot_id, "/proc/sys/kernel/random/boot_id")

    case File.read(path) do
      {:ok, text} -> String.trim(text)
      _ -> ""
    end
  end

  @doc false
  def parse(text) do
    fields =
      for line <- String.split(text, "\n", trim: true),
          [key, value] <- [String.split(line, "=", parts: 2)],
          into: %{},
          do: {key, value}

    with id when is_binary(id) <- fields["id"],
         true <- id =~ ~r/\A\d+-\d+\z/,
         state when state in @states <- fields["state"],
         step when step in @all_steps <- fields["step"],
         from <- fields["from"] || "",
         to <- fields["to"] || "",
         boot <- fields["boot"] || "",
         true <- from == "" or from =~ @version,
         true <- to == "" or to =~ @version,
         true <- boot =~ ~r/\A[0-9a-f-]{0,64}\z/ do
      %{id: id, state: state, step: step, from: from, to: to, boot: boot}
    else
      _ -> nil
    end
  end

  @doc """
  Asks for an update: the empty request file (systemd starts the updater).
  → :ok | {:error, reason}. Not set up here: {:error, :not_set_up}.
  """
  # (reviewed for Sobelow: the fixed path in config/runtime.exs, never
  # from a request)
  # sobelow_skip ["Traversal.FileModule"]
  def request do
    if set_up?() do
      File.write(paths().request, "")
    else
      {:error, :not_set_up}
    end
  end

  @doc """
  The newest released version, from GitHub (its newest release: never a
  draft or a pre-release) → {:ok, "2026.12.1"} | :error. Asked only when
  an admin asks (Check for updates); the answer kept for the page.
  """
  def check do
    # (the 80-item check, C1 — GitHub: 60 unauthenticated asks an hour per
    # address, shared with the updater's own; its REST best practices: poll
    # as efficiently as possible) a recent answer is the answer — asked
    # again only once it's older than the reuse time (a clock set back:
    # asked). (Tests run with it 0: config/test.exs)
    reuse =
      Application.get_env(
        :hoodride,
        :update_check_reuse_s,
        Hoodride.Limits.admin_update_check_reuse_s()
      )

    now = System.os_time(:second)

    # (review of 2026.12.6 — GitHub's best practices: wait when it refuses,
    # 403 or 429; any other failure — a dropped line, its own error — is no
    # reason to: asked again, never "couldn't get" said for an ask not made)
    case last_check() do
      {{:ok, _} = result, at} when at <= now and now - at < reuse ->
        result

      _ ->
        case :ets.lookup(@checked, :refused) do
          [{:refused, at}] when at <= now and now - at < reuse -> :error
          _ -> ask_github()
        end
    end
  end

  @doc """
  As `check/0`, GitHub asked now whatever the last answer's age: for the
  Update tap itself — the version tapped judged against the newest at that
  moment (CWE-367: checked at the use; test-gap review, 2026-12-29: a
  reused answer let a newer one, just out, be installed unsaid). One ask a
  tap, behind a recent Google confirmation.
  """
  def check_now, do: ask_github()

  defp ask_github do
    url = Application.get_env(:hoodride, :update_latest_url, @latest)

    opts =
      [
        headers: [
          {"accept", "application/vnd.github+json"},
          {"x-github-api-version", "2022-11-28"}
        ],
        receive_timeout: Hoodride.Limits.admin_update_check_ms(),
        connect_options: [timeout: Hoodride.Limits.admin_update_check_ms()],
        retry: false,
        # (round P1 — GitHub: a renamed project's API address redirects,
        # 301 or 307; follow them) a few hops at most
        max_redirects: 5
      ] ++ Application.get_env(:hoodride, :update_req, [])

    now = System.os_time(:second)

    result =
      case Req.get(url, opts) do
        {:ok, %{status: 200, body: %{"tag_name" => "v" <> version}}} ->
          if version =~ @version, do: {:ok, version}, else: :error

        {:ok, %{status: status}} when status in [403, 429] ->
          :ets.insert(@checked, {:refused, now})
          :error

        _ ->
          :error
      end

    # (a failure never takes a good answer's place: it's still the newest as
    # of its own time, which the page says)
    if result != :error or not match?({{:ok, _}, _}, last_check()),
      do: :ets.insert(@checked, {:last, result, now})

    result
  rescue
    _ -> :error
  end

  @doc "The last check's answer and when ({result, unix seconds}), or nil."
  def last_check do
    case :ets.lookup(@checked, :last) do
      [{:last, result, at}] -> {result, at}
      [] -> nil
    end
  end

  @doc false
  def forget_check do
    :ets.delete(@checked, :refused)
    :ets.delete(@checked, :last)
  end

  @doc """
  (round P6 — an idempotent claim: one atomic add-if-absent, before any side
  effect) Claims the request to come for the run after `before` (the last
  run's id, or "none") → :ok, or :already when another admin claimed it and
  that run hasn't been seen yet — systemd takes the request within
  milliseconds, before the run writes "running": a second request then
  starts a second run when the first ends (retrying an update that
  switched back). Held until a new run is seen (the last run another) or
  for the time a run has to begin (Limits.admin_update_start_ms — after it
  the page says it didn't start, and Update is asked afresh).
  """
  def claim(before, now_ms \\ System.monotonic_time(:millisecond)) do
    # (round P8) each claim its own reference: let go, only ever that one
    ref = make_ref()
    mine = {:asked, before, now_ms, ref}
    hold = Hoodride.Limits.admin_update_start_ms()

    if :ets.insert_new(@checked, mine) do
      {:ok, ref}
    else
      case :ets.lookup(@checked, :asked) do
        [{:asked, ^before, at, _}] when now_ms - at < hold ->
          :already

        # its run seen, or its time over: replaced — only if still the same
        # one (compare-and-swap: two admins here at once, one wins)
        [old] ->
          if :ets.select_replace(@checked, [{old, [], [{:const, mine}]}]) == 1,
            do: {:ok, ref},
            else: claim(before, now_ms)

        # let go meanwhile: claimed afresh
        [] ->
          claim(before, now_ms)
      end
    end
  end

  @doc """
  The claim `claim/2` gave (its reference) let go — its request couldn't be
  made: Update asked afresh at once. Only that claim: never one another admin
  made since (round P8).
  """
  def unclaim(ref), do: :ets.match_delete(@checked, {:asked, :_, :_, ref})

  @doc false
  def forget_ask, do: :ets.delete(@checked, :asked)

  @doc """
  (round P11 — an unknown status is not an ending: reported as it is) a
  status file there that can't be read — a word this app doesn't know (an
  updater of another version), too big, not a plain file: an update's
  progress unknown, never taken for "no run".
  """
  def unreadable? do
    case paths() do
      %{status: path} when is_binary(path) ->
        status() == nil and match?({:ok, _}, File.lstat(path))

      _ ->
        false
    end
  end

  @doc "a newer than b (versions as YEAR.MONTH.COUNT)."
  def newer?(a, b) when is_binary(a) and is_binary(b) do
    with {:ok, va} <- Version.parse(a), {:ok, vb} <- Version.parse(b) do
      Version.compare(va, vb) == :gt
    else
      _ -> false
    end
  end

  defp paths do
    case Application.get_env(:hoodride, :updates) do
      list when is_list(list) -> Map.new(list)
      _ -> %{}
    end
  end

  # a file the updater (root) or a release wrote: a few bytes at most —
  # never a link followed, never a big read
  # (reviewed for Sobelow: only the fixed status/RELEASE paths from config)
  # sobelow_skip ["Traversal.FileModule"]
  defp read_small(path) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :regular, size: size}} ->
        if size <= Hoodride.Limits.admin_update_status_bytes(),
          do: File.read(path),
          else: {:error, :not_small_file}

      {:ok, _} ->
        {:error, :not_small_file}

      other ->
        other
    end
  end
end
