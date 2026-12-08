defmodule Hoodride.Rides.Hidden do
  @moduledoc """
  A ride's private value — the trip (typed addresses, note, exact points)
  and the meeting pin — in a wrapper that never prints, as
  `Hoodride.Rides.Positions`: a crash with no matching clause prints the
  callback's arguments, the whole state, and `:sys.get_state` returns it as
  is — `format_status` reaches neither (round N3 review, 2026-12-05).
  `nil` stays `nil`: whether there is one is kept.
  """
  defstruct [:value]

  def wrap(nil), do: nil
  def wrap(value), do: %__MODULE__{value: value}

  def unwrap(nil), do: nil
  def unwrap(%__MODULE__{value: value}), do: value

  defimpl Inspect do
    def inspect(_hidden, _opts), do: "#Hidden<redacted>"
  end
end
