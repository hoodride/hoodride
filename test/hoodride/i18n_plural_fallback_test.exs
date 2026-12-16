defmodule Hoodride.I18nPluralFallbackTest do
  # (round 38) I18n.tn's two ways out when a translation is incomplete —
  # untested: the number's form missing → the language's "other"; no
  # usable form at all → English by the number. A made-up Russian catalog
  # for a moment, so not alongside other tests (async: false — run after
  # them, alone); the real one put back.
  use ExUnit.Case, async: false

  alias Hoodride.I18n

  @one "Reported by {count} person"
  @many "Reported by {count} people"

  setup do
    key = {I18n, "ru"}
    real = :persistent_term.get(key, nil)

    on_exit(fn ->
      if real, do: :persistent_term.put(key, real), else: :persistent_term.erase(key)
    end)

    %{key: key, id: @one <> <<0>> <> @many}
  end

  test "the number's form missing: the language's 'other'", %{key: key, id: id} do
    :persistent_term.put(key, %{id => %{"one" => "один: {count}", "other" => "другое: {count}"}})
    # (2 is "few" in Russian — not there)
    assert I18n.plural_category("ru", 2) == "few"
    assert I18n.tn("ru", @one, @many, 2) == "другое: 2"
    assert I18n.tn("ru", @one, @many, 1) == "один: 1"
  end

  test "no usable form (missing, empty): English by the number", %{key: key, id: id} do
    :persistent_term.put(key, %{id => %{"one" => "", "few" => "несколько: {count}"}})
    assert I18n.tn("ru", @one, @many, 1) == "Reported by 1 person"
    assert I18n.tn("ru", @one, @many, 5) == "Reported by 5 people"
    # (the one form there still used for its numbers)
    assert I18n.tn("ru", @one, @many, 3) == "несколько: 3"
    :persistent_term.put(key, %{})
    assert I18n.tn("ru", @one, @many, 2) == "Reported by 2 people"
  end
end
