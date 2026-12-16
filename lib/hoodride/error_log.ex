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
  # sobelow_skip ["Traversal.FileModule"]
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

            Logger.warning(
              "error log: can't write #{path} (#{inspect(why)}) — the admin's Download has nothing"
            )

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
  # sobelow_skip ["Traversal.FileModule"]
  def read do
    header =
      "#{Hoodride.Brand.name()} error log — build #{HoodrideWeb.Build.current()} — " <>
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

  @doc """
  The daily pass (Hoodride.TokenPrune): every file's lines older than
  Limits.error_log_keep_days LESS a day dropped — the privacy policy keeps
  error logs 14 days, and the files rotate by size only (on a quiet server
  a line stayed for months: review round 19); the pass comes once a day, so
  a line goes before it is 14 days old (by whole days it lived ~16: round
  20). By each line's own time — the log's, this server's local time
  (`now`); a line with no time of its own (a stack's) goes with the line
  before it. An older file left empty is deleted. A file is written beside
  itself, then put in its place (a full disk never empties it); a failure
  is said in the log once the handler is back. The handler is paused
  meanwhile (it holds the current file open) and started again — a warning
  in that moment is lost.
  """
  # sobelow_skip ["Traversal.FileModule"]
  def prune(now \\ NaiveDateTime.local_now()) do
    case path() do
      nil ->
        :ok

      path ->
        attached = match?({:ok, _}, :logger.get_handler_config(@handler))
        if attached, do: :logger.remove_handler(@handler)

        failed =
          try do
            cutoff = NaiveDateTime.add(now, -(Hoodride.Limits.error_log_keep_days() - 1) * 86_400)
            older = Enum.map((Hoodride.Limits.error_log_files() - 1)..0//-1, &"#{path}.#{&1}")

            {_keep, failed} =
              Enum.reduce(older ++ [path], {false, []}, fn file, {keep, failed} ->
                case File.read(file) do
                  {:ok, text} ->
                    {kept, keep} = recent(text, cutoff, keep)
                    {keep, failed ++ rewrite(file, file != path, text, kept)}

                  {:error, _} ->
                    {keep, failed}
                end
              end)

            failed
          after
            if attached, do: reattach(path)
          end

        require Logger

        for {file, why} <- failed,
            do: Logger.warning("error log: old lines not dropped from #{file} (#{inspect(why)})")

        :ok
    end
  end

  # a file's lines as kept: unchanged, deleted (an older file left empty),
  # or written beside it and put in its place → [] or [{file, why}]
  defp rewrite(_file, _older?, text, text), do: []

  # sobelow_skip ["Traversal.FileModule"]
  defp rewrite(file, true, _text, ""), do: failure(file, File.rm(file))

  # sobelow_skip ["Traversal.FileModule"]
  defp rewrite(file, _older?, _text, kept) do
    tmp = file <> ".new"

    with :ok <- File.write(tmp, kept), :ok <- File.rename(tmp, file) do
      []
    else
      why ->
        _ = File.rm(tmp)
        failure(file, why)
    end
  end

  defp failure(_file, :ok), do: []
  defp failure(file, {:error, why}), do: [{file, why}]

  defp reattach(path) do
    case add_handler(path) do
      :ok ->
        :ok

      {:error, why} ->
        require Logger

        Logger.warning(
          "error log: can't write #{path} again (#{inspect(why)}) — nothing kept until a restart"
        )
    end
  end

  # the lines from `cutoff` on (and the ones with no time after them);
  # `keep`: whether the line before this text's first was kept
  defp recent(text, cutoff, keep) do
    {lines, keep} =
      text
      |> String.split(~r/(?<=\n)/)
      |> Enum.reject(&(&1 == ""))
      |> Enum.map_reduce(keep, fn line, keep ->
        keep =
          case Regex.run(~r/\A(\d{4}-\d{2}-\d{2}) (\d{2}:\d{2}:\d{2})/, line) do
            [_, day, time] ->
              case NaiveDateTime.from_iso8601(day <> " " <> time) do
                {:ok, at} -> NaiveDateTime.compare(at, cutoff) != :lt
                _ -> keep
              end

            nil ->
              keep
          end

        {if(keep, do: line, else: ""), keep}
      end)

    {Enum.join(lines), keep}
  end
end
