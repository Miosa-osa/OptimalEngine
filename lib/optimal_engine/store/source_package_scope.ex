defmodule OptimalEngine.Store.SourcePackageScope do
  @moduledoc false

  # Migration 98. Source IDs have always included the tenant. The original
  # table's inline UNIQUE constraint did not. SQLite cannot drop its
  # auto-index, and dropping the parent with foreign keys enabled would
  # cascade to claims and null out asset links.
  alias Exqlite.Sqlite3
  alias OptimalEngine.Store.Migrations

  @version 98
  @columns ~w(rowid id tenant_id workspace_id source_type source_class source_system
              source_uri source_time received_at content_hash raw_text verbatim_archive_uri
              trust_label retention_class access_policy_id security_labels partition_ids
              quarantine_state metadata created_by created_at updated_at) |> Enum.join(", ")

  def migration do
    {@version, "scope source package uniqueness to the tenant and workspace",
     [
       {"scoped_sources",
        """
        CREATE TABLE scoped_sources (
          id TEXT PRIMARY KEY,
          tenant_id TEXT NOT NULL DEFAULT 'default',
          workspace_id TEXT NOT NULL DEFAULT 'default',
          source_type TEXT NOT NULL DEFAULT 'manual',
          source_class TEXT NOT NULL DEFAULT 'text',
          source_system TEXT,
          source_uri TEXT,
          source_time TEXT,
          received_at TEXT NOT NULL DEFAULT (datetime('now')),
          content_hash TEXT NOT NULL,
          raw_text TEXT NOT NULL DEFAULT '',
          verbatim_archive_uri TEXT,
          trust_label TEXT NOT NULL DEFAULT 'unreviewed',
          retention_class TEXT NOT NULL DEFAULT 'standard',
          access_policy_id TEXT,
          security_labels TEXT NOT NULL DEFAULT '[]',
          partition_ids TEXT NOT NULL DEFAULT '[]',
          quarantine_state TEXT NOT NULL DEFAULT 'clear',
          metadata TEXT NOT NULL DEFAULT '{}',
          created_by TEXT,
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          UNIQUE(tenant_id, workspace_id, content_hash)
        )
        """},
       # Older stores may have an optional FTS index keyed by rowid.
       {"copy_sources",
        "INSERT INTO scoped_sources (#{@columns}) SELECT #{@columns} FROM source_packages"},
       {"drop_old_sources", "DROP TABLE source_packages"},
       {"rename_sources", "ALTER TABLE scoped_sources RENAME TO source_packages"}
     ]}
  end

  # https://www.sqlite.org/lang_altertable.html#making_other_kinds_of_table_schema_changes
  # Only the boot connection's setting changes. The DDL, data, supporting
  # objects, reference check and version record share a single write lock.
  def rebuild(db, statements, record) do
    [[previous]] = rows(db, "PRAGMA foreign_keys")

    try do
      enforcement(db, 0)

      Migrations.in_transaction(db, @version, fn ->
        objects =
          rows(db, """
          SELECT sql FROM sqlite_schema
          WHERE tbl_name = 'source_packages' AND type IN ('index', 'trigger') AND sql IS NOT NULL
          ORDER BY type, name
          """)

        for {label, sql} <- statements do
          case Sqlite3.execute(db, sql) do
            :ok -> :ok
            {:error, reason} -> raise "#{label} failed: #{inspect(reason)}"
          end
        end

        # Prepare each stored definition individually. Never execute a batch
        # of arbitrary statements from the catalog.
        for [ddl] <- objects, do: [] = rows(db, ddl)

        # Check every table that references this parent, including optional
        # asset tables. Avoid scanning unrelated multi-gigabyte stores.
        check = """
        SELECT problem.parent FROM (
          SELECT DISTINCT m.name FROM sqlite_schema m
          CROSS JOIN pragma_foreign_key_list(m.name) fk
          WHERE m.type = 'table' AND fk."table" = 'source_packages'
        ) child CROSS JOIN pragma_foreign_key_check(child.name) problem
        WHERE problem.parent = 'source_packages' LIMIT 1
        """

        if rows(db, check) != [], do: raise("missing source package after rebuild")
        record.()
      end)
    after
      enforcement(db, previous)
    end
  end

  defp enforcement(db, mode) when mode in [0, 1] do
    :ok = Sqlite3.execute(db, "PRAGMA foreign_keys = #{mode}")
    [[^mode]] = rows(db, "PRAGMA foreign_keys")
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
