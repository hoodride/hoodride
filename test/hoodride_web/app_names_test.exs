defmodule HoodrideWeb.AppNamesTest do
  @moduledoc """
  One function per name in each of the page's scripts. They're classic
  scripts: a second `function x()` at the top level silently replaces the
  first everywhere, with no error. The report dialog's `reportError(text)`
  replaced the app's error reporter of the same name, and no crash
  reached the server (the errorreport journey caught it, admin batch 2).
  """
  use ExUnit.Case, async: true

  @moduletag db: false

  test "no top-level function is declared twice in a script" do
    for f <- Path.wildcard("priv/static/*.js"),
        not String.starts_with?(Path.basename(f), "i18n-"),
        Path.basename(f) not in ~w(maplibre-gl.js phoenix.min.js h3-js.umd.js bowser.js idiomorph.min.js) do
      names =
        Regex.scan(~r/^(?:async\s+)?function\s*\*?\s*([A-Za-z_$][\w$]*)\s*\(/m, File.read!(f),
          capture: :all_but_first
        )
        |> List.flatten()

      twice = names -- Enum.uniq(names)
      assert twice == [], "#{f}: declared twice — #{inspect(Enum.uniq(twice))}"
    end
  end

  # (round 8) the page's scripts share ONE scope: a name declared in two of
  # them replaces just as silently
  test "no top-level function is declared in two of the page's scripts" do
    vendor = ~w(maplibre-gl.js phoenix.min.js h3-js.umd.js bowser.js idiomorph.min.js)

    files =
      Regex.scan(~r/<script[^>]*src="\/?([^"?]+\.js)/, File.read!("priv/static/index.html"),
        capture: :all_but_first
      )
      |> List.flatten()
      |> Enum.map(&Path.basename/1)
      |> Enum.uniq()
      |> Enum.reject(&(&1 in vendor or String.starts_with?(&1, "i18n-")))

    assert "app.js" in files

    names =
      for f <- files,
          path = Path.join("priv/static", f),
          File.exists?(path),
          n <-
            Regex.scan(
              ~r/^(?:async\s+)?function\s*\*?\s*([A-Za-z_$][\w$]*)\s*\(/m,
              File.read!(path),
              capture: :all_but_first
            )
            |> List.flatten()
            |> Enum.uniq(),
          do: {n, f}

    twice =
      names
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.filter(fn {_, fs} -> length(fs) > 1 end)

    assert twice == [], "declared in two scripts: #{inspect(twice)}"
  end
end
