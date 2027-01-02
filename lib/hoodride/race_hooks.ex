defmodule Hoodride.RaceHooks do
  @moduledoc """
  Pause points for tests that force a race (round 17): `run(name)` between
  a check and the write that depends on it — a test sets a function there
  that does the other side's work in that very gap, so the bad order
  happens every run (test/hoodride/ban_signup_race_test.exs).

  Compiled in only when `config :hoodride, race_hooks: true` (config/
  test.exs): anywhere else `run/1` does nothing and costs nothing.
  """

  if Application.compile_env(:hoodride, :race_hooks, false) do
    def run(name) do
      case :persistent_term.get({__MODULE__, name}, nil) do
        fun when is_function(fun, 0) -> fun.()
        _ -> :ok
      end

      :ok
    end

    def set(name, fun) when is_function(fun, 0),
      do: :persistent_term.put({__MODULE__, name}, fun)

    def clear do
      for name <- [
            :ban_checked,
            :signup_checked,
            :now_of,
            :dismissed_sent,
            :carry_read,
            :keep_checked,
            :kept_code,
            :unblock_found,
            :drop_kept_of,
            :removing_admin,
            :opening
          ],
          do: :persistent_term.erase({__MODULE__, name})

      :ok
    end
  else
    def run(_name), do: :ok
  end
end
