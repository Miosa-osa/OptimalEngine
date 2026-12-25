defmodule OptimalEngine.Store.WikiWorkspaceMigrationTest do
  use ExUnit.Case, async: false

  alias Exqlite.Sqlite3
  alias OptimalEngine.Store.Migrations

  @moduletag :sqlite_store
  @moduletag capture_log: true

  test "a v96 upgrade preserves versions and repairs only unambiguous citations" do
    {:ok, db} = Sqlite3.open(":memory:")
    on_exit(fn -> Sqlite3.close(db) end)
    :ok = Sqlite3.execute(db, "PRAGMA foreign_keys = ON")

    :ok =
      OptimalEngine.Store.SQLite.migrate(db, Enum.filter(Migrations.all(), &(elem(&1, 0) <= 96)))

    :ok =
      Sqlite3.execute(db, """
      INSERT INTO contexts (id, tenant_id, workspace_id, node, uri, content)
      VALUES ('s', 'default', 'left', 'project', 'optimal://left/s', 'source');
      INSERT INTO chunks (id, tenant_id, workspace_id, signal_id, scale, text)
      VALUES ('c', 'default', 'left', 's', 'paragraph', 'context');
      INSERT INTO wiki_pages (tenant_id, workspace_id, slug, version, body) VALUES
        ('default', 'left', 'guide', 1, 'first'),
        ('default', 'left', 'guide', 2, 'second'),
        ('default', 'right', 'unrelated', 1, 'keep');
      INSERT INTO citations (tenant_id, wiki_slug, wiki_audience, chunk_id, claim_hash) VALUES
        ('default', 'guide', 'default', 'c', 'verified'),
        ('default', 'unrelated', 'default', 'c', 'ambiguous');
      """)

    :ok = Migrations.run(db)

    :ok =
      Sqlite3.execute(db, """
      INSERT INTO wiki_pages (tenant_id, workspace_id, slug, version, body)
      VALUES ('default', 'right', 'guide', 1, 'separate')
      """)

    :ok = Migrations.run(db)

    assert rows(
             db,
             "SELECT workspace_id, version, body FROM wiki_pages WHERE slug = 'guide' ORDER BY 1, 2"
           ) ==
             [["left", 1, "first"], ["left", 2, "second"], ["right", 1, "separate"]]

    assert rows(db, "SELECT claim_hash, workspace_id FROM citations ORDER BY 1") ==
             [["ambiguous", "default"], ["verified", "left"]]

    assert rows(db, "PRAGMA foreign_key_check") == []
  end

  defp rows(db, sql) do
    {:ok, stmt} = Sqlite3.prepare(db, sql)

    try do
      {:ok, rows} = Sqlite3.fetch_all(db, stmt)
      rows
    after
      :ok = Sqlite3.release(db, stmt)
    end
  end
end
