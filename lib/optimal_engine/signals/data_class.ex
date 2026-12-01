defmodule OptimalEngine.Signals.DataClass do
  @moduledoc """
  Per-signal data classification (`public`, `internal`, `confidential`,
  `restricted`).

  Classification is persisted on the signal's `contexts.metadata` (both
  `"data_class"` and `"security_labels"`, preserving non-class access labels
  and author provenance), propagated to active cross-reference copies,
  synchronized onto the signal's linked `source_packages` row (respecting any
  other signal sharing that source package) and `chunks.classification_level`,
  and flushed through `OptimalEngine.Sync.GateCache` so replication enforces
  the new class immediately.
  """

  alias OptimalEngine.MemoryCore.SecurityLabels
  alias OptimalEngine.Signals.Provenance
  alias OptimalEngine.Store
  alias OptimalEngine.Sync.GateCache

  @classes SecurityLabels.classes()

  @doc "The valid signal data classes, lowest to highest."
  @spec valid_classes() :: [String.t()]
  def valid_classes, do: @classes

  @doc "True when `class` is one of `valid_classes/0`."
  @spec valid?(term()) :: boolean()
  def valid?(class), do: class in @classes

  @doc "Validates a data class name."
  @spec check(term()) :: :ok | {:error, :invalid_data_class}
  def check(class) when class in @classes, do: :ok
  def check(_other), do: {:error, :invalid_data_class}

  @doc """
  Reads the effective data class of a signal from its `metadata` (map or JSON):
  the highest class in `security_labels`, falling back to `metadata.data_class`
  when valid, or `nil` when unlabelled.
  """
  @spec of_metadata(term()) :: String.t() | nil
  def of_metadata(metadata) do
    meta = SecurityLabels.metadata_map(metadata)
    from_labels = meta |> security_labels_of() |> SecurityLabels.highest_class()

    from_labels ||
      case Map.get(meta, "data_class") do
        class when class in @classes -> class
        _ -> nil
      end
  end

  @doc "The decoded `security_labels` list from a signal's `metadata`."
  @spec security_labels_of(term()) :: [String.t()]
  def security_labels_of(metadata) do
    meta = SecurityLabels.metadata_map(metadata)

    case Map.get(meta, "security_labels") do
      nil -> []
      raw -> SecurityLabels.labels(raw)
    end
  end

  @doc """
  Replaces any existing data-class label (`public`, `internal`, `confidential`,
  `restricted`) in `labels` with `new_class`, keeping all other access labels
  intact in order.
  """
  @spec replace_class_label([String.t()], String.t()) :: [String.t()]
  def replace_class_label(labels, new_class) when is_list(labels) and new_class in @classes do
    non_class = Enum.reject(labels, &(SecurityLabels.class_rank(&1) != nil))
    Enum.uniq([new_class | non_class])
  end

  @doc """
  Sets a single signal's data class (`public`, `internal`, `confidential`, or
  `restricted`).

  Options:
    * `:tenant_id` (required)
    * `:workspace_id` (required)
    * `:actor` — acting principal recorded in `updated_by` and `data_class_updated_by`
  """
  @spec set(String.t(), term(), keyword()) :: {:ok, map()} | {:error, term()}
  def set(signal_id, data_class, opts)
      when is_binary(signal_id) and is_list(opts) do
    with :ok <- check(data_class) do
      tenant_id = Keyword.fetch!(opts, :tenant_id)
      workspace_id = Keyword.fetch!(opts, :workspace_id)
      actor = Provenance.normalize_actor(Keyword.get(opts, :actor))
      now = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

      result =
        Store.transaction(fn txn ->
          with {:ok, [meta_json]} <- fetch_signal(txn, signal_id, tenant_id, workspace_id) do
            meta = SecurityLabels.metadata_map(meta_json)
            previous_class = of_metadata(meta)
            source_package_id = Map.get(meta, "source_package_id")
            sp_info = fetch_source_package(txn, source_package_id, tenant_id, workspace_id)
            fallback_author = sp_info && sp_info.created_by

            new_labels = replace_class_label(security_labels_of(meta), data_class)

            updated_meta =
              meta
              |> Map.put("data_class", data_class)
              |> Map.put("security_labels", new_labels)
              |> Map.put("data_class_updated_at", now)
              |> then(fn m -> if actor, do: Map.put(m, "data_class_updated_by", actor), else: m end)
              |> Provenance.stamp_update(actor, fallback_author: fallback_author)

            with {:ok, _} <-
                   Store.txn_execute(
                     txn,
                     """
                     UPDATE contexts
                     SET metadata = ?1, modified_at = ?2
                     WHERE id = ?3 AND tenant_id = ?4 AND workspace_id = ?5
                     """,
                     [Jason.encode!(updated_meta), now, signal_id, tenant_id, workspace_id]
                   ),
                 {:ok, copy_ids} <-
                   update_cross_ref_copies(
                     txn,
                     signal_id,
                     tenant_id,
                     workspace_id,
                     data_class,
                     actor,
                     now
                   ),
                 :ok <-
                   sync_source_package(
                     txn,
                     sp_info,
                     signal_id,
                     tenant_id,
                     workspace_id,
                     data_class,
                     now
                   ),
                 {:ok, _} <-
                   Store.txn_execute(
                     txn,
                     """
                     UPDATE chunks
                     SET classification_level = ?1
                     WHERE signal_id = ?2 AND tenant_id = ?3 AND workspace_id = ?4
                     """,
                     [data_class, signal_id, tenant_id, workspace_id]
                   ) do
              prov = Provenance.from_metadata(updated_meta)

              {:ok,
               %{
                 affected_ids: [signal_id | copy_ids],
                 response: %{
                   id: signal_id,
                   workspace_id: workspace_id,
                   data_class: data_class,
                   previous_data_class: previous_class,
                   security_labels: new_labels,
                   author: prov.author,
                   created_by: prov.created_by,
                   updated_by: prov.updated_by,
                   updated_at: now
                 }
               }}
            end
          end
        end)

      case result do
        {:ok, %{affected_ids: affected_ids, response: response}} ->
          GateCache.clear()
          Store.evict_cached(affected_ids)
          {:ok, response}

        {:error, _} = err ->
          err
      end
    end
  end

  defp fetch_signal(txn, signal_id, tenant_id, workspace_id) do
    case Store.txn_query(
           txn,
           """
           SELECT metadata
           FROM contexts
           WHERE id = ?1 AND tenant_id = ?2 AND workspace_id = ?3 AND archived_at IS NULL
           ORDER BY id
           LIMIT 1
           """,
           [signal_id, tenant_id, workspace_id]
         ) do
      {:ok, [row]} -> {:ok, row}
      {:ok, []} -> {:error, :not_found}
      {:error, _} = err -> err
    end
  end

  defp fetch_source_package(_txn, id, _tenant_id, _workspace_id)
       when not is_binary(id) or id == "",
       do: nil

  defp fetch_source_package(txn, id, tenant_id, workspace_id) do
    case Store.txn_query(
           txn,
           """
           SELECT id, security_labels, metadata, created_by
           FROM source_packages
           WHERE id = ?1 AND tenant_id = ?2 AND workspace_id = ?3
           ORDER BY id
           LIMIT 1
           """,
           [id, tenant_id, workspace_id]
         ) do
      {:ok, [[sp_id, labels_json, meta_json, created_by]]} ->
        %{
          id: sp_id,
          labels: SecurityLabels.labels(labels_json),
          metadata: SecurityLabels.metadata_map(meta_json),
          created_by: created_by
        }

      _ ->
        nil
    end
  end

  defp update_cross_ref_copies(txn, signal_id, tenant_id, workspace_id, data_class, actor, now) do
    with {:ok, rows} <-
           Store.txn_query(
             txn,
             """
             SELECT id, metadata
             FROM contexts
             WHERE tenant_id = ?1 AND workspace_id = ?2 AND archived_at IS NULL
               AND id != ?3 AND metadata LIKE ?4
             """,
             [tenant_id, workspace_id, signal_id, "%#{signal_id}%"]
           ) do
      copies =
        Enum.filter(rows, fn [_id, meta_json] ->
          SecurityLabels.metadata_map(meta_json)["cross_ref_of"] == signal_id
        end)

      Enum.reduce_while(copies, {:ok, []}, fn [copy_id, meta_json], {:ok, acc} ->
        copy_meta = SecurityLabels.metadata_map(meta_json)
        copy_labels = replace_class_label(security_labels_of(copy_meta), data_class)

        next_meta =
          copy_meta
          |> Map.put("data_class", data_class)
          |> Map.put("security_labels", copy_labels)
          |> Map.put("data_class_updated_at", now)
          |> then(fn m -> if actor, do: Map.put(m, "data_class_updated_by", actor), else: m end)
          |> Provenance.stamp_update(actor)

        case Store.txn_execute(
               txn,
               """
               UPDATE contexts
               SET metadata = ?1, modified_at = ?2
               WHERE id = ?3 AND tenant_id = ?4 AND workspace_id = ?5
               """,
               [Jason.encode!(next_meta), now, copy_id, tenant_id, workspace_id]
             ) do
          {:ok, _} -> {:cont, {:ok, [copy_id | acc]}}
          {:error, _} = err -> {:halt, err}
        end
      end)
    end
  end

  # Keeps the linked source_packages row aligned with the highest data class of
  # active contexts referencing it, so marking a signal restricted also protects
  # its raw_text while lowering one signal never downgrades a sibling restricted
  # signal sharing the same content hash.
  defp sync_source_package(_txn, nil, _signal_id, _tenant_id, _workspace_id, _data_class, _now),
    do: :ok

  defp sync_source_package(txn, sp, signal_id, tenant_id, workspace_id, data_class, now) do
    with {:ok, other_rows} <-
           Store.txn_query(
             txn,
             """
             SELECT metadata
             FROM contexts
             WHERE tenant_id = ?1 AND workspace_id = ?2 AND archived_at IS NULL
               AND id != ?3 AND metadata LIKE ?4
             """,
             [tenant_id, workspace_id, signal_id, "%#{sp.id}%"]
           ) do
      sibling_classes =
        for [meta_json] <- other_rows,
            meta = SecurityLabels.metadata_map(meta_json),
            meta["source_package_id"] == sp.id,
            meta["cross_ref_of"] != signal_id,
            class = of_metadata(meta),
            is_binary(class) do
          class
        end

      effective_class =
        [data_class | sibling_classes]
        |> Enum.max_by(&SecurityLabels.class_rank/1)

      sp_labels = replace_class_label(sp.labels, effective_class)
      sp_meta = Map.put(sp.metadata, "data_class", effective_class)

      case Store.txn_execute(
             txn,
             """
             UPDATE source_packages
             SET security_labels = ?1, metadata = ?2, updated_at = ?3
             WHERE id = ?4 AND tenant_id = ?5 AND workspace_id = ?6
             """,
             [
               Jason.encode!(sp_labels),
               Jason.encode!(sp_meta),
               now,
               sp.id,
               tenant_id,
               workspace_id
             ]
           ) do
        {:ok, _} -> :ok
        {:error, _} = err -> err
      end
    end
  end
end
