defmodule Hoodride.TokenPrune do
  @moduledoc """
  Expired sign-in records deleted once a day (owner, 2026-12-06).

  Before, everyone's were deleted only at start-up (every deploy), and one
  person's at their next sign-in or renewal: someone who stopped using the
  app kept a useless row until the next deploy — longer than the privacy
  policy promises ("expired records are deleted within a day",
  `Limits.token_prune_every_ms`). Expired rows never sign anyone in (every
  lookup checks the dates); this is about keeping the promise.

  Its own process, not the Sweeper: the Sweeper runs every minute, never
  touches the database and must never wait on it (a slow database would
  stall cars, requests and presence behind it). The delete finds expired
  rows through an index on each date (MULTI-INDEX OR — TokenPruneTest),
  never by reading every row: milliseconds on a normal day (the first pass
  after a long gap has more to delete).

    * the database refuses (a full disk, a lock): logged, tried again after
      `Limits.token_prune_retry_ms` — not a crash (anything else unexpected
      restarts this process alone);
    * the wall clock jumped since the last pass (a wrong clock corrected):
      that pass is skipped — a clock that ran ahead must never delete valid
      sign-ins (the Sweeper's own judgement: Sweeper.clock_jumped/2) — and
      tried again after `Limits.token_prune_retry_ms`;
    * memory needs nothing: the Sweeper drops expired sign-ins from it every
      minute.
  """
  use GenServer
  require Logger

  alias Hoodride.{Limits, SessionTokens, Sweeper}

  def start_link(opts) do
    every =
      Keyword.get(
        opts,
        :every_ms,
        Application.get_env(:hoodride, :token_prune_every_ms, Limits.token_prune_every_ms())
      )

    # (`prune`: the tests' stand-in for the delete — a refusal, say)
    prune = Keyword.get(opts, :prune, &SessionTokens.prune_expired/0)
    GenServer.start_link(__MODULE__, {every, prune}, name: Keyword.get(opts, :name, __MODULE__))
  end

  @impl true
  def init({every, prune}),
    do: {:ok, %{every: every, prune: prune, clock: clock(), timer: schedule(every, every)}}

  @impl true
  def handle_info(:prune, state) do
    now = clock()
    next = next_in(pass(state.clock, now, state.prune), state.every)
    {:noreply, %{state | clock: now, timer: schedule(state.every, next)}}
  end

  # anything else: ignored — a restart would reset the day's schedule
  def handle_info(_other, state), do: {:noreply, state}

  @doc false
  # when the next pass comes after this one's outcome: a day — or the retry,
  # after a refusal AND after a pass skipped on a jumped clock (waiting a
  # whole day then, expired rows could stay two: round 10 review)
  def next_in({:ok, _}, every), do: every
  def next_in({:retry, ms}, _every), do: ms
  def next_in(:skipped, _every), do: Limits.token_prune_retry_ms()

  @doc false
  # One pass, `then` and `now` as {wall_s, mono_s}; `prune` deletes:
  # {:ok, deleted} | :skipped (the clock jumped) | {:retry, ms} (refused)
  def pass(then, now, prune) do
    case Sweeper.clock_jumped(then, now) do
      {true, jump} ->
        Logger.warning(
          "sign-in: clock jumped #{jump} s since the last pass — expired sign-ins not deleted this time"
        )

        :skipped

      {false, _} ->
        case prune.() do
          {:ok, n} ->
            {:ok, n}

          {:error, why} ->
            retry = Limits.token_prune_retry_ms()

            Logger.warning(
              "sign-in: couldn't delete expired sign-ins (#{why}) — trying again in #{div(retry, 60_000)} min"
            )

            {:retry, retry}
        end
    end
  end

  # (:manual in the tests: they send :prune on purpose)
  defp schedule(:manual, _ms), do: nil
  defp schedule(_every, ms), do: Process.send_after(self(), :prune, ms)

  defp clock, do: {System.system_time(:second), System.monotonic_time(:second)}
end
