defmodule OptimalEngine.StorageAudit do
  @moduledoc """
  Deep, read-only health audit for every engine storage layer.

  The audit reads the whole store, which takes minutes on a store of several
  GB. On SQLite its statements run on a read-only connection of their own, as
  the integrity check's always has: write-ahead logging lets that reader run
  beside the Store's writes, so a scan of every vector or a foreign key check
  no longer holds every other request behind it for as long as it takes. A
  store that cannot be opened read-only, and PostgreSQL, are read through the
  Store. Over HTTP the audit runs as a job (`OptimalEngine.StorageAudit.Jobs`).
  """

  alias OptimalEngine.{Backup, StorageCatalog, Store}
  alias OptimalEngine.Backup.Schedule
  alias OptimalEngine.Storage.{Assets, S3}
  alias OptimalEngine.Pipeline.Decomposer.RLM

  @scoped_tables ~w(contexts chunks chunk_embeddings memories claims facts memory_objects source_packages)

  @spec run() :: map()
  def run do
    with_reader(fn query ->
      checks = [
        check("sqlite_integrity", &sqlite_integrity/0),
        check("foreign_keys", fn -> foreign_keys(query) end),
        check("migrations", fn -> migrations(query) end),
        check("logical_stores", &logical_stores/0),
        check("fts_parity", fn -> fts_parity(query) end),
        check("workspace_scope", fn -> workspace_scope(query) end),
        check("vector_integrity", fn -> vector_integrity(query) end),
        check("active_test_fixtures", fn -> active_test_fixtures(query) end),
        check("asset_files", fn -> asset_files(query) end),
        check("verified_backup", fn -> verified_backup(query) end),
        check("offsite_backup_schedule", &offsite_backup_schedule/0),
        check("rlm_runtime", &rlm_runtime/0),
        check("cache", &cache/0)
      ]

      failures = Enum.reject(checks, & &1.ok)
      %{ok: failures == [], checks: checks, failures: length(failures)}
    end)
  end

  @doc false
  # The query function the checks read through, handed to `fun`: a read-only
  # SQLite connection of the audit's own, closed after `fun` returns, or
  # `Store.raw_query/2` (PostgreSQL, or a store that does not open read-only).
  @spec with_reader((function() -> result)) :: result when result: term()
  def with_reader(fun) when is_function(fun, 1) do
    case open_reader() do
      {:ok, db} ->
        try do
          fun.(fn sql, params -> read(db, sql, params) end)
        after
          Exqlite.Sqlite3.close(db)
        end

      :store ->
        fun.(&Store.raw_query/2)
    end
  end

  defp open_reader do
    with true <- Store.selected?(OptimalEngine.Store.SQLite),
         path when is_binary(path) <- Application.get_env(:optimal_engine, :db_path),
         true <- File.regular?(path),
         {:ok, db} <- Exqlite.Sqlite3.open(path, mode: :readonly) do
      {:ok, db}
    else
      _ -> :store
    end
  end

  defp read(db, sql, params) do
    with {:ok, stmt} <- Exqlite.Sqlite3.prepare(db, sql) do
      try do
        with :ok <- Exqlite.Sqlite3.bind(stmt, params), do: rows(db, stmt, [])
      after
        Exqlite.Sqlite3.release(db, stmt)
      end
    end
  end

  defp rows(db, stmt, acc) do
    case Exqlite.Sqlite3.step(db, stmt) do
      {:row, row} -> rows(db, stmt, [row | acc])
      :done -> {:ok, Enum.reverse(acc)}
      :busy -> {:error, :busy}
      {:error, reason} -> {:error, reason}
    end
  end

  defp check(name, fun) do
    started_at = System.monotonic_time()

    try do
      case fun.() do
        {:ok, detail} ->
          %{name: name, ok: true, detail: detail, duration_ms: elapsed_ms(started_at)}

        {:error, detail} ->
          %{name: name, ok: false, detail: inspect(detail), duration_ms: elapsed_ms(started_at)}
      end
    rescue
      error ->
        %{
          name: name,
          ok: false,
          detail: Exception.message(error),
          duration_ms: elapsed_ms(started_at)
        }
    catch
      :exit, reason ->
        %{name: name, ok: false, detail: inspect(reason), duration_ms: elapsed_ms(started_at)}
    end
  end

  defp sqlite_integrity do
    db_path = Application.fetch_env!(:optimal_engine, :db_path)

    case Backup.verify(db_path) do
      {:ok, :ok} -> {:ok, "ok"}
      {:ok, issues} -> {:error, issues}
      other -> {:error, other}
    end
  end

  # PostgreSQL enforces its foreign keys, and the catalog says so; SQLite's
  # are checked by the pragma, on the audit's reader.
  defp foreign_keys(query) do
    violations =
      if Store.selected?(OptimalEngine.Store.SQLite),
        do: query.("PRAGMA foreign_key_check", []),
        else: OptimalEngine.Store.Catalog.foreign_key_violations()

    case violations do
      {:ok, []} -> {:ok, "no violations"}
      {:ok, rows} -> {:error, %{violations: length(rows)}}
      other -> {:error, other}
    end
  end

  defp migrations(query) do
    with {:ok, [[applied]]} <- query.("SELECT MAX(version) FROM schema_migrations", []),
         expected <- OptimalEngine.Store.Migrations.all() |> List.last() |> elem(0),
         true <- applied == expected do
      {:ok, %{applied: applied, expected: expected}}
    else
      false -> {:error, :migration_drift}
      other -> {:error, other}
    end
  end

  defp logical_stores do
    stores = StorageCatalog.list()
    degraded = Enum.filter(stores, &(&1.status != "available"))
    if degraded == [], do: {:ok, %{available: length(stores)}}, else: {:error, degraded}
  end

  defp fts_parity(query) do
    sql = """
    SELECT
      (SELECT COUNT(*) FROM contexts),
      (SELECT COUNT(*) FROM contexts_fts),
      (SELECT COUNT(DISTINCT id) FROM contexts_fts)
    """

    case query.(sql, []) do
      {:ok, [[contexts, fts, distinct]]} when contexts == fts and fts == distinct ->
        {:ok, %{contexts: contexts, indexed: fts}}

      {:ok, [[contexts, fts, distinct]]} ->
        {:error, %{contexts: contexts, indexed: fts, distinct_ids: distinct}}

      other ->
        {:error, other}
    end
  end

  defp workspace_scope(query) do
    parts =
      Enum.map_join(
        @scoped_tables,
        " + ",
        &"(SELECT COUNT(*) FROM #{&1} WHERE workspace_id = 'default')"
      )

    case scalar(query, "SELECT #{parts}") do
      {:ok, 0} -> {:ok, "no legacy-default rows"}
      {:ok, count} -> {:error, %{legacy_default_rows: count}}
      other -> other
    end
  end

  defp vector_integrity(query) do
    sql = """
    SELECT
      (SELECT COUNT(*) FROM vectors WHERE dimensions <= 0 OR length(embedding) != dimensions * 4),
      (SELECT COUNT(*) FROM chunk_embeddings WHERE dim <= 0 OR length(vector) != dim * 4),
      (SELECT COUNT(*) FROM vectors v LEFT JOIN contexts c ON c.id = v.context_id WHERE c.id IS NULL),
      (SELECT COUNT(*) FROM chunk_embeddings e LEFT JOIN chunks c ON c.id = e.chunk_id WHERE c.id IS NULL)
    """

    case query.(sql, []) do
      {:ok, [[0, 0, 0, 0]]} -> {:ok, "dimensions and references valid"}
      {:ok, [counts]} -> {:error, %{bad_counts: counts}}
      other -> {:error, other}
    end
  end

  defp active_test_fixtures(query) do
    sql = """
    SELECT
      (SELECT COUNT(*) FROM workspaces WHERE status = 'active' AND id GLOB 'exampleorg-*:secrets'),
      (SELECT COUNT(*) FROM contexts WHERE archived_at IS NULL AND (
        path LIKE '/var/folders/%/optimal_%test_%'
        OR path LIKE '/tmp/optimal_%test_%'
        OR node = 'test'
        OR node LIKE 'node-a-%'
        OR node LIKE 'node-b-%'
      ))
    """

    case query.(sql, []) do
      {:ok, [[0, 0]]} ->
        {:ok, "none active"}

      {:ok, [[workspaces, contexts]]} ->
        {:error, %{active_fixture_workspaces: workspaces, active_fixture_contexts: contexts}}

      other ->
        other
    end
  end

  # Assets are files on the local filesystem by default and objects in a bucket
  # when the workspace storage policy or the engine selects S3. Both are checked,
  # and an object that cannot be confirmed is a failure, not a pass.
  defp asset_files(query) do
    case query.("SELECT storage_path FROM assets", []) do
      {:ok, rows} ->
        rows
        |> Enum.map(&hd/1)
        |> Assets.inventory()

      other ->
        {:error, other}
    end
  end

  # The newest verified backup must exist somewhere. A local copy is the common
  # case; a backup whose local copy was removed after it was shipped offsite is
  # still a backup, so the object is confirmed before it is called missing.
  defp verified_backup(query) do
    sql = """
    SELECT storage_uri, checksum_sha256, offsite, metadata
    FROM backup_records
    WHERE status = 'completed' AND integrity_status = 'verified'
    ORDER BY verified_at DESC, #{OptimalEngine.Store.Catalog.insertion_order("id")} DESC LIMIT 1
    """

    case query.(sql, []) do
      {:ok, [[path, checksum, offsite, metadata]]} when is_binary(checksum) ->
        cond do
          String.length(checksum) != 64 ->
            {:error, :verified_backup_missing}

          File.regular?(path) ->
            {:ok, %{path: path, checksum: checksum, copies: ["local"]}}

          offsite == 1 ->
            offsite_backup(metadata, checksum)

          true ->
            {:error, :verified_backup_missing}
        end

      {:ok, []} ->
        {:error, :no_verified_backup}

      other ->
        {:error, other}
    end
  end

  # Scheduled offsite backups that are failing, stale, or cannot run are a
  # storage failure rather than a footnote. A schedule that is off passes.
  defp offsite_backup_schedule do
    status = Schedule.status()

    detail = %{
      state: status.state,
      enabled: status.enabled,
      interval_ms: status.interval_ms,
      last_success_at: status.last_success && status.last_success.shipped_at,
      last_error: status.last_job && status.last_job.last_error,
      dead_letters: status.dead_letters.count,
      problem: if(status.enabled, do: status.encryption.problem || status.object_store.problem)
    }

    if Schedule.failing_state?(status.state), do: {:error, detail}, else: {:ok, detail}
  end

  # An offsite-only backup is confirmed by asking the object store for it, so a
  # bucket that is unreachable or missing the object is reported, not assumed.
  defp offsite_backup(metadata, checksum) do
    with {:ok, decoded} <- decode_metadata(metadata),
         uri when is_binary(uri) <- decoded["offsite_uri"],
         {:ok, _bucket, key} <- S3.parse_uri(uri),
         {:ok, object} <- S3.head_object(key, max_retries: 0) do
      {:ok,
       %{
         path: nil,
         offsite_uri: uri,
         checksum: checksum,
         size_bytes: object.size_bytes,
         copies: ["offsite"]
       }}
    else
      nil -> {:error, :verified_backup_missing}
      _ -> {:error, :verified_backup_unreachable}
    end
  end

  defp decode_metadata(metadata) do
    case Jason.decode(metadata || "{}") do
      {:ok, decoded} when is_map(decoded) -> {:ok, decoded}
      _ -> {:error, :invalid_backup_metadata}
    end
  end

  defp rlm_runtime do
    case RLM.health() do
      {:ok, status} ->
        {:ok, status}

      {:error, reason} ->
        if System.get_env("OPTIMAL_RLM_REQUIRED") == "true",
          do: {:error, reason},
          else: {:ok, %{available: false, optional: true, reason: inspect(reason)}}
    end
  end

  defp cache do
    case :ets.info(:optimal_engine_store_cache, :size) do
      :undefined -> {:error, :cache_unavailable}
      size -> {:ok, %{entries: size, file_cache: OptimalEngine.Store.FileCache.stats()}}
    end
  end

  defp scalar(query, sql) do
    case query.(sql, []) do
      {:ok, [[value]]} -> {:ok, value}
      other -> {:error, other}
    end
  end

  defp elapsed_ms(started_at) do
    System.convert_time_unit(System.monotonic_time() - started_at, :native, :millisecond)
  end
end
