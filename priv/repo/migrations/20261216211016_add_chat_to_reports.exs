defmodule Hoodride.Repo.Migrations.AddChatToReports do
  use Ecto.Migration

  # (owner, 2026-12-16) A report carries the chat with the person reported
  # — the newest messages the reporter's phone has, each one checked by
  # the server's mark (Hoodride.ChatTag) — for the admins to read. Kept as
  # JSON with the report, deleted with it. Expand only: a new nullable
  # column — older reports have no chat.
  def change do
    alter table(:reports) do
      add :chat, :text
    end
  end
end
