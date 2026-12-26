defmodule OptimalEngine.Store.Disposable do
  @moduledoc """
  Isolate a proof or benchmark in a child process.
  The child gets its own files and, on PostgreSQL, a dedicated schema.
  The caller must wait for the child to exit before returning.
  """

  alias OptimalEngine.Store

  @spec with_env((String.t(), [{String.t(), String.t() | nil}] -> result)) :: result
        when result: term()
  def with_env(run) do
    id = :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
    root = Path.join(System.tmp_dir!(), "optimal-proof-" <> id)
    schema = if Store.selected?(Store.Postgres), do: "oe_store_proof_" <> id
    File.mkdir!(root)

    try do
      File.chmod!(root, 0o700)
      run.(root, environment(root, schema))
    after
      try do
        if schema, do: drop_schema(schema)
      after
        File.rm_rf!(root)
      end
    end
  end

  # A standalone Mix task has no running pool or database driver.
  # Reuse the pre-boot pool lifecycle and accept only names generated above.
  defp drop_schema(schema) do
    true = Regex.match?(~r/\Aoe_store_proof_[a-f0-9]{32}\z/, schema)

    case OptimalEngine.Backup.Postgres.with_pool([schema: schema], fn pool ->
           Postgrex.query(pool, ~s(DROP SCHEMA IF EXISTS "#{schema}" CASCADE), [], timeout: 30_000)
         end) do
      {:ok, _} -> :ok
      _ -> raise "could not remove disposable PostgreSQL schema #{schema}"
    end
  end

  defp environment(root, schema) do
    [
      {"MIX_ENV", "test"},
      {"OPTIMAL_STORE", if(schema, do: "postgres", else: "sqlite")},
      {"OPTIMAL_POSTGRES_SCHEMA", schema},
      {"OPTIMAL_BOOTSTRAP_KEY", nil},
      {"OPTIMAL_ENGINE_API_KEY", nil},
      {"OPTIMAL_API_ENABLED", "false"},
      {"OPTIMAL_ENGINE_ROOT", Path.join(root, "root")},
      {"OPTIMAL_ENGINE_DB", Path.join(root, "engine.db")},
      {"OPTIMAL_ENGINE_CACHE", Path.join(root, "cache")},
      {"OPTIMAL_ENGINE_TOPOLOGY", Path.join(root, "config.yaml")},
      {"OPTIMAL_ENGINE_TOPOLOGY_FULL", Path.join(root, "topology.yaml")},
      {"OPTIMAL_BACKUP_DIR", Path.join(root, "backups")},
      {"OPTIMAL_KNOWLEDGE_BACKEND", "ets"},
      {"OPTIMAL_KNOWLEDGE_ROCKSDB_PATH", Path.join(root, "knowledge-rocksdb")},
      {"TMPDIR", root}
    ]
  end
end
