defmodule Hoodride.RaceHooksTest do
  @moduledoc """
  The test-only pause points (Hoodride.RaceHooks, round 17): switched on
  only by config/test.exs — never in dev or a release, where `run/1` must
  do nothing.
  """
  use ExUnit.Case, async: true

  test "only config/test.exs switches the pause points on" do
    on =
      for f <- Path.wildcard("config/*.exs"),
          File.read!(f) =~ "race_hooks",
          do: Path.basename(f)

    assert on == ["test.exs"]
  end
end
