defmodule Hoodride.Accounts do
  @moduledoc "The one durable thing: who exists."

  import Ecto.Query
  alias Hoodride.Repo
  alias Hoodride.Accounts.User

  def get_user(id), do: Repo.get(User, id)

  @doc """
  A user for a long-lived process (a ride starting, a tap on the map): the
  user, nil (no such account) — or `{:error, :unavailable}` when the
  database can't answer under overload (the pool refusing a request,
  SQLite busy), so the caller carries on instead of crashing. Only those
  two: any other error is a bug and still raises. (`:user_lookup` swaps the
  lookup — tests use it to make the database fail.)
  """
  def profile(id) do
    Application.get_env(:hoodride, :user_lookup, &get_user/1).(id)
  rescue
    e -> if Hoodride.Repo.down?(e), do: {:error, :unavailable}, else: reraise(e, __STACKTRACE__)
  end

  @doc """
  How long to wait before asking the database again after it couldn't
  answer: the pool's own patience (`queue_target` — how long it lets a
  request queue before it starts refusing), so the two stay in step.
  """
  def retry_wait_ms do
    Application.get_env(:hoodride, Hoodride.Repo, [])[:queue_target] || 1_000
  end

  @doc """
  The wait TOLD to someone asked to try again (a "busy" answer's
  `retry_ms`): retry_wait_ms/0 spread ±20% — everyone told the same wait
  asked again on one beat, at a database already struggling (owner,
  2026-11-20).
  """
  def retry_spread_ms, do: round(retry_wait_ms() * (0.8 + :rand.uniform() * 0.4))

  @doc """
  Save a driver's car (ARCHITECTURE.md "Your car"): `{:ok, car}`,
  `{:error, :invalid, fields}` (which of "color", "make", "model" are
  wrong — nothing changed), or `{:error, :unavailable}` when the database
  couldn't answer. No such account: `{:error, :unavailable}` too (it was
  signed in a moment ago; it's being deleted).
  """
  def set_car(user_id, attrs) do
    with %User{} = u <- get_user(user_id) do
      case u |> User.car_changeset(attrs) |> Repo.update() do
        {:ok, u} ->
          {:ok, car(u)}

        {:error, cs} ->
          {:error, :invalid, Enum.map(Keyword.keys(cs.errors), &car_field/1) |> Enum.uniq()}
      end
    else
      nil -> {:error, :unavailable}
    end
  rescue
    e -> if Hoodride.Repo.down?(e), do: {:error, :unavailable}, else: reraise(e, __STACKTRACE__)
  end

  @doc """
  May this account go online? A car AND a way riders can pay (owner,
  2026-12-02: as the car — "Payment I accept"). → `true`, `:not_approved`
  (approvals on and not approved: Hoodride.Approvals), `:no_car` (asked
  first), `:no_payment`, or `{:error, :unavailable}` (the database couldn't
  answer). Neither car nor payments can be removed once saved (a car needs
  all three fields; payments 1 to 5); a `true` can still end by a reject or
  an approvals change — those disconnect the driver (Hoodride.Approvals), so
  the `:ready` the connection keeps never outlives it.
  """
  def ready_to_drive?(user_id) do
    Application.get_env(:hoodride, :car_lookup, &ready_on_file/1).(user_id)
  rescue
    e -> if Hoodride.Repo.down?(e), do: {:error, :unavailable}, else: reraise(e, __STACKTRACE__)
  end

  # (and, with approvals on — Hoodride.Approvals — an admin's OK: read from
  # the same row; `:not_approved` before the car is asked, so an applicant
  # isn't sent to fill in a car first)
  defp ready_on_file(user_id) do
    case Repo.get(User, user_id) do
      nil -> :no_car
      u -> ready(u, Hoodride.Approvals.may_drive?(u))
    end
  end

  defp ready(_u, false), do: :not_approved
  defp ready(%User{car_make: nil}, true), do: :no_car
  defp ready(%User{payments: p}, true) when p in [nil, []], do: :no_payment
  defp ready(_u, true), do: true

  @doc """
  Save a driver's payment methods (Hoodride.Payments) → `{:ok, tags}`
  (tidied), `{:error, :invalid, reason}` — `:count`, `:bad`, or
  `[{index, why}]` — nothing changed; or `{:error, :unavailable}`.
  """
  def set_payments(user_id, tags) do
    with {:ok, tidy} <- Hoodride.Payments.check(tags),
         {1, _} <-
           Repo.update_all(from(u in User, where: u.id == ^user_id), set: [payments: tidy]) do
      {:ok, tidy}
    else
      {:error, why} -> {:error, :invalid, why}
      # no such account (it was signed in a moment ago: it's being deleted)
      {0, _} -> {:error, :unavailable}
    end
  rescue
    e -> if Hoodride.Repo.down?(e), do: {:error, :unavailable}, else: reraise(e, __STACKTRACE__)
  end

  @doc "A driver's payment methods as riders read them (`[]` when none)."
  def payments(%User{payments: p}) when is_list(p), do: p
  def payments(_), do: []

  @doc "A driver's own car and payment methods (Settings, going online) → `{:ok, %{car, payments}}`."
  def driving_profile(user_id) do
    u = get_user(user_id)
    {:ok, %{car: car(u), payments: payments(u)}}
  rescue
    e -> if Hoodride.Repo.down?(e), do: {:error, :unavailable}, else: reraise(e, __STACKTRACE__)
  end

  @doc """
  The account agrees to the current Terms of Use (Hoodride.Terms): when and
  which version are saved — the proof. `:ok`, or `{:error, :unavailable}`
  when the database couldn't answer (or the account is gone: it's being
  deleted) — nothing saved, the app says "try again".
  """
  def agree_to_terms(user_id, at_ms \\ System.system_time(:millisecond)) do
    case from(u in User, where: u.id == ^user_id)
         |> Repo.update_all(
           set: [terms_accepted_at: at_ms, terms_version: Hoodride.Terms.version()]
         ) do
      {1, _} -> :ok
      {0, _} -> {:error, :unavailable}
    end
  rescue
    e -> if Hoodride.Repo.down?(e), do: {:error, :unavailable}, else: reraise(e, __STACKTRACE__)
  end

  @doc "A driver's own car (Settings): `{:ok, car | nil}`, or `{:error, :unavailable}`."
  def car_of(user_id) do
    {:ok, user_id |> get_user() |> car()}
  rescue
    e -> if Hoodride.Repo.down?(e), do: {:error, :unavailable}, else: reraise(e, __STACKTRACE__)
  end

  @doc ~s(What riders read: "Gray Honda Civic" — or nil, none set \(the app says "Driver"\).)
  # "Other" is no color to look for: just "Honda Civic"
  def car_label(%User{car_color: "Other", car_make: m, car_model: mo})
      when is_binary(m) and is_binary(mo),
      do: "#{m} #{mo}"

  def car_label(%User{car_color: c, car_make: m, car_model: mo})
      when is_binary(c) and is_binary(m) and is_binary(mo),
      do: "#{c} #{m} #{mo}"

  def car_label(_), do: nil

  @doc """
  The car as its parts — `%{color, make, model}`, or nil (none set): the
  app writes the description in the reader's language, in that language's
  order ("Nissan Altima blanco" — HoodCar.describe). `car_label/1` is the
  English, still sent for a copy of the app from before (languages, stage 2b).
  """
  def car_parts(%User{car_color: c, car_make: m, car_model: mo})
      when is_binary(c) and is_binary(m) and is_binary(mo),
      do: %{color: c, make: m, model: mo}

  def car_parts(_), do: nil

  defp car(%User{car_color: c, car_make: m, car_model: mo} = u) when is_binary(c),
    do: %{color: c, make: m, model: mo, label: car_label(u)}

  defp car(_), do: nil

  defp car_field(:car_color), do: "color"
  defp car_field(:car_make), do: "make"
  defp car_field(:car_model), do: "model"

  @doc "The photo an account has now (nil if none, or no such account) — sign-in keeps it if unchanged."
  def photo_of(provider, provider_id) do
    Repo.one(
      from(u in User,
        where: u.provider == ^provider and u.provider_id == ^provider_id,
        select: u.photo
      )
    )
  end

  @doc "Every profile photo of ours in use (Hoodride.Avatars' start-up clean-up)."
  def photos_in_use do
    from(u in User, where: like(u.photo, "/avatars/%"), select: u.photo)
    |> Repo.all()
    |> MapSet.new()
  end

  @doc """
  Several people at once, in ONE query: `{:ok, %{id => user}}` (an id with
  no account is simply absent), or `{:error, :unavailable}` when the
  database couldn't answer — only that; a bug still raises. (/api/state and
  reveal used to look each person up on their own.) The `:user_lookup` test
  seam, when set, stands in for the database id by id — a failure for any
  of them fails the whole lookup, as one query would.
  """
  def profiles(ids) do
    ids = Enum.uniq(ids)

    found =
      case Application.get_env(:hoodride, :user_lookup) do
        nil when ids == [] -> []
        nil -> Repo.all(from(u in User, where: u.id in ^ids))
        lookup -> for id <- ids, u = lookup.(id), u != nil, do: u
      end

    {:ok, Map.new(found, &{&1.id, &1})}
  rescue
    e -> if Hoodride.Repo.down?(e), do: {:error, :unavailable}, else: reraise(e, __STACKTRACE__)
  end

  @doc """
  Sign the account out everywhere: every older session and socket token
  stops working. `:ok`, or `{:error, :failed}` when the database couldn't —
  then nothing changed.
  """
  def mark_logged_out(user_id) do
    # Every sign-in token of the account deleted (Hoodride.SessionTokens),
    # under the account's lock, the database FIRST. That alone refuses
    # everything the account's devices hold: a request names its token, a
    # live-connection pass names the token it came from (HoodrideWeb.Auth).
    # If the database can't, NOTHING changes and the caller says so: a
    # sign-out the server couldn't make is a failed sign-out (OWASP), never
    # a half one. (No sign-out record is kept: the old denylist,
    # Hoodride.SignOuts, had no reader left once passes named their token —
    # and a sign-in/delete loop piled its rows up. Removed 2026-11-12.)
    case Hoodride.SessionTokens.revoke_all(user_id) do
      {:ok, _at} -> :ok
      {:error, :failed} -> {:error, :failed}
    end
  end

  @doc """
  The name strangers see: a FIRST name, as ride apps show — from the
  provider (name and photo can't be changed in Hood Ride; Google/Facebook own
  and moderate them, and a change there arrives at the next sign-in).

  The provider's own first-name field (Google `given_name`) — not a split of
  the full name ("Mary Ann Smith" is "Mary Ann"; family-name-first names
  would split wrong); without it, the full name's first word; without that,
  "Neighbor" — never the email (the old fallback showed it to strangers).
  Controls and format characters (zero-width, BOM, direction overrides and
  isolates — they fake or hide names) are dropped; NFC; spaces collapsed;
  at most 30 graphemes. The full name isn't stored.
  """
  def first_name(given, full) do
    case clean(given) do
      "" ->
        case full |> clean() |> String.split(" ", parts: 2) do
          [word | _] when word != "" -> word
          _ -> "Neighbor"
        end

      name ->
        name
    end
  end

  defp clean(nil), do: ""

  defp clean(text) when is_binary(text) do
    text
    |> String.replace(~r/[\p{Cc}\p{Cf}]/u, "")
    |> :unicode.characters_to_nfc_binary()
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
    |> String.slice(0, 30)
  end

  defp clean(_), do: ""

  @doc "Find-or-create a user from an OAuth profile, refreshing name/photo on each login."
  def upsert_oauth_user(attrs, id_source \\ &random_id/0) do
    case Repo.one(by_provider(attrs)) do
      nil ->
        create(attrs, id_source)

      # (round 19: a hand-over of blocks missed when the account was made —
      # the database busy just after it was written, the sign-in "try
      # again" — done at the next sign-in: carry/1 finds rows only then)
      user ->
        user
        |> User.oauth_changeset(attrs)
        |> Ecto.Changeset.change(signed_in_code(user))
        |> Repo.update()
        |> carried()
    end
  end

  defp by_provider(attrs),
    do:
      from(u in User,
        where: u.provider == ^attrs.provider and u.provider_id == ^attrs.provider_id
      )

  # RANDOM ids, not a count: every car and hand on the map carries its
  # owner's id, and sequential ids would tell anyone how many users exist
  # and how fast that grows (the "German tank problem"). Within JavaScript's
  # exact-integer range (2^53), and above 2^32 so they never meet the small
  # ids test fixtures use. Not a secret (that's what access checks are
  # for), just not a counter.
  @id_min 4_294_967_296
  @id_span 9_007_199_254_740_991 - @id_min

  @doc false
  def random_id do
    <<n::unsigned-size(64)>> = :crypto.strong_rand_bytes(8)
    @id_min + rem(n, @id_span)
  end

  # at a sign-in (owner, 2026-12-18): its code filled in (an account from
  # before the codes — the daily pass fills the rest), and a sign-in banned
  # meanwhile — its deleted account's, by an admin — banned here too, with
  # its reason (a banned sign-in is banned everywhere: round 16)
  defp signed_in_code(%User{provider: p, provider_id: pid} = user) do
    # (made now, never one kept: SECRET_KEY_BASE changed since, a ban made
    # after it must still match — round 17)
    code = %{sign_in_hash: Hoodride.Moderation.sign_in_hash(p, pid)}

    case user.banned_at == nil && Hoodride.Moderation.ban_marker(p, pid) do
      {at, reason} -> Map.merge(code, %{banned_at: at, ban_reason: reason, banned_by: "returned"})
      _ -> code
    end
  end

  @doc """
  Accounts from before the sign-in codes (owner, 2026-12-18): each one's
  code filled in, `limit` at a time → how many (the daily pass —
  Hoodride.TokenPrune; a sign-in fills its own).
  """
  def fill_sign_in_codes(limit \\ 1000) do
    from(u in User,
      where: is_nil(u.sign_in_hash),
      limit: ^limit,
      select: {u.id, u.provider, u.provider_id}
    )
    |> Repo.all()
    |> Enum.count(fn {id, p, pid} ->
      {n, _} =
        from(u in User, where: u.id == ^id and is_nil(u.sign_in_hash))
        |> Repo.update_all(set: [sign_in_hash: Hoodride.Moderation.sign_in_hash(p, pid)])

      n == 1
    end)
  end

  # Two different clashes, two different meanings:
  #   - the random id is taken (astronomically rare) → draw another;
  #   - the same person was created a moment ago by a parallel login (a
  #     double tap, two tabs) → that user IS the answer.
  defp create(attrs, id_source, tries \\ 3) do
    # (a sign-in banned before — its account since deleted: banned again,
    # the reason with it — Hoodride.Moderation's hash of the sign-in)
    banned =
      case Hoodride.Moderation.ban_marker(attrs.provider, attrs.provider_id) do
        {at, reason} -> %{banned_at: at, ban_reason: reason, banned_by: "returned"}
        nil -> %{}
      end

    code = Hoodride.Moderation.sign_in_hash(attrs.provider, attrs.provider_id)
    Hoodride.RaceHooks.run(:signup_checked)

    case %User{id: id_source.(), sign_in_hash: code}
         |> struct(banned)
         |> User.oauth_changeset(attrs)
         |> Repo.insert() do
      # (a ban saved between the check above and this account — the admin
      # banning their deleted account meanwhile: asked again, now that the
      # account exists — round 17, ban_signup_race_test)
      {:ok, %User{banned_at: nil} = user} ->
        case Hoodride.Moderation.ban_marker(attrs.provider, attrs.provider_id) do
          {at, reason} ->
            user
            |> Ecto.Changeset.change(banned_at: at, ban_reason: reason, banned_by: "returned")
            |> Repo.update()
            |> carried()

          nil ->
            carried({:ok, user})
        end

      {:ok, user} ->
        carried({:ok, user})

      {:error, changeset} ->
        cond do
          clash?(changeset, :id) and tries > 1 ->
            create(attrs, id_source, tries - 1)

          clash?(changeset, :provider) ->
            carried(found_or_error(Repo.one(by_provider(attrs)), changeset))

          true ->
            {:error, changeset}
        end
    end
  end

  # (blocked by whoever blocked an account of this sign-in that was
  # deleted — the same person: owner, 2026-12-19, "block follows")
  defp carried({:ok, user} = made) do
    Hoodride.Blocks.carry(user)
    made
  end

  defp carried(other), do: other

  defp clash?(changeset, field),
    do:
      Enum.any?(changeset.errors, fn {f, {_, opts}} ->
        f == field and opts[:constraint] == :unique
      end)

  defp found_or_error(nil, changeset), do: {:error, changeset}
  defp found_or_error(user, _changeset), do: {:ok, user}
end
