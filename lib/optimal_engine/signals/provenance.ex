defmodule OptimalEngine.Signals.Provenance do
  @moduledoc """
  Author provenance helpers for signals, memories, and replicated rows.

  Records who created a record (`author`, `created_by`) and who last changed it
  (`updated_by`) inside row metadata, without overwriting an original author
  when another person updates, reclassifies, or syncs the record.
  """

  alias OptimalEngine.MemoryCore.SecurityLabels

  @doc "Trims a non-empty binary actor identifier, returning nil otherwise."
  @spec normalize_actor(term()) :: String.t() | nil
  def normalize_actor(actor) when is_binary(actor) do
    case String.trim(actor) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  def normalize_actor(_other), do: nil

  @doc """
  Extracts `author`, `created_by`, and `updated_by` from a metadata map or JSON
  string.
  """
  @spec from_metadata(term()) :: %{
          author: String.t() | nil,
          created_by: String.t() | nil,
          updated_by: String.t() | nil
        }
  def from_metadata(metadata) do
    meta = metadata_map(metadata)
    created_by = first_actor(meta, ["created_by", "author"])
    author = first_actor(meta, ["author", "created_by"])

    updated_by =
      first_actor(meta, ["updated_by", "data_class_updated_by", "filed_by", "created_by", "author"]) ||
        nested_actor(meta, ["filing", "filed_by"]) ||
        nested_actor(meta, ["routing_review", "reviewed_by"])

    %{
      author: author,
      created_by: created_by,
      updated_by: updated_by
    }
  end

  @doc """
  Stamps author provenance onto `metadata` for a newly created record.

  Existing `"author"` / `"created_by"` / `"updated_by"` values already present in
  `metadata` (for example from an import or sync replay) are preserved rather
  than overwritten by the local actor.
  """
  @spec stamp_create(term(), term()) :: map()
  def stamp_create(metadata, actor) do
    meta = metadata_map(metadata)

    case normalize_actor(actor) do
      nil ->
        meta

      actor_id ->
        author = first_actor(meta, ["author", "created_by"]) || actor_id
        created_by = first_actor(meta, ["created_by", "author"]) || author
        updated_by = first_actor(meta, ["updated_by"]) || actor_id

        meta
        |> Map.put("author", author)
        |> Map.put("created_by", created_by)
        |> Map.put("updated_by", updated_by)
    end
  end

  @doc """
  Stamps author provenance onto `metadata` for an update to an existing record.

  Preserves the original `"author"` and `"created_by"` (backfilling from
  `:fallback_author` only when absent) and records the acting principal in
  `"updated_by"`.
  """
  @spec stamp_update(term(), term(), keyword()) :: map()
  def stamp_update(metadata, actor, opts \\ []) do
    meta = metadata_map(metadata)
    fallback = normalize_actor(Keyword.get(opts, :fallback_author))
    existing_author = first_actor(meta, ["author", "created_by"]) || fallback
    existing_created_by = first_actor(meta, ["created_by", "author"]) || existing_author

    meta =
      meta
      |> maybe_put("author", existing_author)
      |> maybe_put("created_by", existing_created_by)

    case normalize_actor(actor) do
      nil -> meta
      actor_id -> Map.put(meta, "updated_by", actor_id)
    end
  end

  @doc """
  Extracts the acting principal from a replicated row map (as stored in
  `sync_capture` / `sync_mutations.payload.row`).

  Prefers explicit update/action actors (`updated_by`, `actor_id`, metadata
  `updated_by`/`data_class_updated_by`/`filed_by`) over original creator columns
  (`created_by`) so subsequent edits by another teammate attribute the change
  to the person who made it while preserving the original creator on the row.
  """
  @spec actor_from_row(term()) :: String.t() | nil
  def actor_from_row(%{} = row) do
    meta =
      case Map.get(row, "metadata") do
        nil -> %{}
        raw -> metadata_map(raw)
      end

    first_actor(row, ["updated_by", "actor_id"]) ||
      first_actor(meta, ["updated_by", "data_class_updated_by", "filed_by", "actor_id"]) ||
      nested_actor(meta, ["filing", "filed_by"]) ||
      nested_actor(meta, ["routing_review", "reviewed_by"]) ||
      first_actor(row, ["created_by", "evaluator_id", "curated_by"]) ||
      first_actor(meta, ["created_by", "author"])
  end

  def actor_from_row(_other), do: nil

  @doc """
  Extracts the acting principal from a sync mutation payload map
  (`%{"row" => %{...}}`).
  """
  @spec actor_from_payload(term()) :: String.t() | nil
  def actor_from_payload(%{"row" => %{} = row}), do: actor_from_row(row)
  def actor_from_payload(_other), do: nil

  defp metadata_map(metadata), do: SecurityLabels.metadata_map(metadata)

  defp first_actor(map, keys) do
    Enum.find_value(keys, fn key ->
      case Map.get(map, key) do
        nil -> nil
        value -> normalize_actor(value)
      end
    end)
  end

  defp nested_actor(map, [parent, child]) do
    case Map.get(map, parent) do
      %{} = inner -> normalize_actor(Map.get(inner, child))
      _ -> nil
    end
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
