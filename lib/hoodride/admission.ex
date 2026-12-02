defmodule Hoodride.Admission do
  @moduledoc """
  New people turned away while memory is short (owner, 2026-11-30: a cap
  that follows the server's memory, not a fixed number). Everyone already
  on keeps going; a NEW connection is answered "busy" with a window to come
  back in (HoodrideWeb.SessionGate) and closed. Never turned away: anyone
  still around (Hoodride.Presence — connected, back within the grace, in a
  ride, a request open): their things are still in memory, letting them
  back costs nothing, and a ride is never cut off.

  The standard (researched 2026-11-30, ARCHITECTURE.md "Memory: new people
  turned away"): shed cheaply and early, keep who's served (Google SRE,
  AWS load shedding); refuse new connections on memory (Envoy's overload
  manager, RabbitMQ's watermark); a margin and a minimum time on against
  flapping (Kubernetes eviction); a fixed backstop too (Envoy's edge best
  practices).

  Checked every second, on two readings:
    * the memory the app USES (`:erlang.memory(:total)`) — it falls as
      people leave. Not the process's size as Linux sees it: the VM keeps
      memory it freed, so that can stay up long after they've gone (and
      leaves out what's in swap);
    * what the MACHINE still has (Linux MemAvailable) — what the first
      misses: memory kept after use, swap, a deploy building beside it.
  On when the app uses `memory_refuse_share`% of RAM, or under
  `memory_refuse_available` is left; off only under BOTH resume levels and
  after `memory_refuse_hold_ms`. Each setting can be changed on the running
  server (read at every check). Not Linux (no /proc/meminfo): the share
  can't be judged — only the backstop and a test's forcing.
  """
  use GenServer

  require Logger

  alias Hoodride.Limits

  # how often the readings are taken (Envoy: every 250 ms; RabbitMQ: about
  # every second)
  @check_ms 1_000
  @mb 1024 * 1024

  # ---------- asked at every new connection ----------

  @doc "Turning new people away right now?"
  def shedding?, do: :atomics.get(flag(), 1) == 1

  @doc "Turn this person away? Only someone NEW, and only while memory is short or the backstop is reached."
  def refuse?(user_id) do
    (shedding?() or over_backstop?()) and not Hoodride.Presence.around?(user_id)
  end

  defp over_backstop? do
    Registry.count(Hoodride.SocketStamps) >= setting(:connections_max)
  end

  @doc "{min, max} ms: the app comes back at a random moment in it."
  def retry_window, do: {setting(:busy_retry_min_ms), setting(:busy_retry_max_ms)}

  # ---------- the decision (pure) ----------

  @doc """
  `state` %{on, since} → the next, from a reading %{used, total, available}
  (bytes; nil = not known), `now` (ms) and the settings.
  """
  def decide(%{on: false} = state, reading, now, s) do
    if short?(reading, s.refuse_share, s.refuse_available, :refuse),
      do: %{on: true, since: now},
      else: state
  end

  def decide(%{on: true, since: since} = state, reading, now, s) do
    if now - since >= s.hold_ms and
         not short?(reading, s.resume_share, s.resume_available, :resume),
       do: %{on: false, since: nil},
       else: state
  end

  # refuse: at the share or more, or under the bytes. Resume: clear only
  # under the share and over the bytes
  defp short?(r, share, bytes, way) do
    over_share =
      is_integer(r[:used]) and is_integer(r[:total]) and r.total > 0 and
        r.used * 100 >= share * r.total

    under_bytes =
      is_integer(r[:available]) and
        if(way == :refuse, do: r.available < bytes, else: r.available <= bytes)

    over_share or under_bytes
  end

  @doc "/proc/meminfo's MemTotal and MemAvailable, in bytes (nil when missing)."
  def parse_meminfo(text) do
    %{total: kb(text, "MemTotal"), available: kb(text, "MemAvailable")}
  end

  defp kb(text, field) do
    case Regex.run(~r/^#{field}:\s+(\d+) kB/m, text) do
      [_, n] -> String.to_integer(n) * 1024
      _ -> nil
    end
  end

  # ---------- the check, every second ----------

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc false
  # the flag every connection reads (one atomic: no message, no copy)
  def init_table do
    :persistent_term.put({__MODULE__, :flag}, :atomics.new(1, []))
    :ok
  end

  defp flag, do: :persistent_term.get({__MODULE__, :flag})

  @impl true
  def init(_) do
    # (tests: off — `config :hoodride, admission_checks: false` — their
    # check_now and force alone, never a tick between a test's setting and
    # its check, nor a short test machine telling every test "busy")
    if Application.get_env(:hoodride, :admission_checks, true), do: schedule()
    {:ok, %{on: false, since: nil}}
  end

  @doc false
  # tests and journeys: one check now (with :admission_reading set)
  def check_now, do: GenServer.call(__MODULE__, :check)

  @doc false
  # tests and journeys: on or off at once, whatever memory says
  def force(on?), do: GenServer.call(__MODULE__, {:force, on?})

  @doc false
  def reset, do: force(false)

  @impl true
  def handle_info(:check, state) do
    schedule()
    {:noreply, check(state)}
  end

  @impl true
  def handle_call(:check, _from, state), do: {:reply, :ok, check(state)}

  def handle_call({:force, on?}, _from, _state) do
    :atomics.put(flag(), 1, if(on?, do: 1, else: 0))
    {:reply, :ok, %{on: on?, since: if(on?, do: now())}}
  end

  defp schedule, do: Process.send_after(self(), :check, @check_ms)

  defp check(state) do
    reading = read()
    next = decide(state, reading, now(), settings())
    # written at EVERY check, not only on a change: the flag outlives this
    # process (made once, before it starts) — restarted while on, it began
    # "off" and never wrote it again, everyone new told busy for good
    # (review 2026-12-01)
    :atomics.put(flag(), 1, if(next.on, do: 1, else: 0))
    if next.on != state.on, do: say(next.on, reading)
    next
  rescue
    # a reading that fails: as it was — never on because of it
    _ -> state
  end

  defp say(true, r),
    do: Logger.warning("memory: refusing new connections — #{numbers(r)}")

  defp say(false, r),
    do: Logger.warning("memory: accepting new connections again — #{numbers(r)}")

  defp numbers(r),
    do: "used #{mb(r[:used])} MB of #{mb(r[:total])} MB, #{mb(r[:available])} MB available"

  defp mb(nil), do: "?"
  defp mb(bytes), do: div(bytes, @mb)

  defp read do
    case Application.get_env(:hoodride, :admission_reading) do
      fun when is_function(fun, 0) ->
        fun.()

      _ ->
        info =
          case File.read("/proc/meminfo") do
            {:ok, text} -> parse_meminfo(text)
            _ -> %{total: nil, available: nil}
          end

        Map.put(info, :used, :erlang.memory(:total))
    end
  end

  defp settings do
    %{
      refuse_share: setting(:memory_refuse_share),
      resume_share: setting(:memory_resume_share),
      refuse_available: setting(:memory_refuse_available),
      resume_available: setting(:memory_resume_available),
      hold_ms: setting(:memory_refuse_hold_ms)
    }
  end

  defp setting(name), do: Application.get_env(:hoodride, name, apply(Limits, name, []))

  defp now, do: System.monotonic_time(:millisecond)
end
