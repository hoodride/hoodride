defmodule Hoodride.ErrorLog do
  @moduledoc """
  The app's own file of warnings and errors, for the admin's "Download"
  (owner, 2026-12-05/10). The app runs as a user that can't read the
  server's journal — and giving it that would let it read every service's
  log — so it keeps its own: Erlang's standard file handler
  (`logger_std_h`), level warning and up, rotated by size — 1 MB a file,
  the current one and 4 before it, the oldest dropped. Nothing custom.

  Where: `config :hoodride, :error_log` (runtime.exs: beside the database,
  /var/lib/hoodride/errors.log, which only the app's user can enter).
  Unset (dev, tests): no file.

  Our log lines carry no personal data — what failed and where; the only
  metadata is a random request id — so the download is the file as it is
  (owner, 2026-12-05: no filter).
  """

  @handler :hoodride_error_file

  @doc """
  Starts writing the file, if one is configured (Application.start). A
  path it can't write is said in the log and skipped — the app starts all
  the same (review round 1: it crashed the start).
  """
  def attach do
    case path() do
      nil ->
        :ok

      path ->
        with :ok <- File.mkdir_p(Path.dirname(path)),
             :ok <- add_handler(path) do
          :ok
        else
          {:error, {:already_exist, _}} ->
            :ok

          {:error, why} ->
            require Logger
            Logger.warning("error log: can't write #{path} (#{inspect(why)}) — the admin's Download has nothing")
            :ok
        end
    end
  end

  defp add_handler(path) do
    :logger.add_handler(@handler, :logger_std_h, %{
      level: :warning,
      config: %{
        file: String.to_charlist(path),
        max_no_bytes: Hoodride.Limits.error_log_file_bytes(),
        max_no_files: Hoodride.Limits.error_log_files()
      },
      formatter:
        Logger.Formatter.new(
          format: "$date $time [$level] $metadata$message\n",
          metadata: [:request_id]
        )
    })
  end

  @doc "The file's path, or nil when there's none."
  def path, do: Application.get_env(:hoodride, :error_log)

  @doc """
  The whole log as text: a header (the build, when), then the oldest
  file first and the newest last.
  """
  def read do
    header =
      "Hood Ride error log — build #{HoodrideWeb.Build.current()} — " <>
        "downloaded #{DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()}\n\n"

    case path() do
      nil ->
        header <> "(no error log on this server)\n"

      path ->
        files =
          Enum.map((Hoodride.Limits.error_log_files() - 1)..0//-1, &"#{path}.#{&1}") ++ [path]

        # (a file the rotation moves away mid-read: skipped, not a crash)
        body =
          Enum.map_join(files, fn f ->
            case File.read(f) do
              {:ok, text} -> text
              {:error, _} -> ""
            end
          end)

        header <> if(body == "", do: "(nothing logged)\n", else: body)
    end
  end
end
