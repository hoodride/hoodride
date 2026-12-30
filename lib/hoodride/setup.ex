defmodule Hoodride.Setup do
  @moduledoc """
  A new server's setup page (wizard part 3): the Google sign-in keys typed in
  the browser, before anyone can sign in. The app only ASKS — it never reads
  or writes the server's settings file: one small file in its own folder
  (`/var/lib/hoodride/setup-request`), which a root-owned helper
  (deploy/setup_keys.sh) checks, saves and removes, then restarts the app.

  Open only while the installer's mark is there AND nobody is an admin yet;
  the first admin's sign-in ends it (`finish/0`): the helper then removes the
  mark, and itself. An existing server never had either.

  The places come from the config (`:setup`, config/runtime.exs); none: never
  open.
  """
  alias Hoodride.Repo

  @doc "Setup still open here: the installer's mark, and no admin yet."
  def open?, do: marked?() and not Repo.exists?("admins")

  defp marked? do
    case paths() do
      # (lstat: a link isn't the installer's mark, as the helper has it)
      %{open: open} -> match?({:ok, %{type: :regular}}, File.lstat(open))
      _ -> false
    end
  end

  @doc "The Google keys are set: people can sign in with Google."
  def google? do
    Enum.all?([:google_client_id, :google_client_secret], fn key ->
      value = Application.get_env(:hoodride, key)
      is_binary(value) and String.trim(value) != ""
    end)
  end

  @doc "How long an admin link works: longer while setup is open — the keys take a while to make."
  def link_ms do
    if open?(), do: Hoodride.Limits.setup_link_ms(), else: Hoodride.Limits.admin_link_ms()
  end

  @doc """
  The two keys as Google gives them, spaces around them forgiven → `{:ok,
  id, secret}` or `{:error, "id" | "secret"}`: the one that isn't right (the
  helper checks them again by the same rules).
  """
  def keys(id, secret) when is_binary(id) and is_binary(secret) do
    {id, secret} = {trim(id), trim(secret)}

    cond do
      byte_size(id) > 200 or
          not (id =~ ~r/\A[0-9]+-[a-z0-9]+\.apps\.googleusercontent\.com\z/) ->
        {:error, "id"}

      not (secret =~ ~r/\A[A-Za-z0-9_-]{16,128}\z/) ->
        {:error, "secret"}

      true ->
        {:ok, id, secret}
    end
  end

  def keys(_, _), do: {:error, "id"}

  defp trim(text), do: if(String.valid?(text), do: String.trim(text), else: "")

  @doc "Asks for the two keys to be saved → :ok | {:error, reason}."
  def ask(id, secret), do: write("keys\n#{id}\n#{secret}\n")

  @doc """
  Setup over: an admin has signed in. (Asked again at the next admin sign-in
  if it couldn't be written; `open?/0` is already false.)
  """
  def finish, do: if(marked?(), do: write("done\n"), else: :ok)

  @doc """
  Where the last ask is: "working" (the helper hasn't answered), "saved",
  "refused", "failed" — or nil, nothing asked.
  """
  # (reviewed for Sobelow: the fixed paths in config/runtime.exs)
  # sobelow_skip ["Traversal.FileModule"]
  def state do
    with %{request: request, answer: answer} <- paths() do
      if match?({:ok, _}, File.lstat(request)),
        do: "working",
        else: answered(File.read(answer))
    else
      _ -> nil
    end
  end

  defp answered({:ok, text}) do
    case String.trim(text) do
      word when word in ["saved", "refused", "failed"] -> word
      _ -> nil
    end
  end

  defp answered(_), do: nil

  # whole or not at all, and only this app's user may read it: written beside
  # it first — the helper starts the moment the name is there
  # (reviewed for Sobelow: the fixed paths in config/runtime.exs)
  # sobelow_skip ["Traversal.FileModule"]
  defp write(text) do
    with %{request: request} <- paths() do
      new = request <> ".new"
      _ = File.rm(new)

      with {:ok, file} <- File.open(new, [:write, :exclusive]),
           :ok <- File.chmod(new, 0o600),
           :ok <- IO.binwrite(file, text),
           :ok <- File.close(file),
           do: File.rename(new, request)
    else
      _ -> {:error, :not_set_up}
    end
  end

  defp paths do
    case Application.get_env(:hoodride, :setup) do
      nil -> nil
      paths -> Map.new(paths)
    end
  end
end
