defmodule OptimalEngine.Memory.Versioned do
  @moduledoc """
  First-class versioned memory with typed relations and soft forgetting.

  Every memory is workspace-scoped, audience-aware, and participates in a
  version chain. Business operations:

  - `create/1`  — insert a new memory (v1, is_latest=true)
  - `get/1`     — fetch by id
  - `list/1`    — list with filters (workspace, audience, forgotten, old versions)
  - `update/2`  — bump version: creates v(n+1) linked via `:updates` relation,
                  demotes old to is_latest=false
  - `extend/2`  — creates a child linked via `:extends`; both keep is_latest
  - `derive/2`  — creates a derived memory linked via `:derives`; both keep is_latest
  - `forget/2`  — soft delete: sets is_forgotten=1 + optional reason/forget_after
  - `versions/1` — returns the full version chain (root → ... → latest)
  - `relations/1` — returns all typed edges (inbound + outbound)
  - `delete/1`  — hard delete; cascades memory_relations

  ## Relation types

      :updates      — new version supersedes old (old is_latest=0)
      :extends      — child adds to parent (both is_latest=1)
      :derives      — derived/synthesized from source (both is_latest=1)
      :contradicts  — records a contradiction between two memories
      :cites        — this memory cites another as evidence

  ## Storage

  Backed by the `memories` and `memory_relations` tables created in
  migration 028. All SQL is encapsulated in `OptimalEngine.Memory.Versioned.Store`.

  ## Surfacer integration

  After a successful `create/1`, fires
  `OptimalEngine.Memory.Surfacer.notify_memory_added/3` so proactive
  surfacing subscribers receive the new memory.

  ## ID format

  UUIDs via the `uuid` library (`UUID.uuid4()`). Prefixed `mem_` for
  readability in logs.
  """

  alias OptimalEngine.Memory.Versioned.Erasure
  alias OptimalEngine.{ReadScope, Store}
  alias OptimalEngine.Memory.Versioned.Embeddings, as: MemoryEmbeddings
  alias OptimalEngine.Memory.Versioned.Store, as: VStore
  alias OptimalEngine.Memory.Surfacer
  alias OptimalEngine.MemoryCore.SecurityLabels
  alias OptimalEngine.Signals.Provenance
  alias OptimalEngine.Tenancy.Tenant
  alias OptimalEngine.Workspace
  alias OptimalEngine.Storage.Qdrant.{Projection, Removals}

  @valid_relations ~w(updates extends derives contradicts cites)

  @type relation_type :: :updates | :extends | :derives | :contradicts | :cites

  @type t :: %__MODULE__{
          id: String.t(),
          tenant_id: String.t(),
          workspace_id: String.t(),
          content: String.t(),
          content_hash: String.t() | nil,
          was_existing: boolean(),
          is_static: boolean(),
          is_forgotten: boolean(),
          forget_after: String.t() | nil,
          forget_reason: String.t() | nil,
          version: pos_integer(),
          parent_memory_id: String.t() | nil,
          root_memory_id: String.t() | nil,
          is_latest: boolean(),
          citation_uri: String.t() | nil,
          source_chunk_id: String.t() | nil,
          audience: String.t(),
          metadata: map(),
          created_at: String.t() | nil,
          updated_at: String.t() | nil
        }

  defstruct id: nil,
            tenant_id: Tenant.default_id(),
            workspace_id: Workspace.default_id(),
            content: nil,
            content_hash: nil,
            was_existing: false,
            is_static: false,
            is_forgotten: false,
            forget_after: nil,
            forget_reason: nil,
            version: 1,
            parent_memory_id: nil,
            root_memory_id: nil,
            is_latest: true,
            citation_uri: nil,
            source_chunk_id: nil,
            audience: "default",
            metadata: %{},
            created_at: nil,
            updated_at: nil

  # ---------------------------------------------------------------------------
  # Public API
  # ---------------------------------------------------------------------------

  @doc """
  Creates a new memory (version 1, is_latest=true).

  Required: `:content`
  Optional: `:workspace_id`, `:tenant_id`, `:is_static`, `:audience`,
            `:citation_uri`, `:source_chunk_id`, `:metadata`,
            `:security_labels`

  `:security_labels` are kept in the memory's own `metadata`
  (`"security_labels"`): the `memories` table has no label column, and a
  memory is a copy of its source's text, so it says what class it is where
  recall and replication read it. Versions and children of a labelled
  memory carry its labels.

  ## Deduplication

  Before inserting, computes a SHA-256 content hash over the trimmed and
  lowercased content. The behaviour on collision is controlled by the
  `:dedup` option (or the workspace `memory.dedup_policy` config key):

    - `"return_existing"` *(default)* — returns `{:ok, existing}` with
      `was_existing: true`. No new row is written.
    - `"bump_version"` — calls `update/2` on the existing memory, promoting
      it to v(n+1) with the caller's attrs. Returns the new version.
    - `"always_insert"` — skips the pre-insert dedup lookup (for bulk-import
      pipelines). The dedup index still holds: a live memory with the same
      content in the same scope and audience is refused with
      `{:error, :duplicate_content}`, never silently dropped.

  The dedup check only considers *live* memories (`is_forgotten = 0`,
  `is_latest = 1`). A forgotten memory with the same content will not block
  a fresh insert.
  """
  @spec create(map()) :: {:ok, t()} | {:error, term()}
  def create(%{content: content} = attrs) when is_binary(content) and content != "" do
    attrs = scoped(attrs)
    policy = resolve_dedup_policy(attrs)
    hash = compute_content_hash(content)

    existing =
      if policy in ["return_existing", "bump_version"], do: existing(attrs, hash), else: :new

    case existing do
      :new ->
        do_insert(attrs, attrs.workspace_id, attrs.tenant_id, attrs.audience, content, hash)

      {:ok, memory} when policy == "bump_version" ->
        update(memory.id, attrs)

      {:ok, memory} ->
        {:ok, %{memory | was_existing: true}}

      {:error, _} = error ->
        error
    end
  end

  def create(_), do: {:error, :missing_required_fields}

  @doc "Fetches a memory by id."
  @spec get(String.t()) :: {:ok, t()} | {:error, :not_found}
  def get(id) when is_binary(id) do
    case VStore.get(id) do
      {:ok, row} -> {:ok, row_to_struct(row)}
      other -> other
    end
  end

  @doc """
  Lists memories.

  Options:
    - `:workspace_id` — defaults to "default"
    - `:audience` — string filter; omit to list all audiences
    - `:include_forgotten` — default false
    - `:include_old_versions` — default false (only is_latest=1 rows)
    - `:limit` — default 50
    - `:offset` — default 0 (for pagination)
  """
  @spec list(keyword()) :: {:ok, [t()]} | {:error, term()}
  def list(opts \\ []) do
    case VStore.list(opts) do
      {:ok, rows} -> {:ok, Enum.map(rows, &row_to_struct/1)}
      other -> other
    end
  end

  @doc """
  The live memories (latest version, not forgotten) of a tenant's workspace
  whose `metadata.kind` is `kind`, oldest first. Options: `:limit`
  (default 100).
  """
  @spec list_by_kind(String.t(), String.t(), String.t(), keyword()) ::
          {:ok, [t()]} | {:error, term()}
  def list_by_kind(tenant_id, workspace_id, kind, opts \\ []) do
    case VStore.list_by_kind(tenant_id, workspace_id, kind, Keyword.get(opts, :limit, 100)) do
      {:ok, rows} -> {:ok, Enum.map(rows, &row_to_struct/1)}
      other -> other
    end
  end

  @doc """
  Counts memories matching the same filter opts as `list/1` (minus limit/offset).
  """
  @spec count(keyword()) :: {:ok, non_neg_integer()} | {:error, term()}
  def count(opts \\ []) do
    VStore.count(opts)
  end

  @doc """
  Creates a new version of a memory. The new version:
    - increments `version`
    - sets `parent_memory_id` to the old id
    - inherits `root_memory_id` from the old memory
    - gets `is_latest = true`

  The old memory gets `is_latest = false`. A `:updates` relation is added.

  Any mutable field from `attrs` is applied to the new version.
  """
  @spec update(String.t(), map()) :: {:ok, t()} | {:error, term()}
  def update(id, attrs) when is_binary(id) and is_map(attrs) do
    # In one transaction that holds the chain's root row first, as a forget
    # does (`Erasure.forget/3`): a forget runs wholly before (and the update
    # is refused) or after (and erases the new version too).
    qdrant? = Projection.configured?()

    Store.transaction(fn txn ->
      with :ok <- Store.txn_lock_row(txn, "memories", "id", id),
           {:ok, root} when is_binary(root) <- Erasure.root(txn, id),
           :ok <- Store.txn_lock_row(txn, "memories", "id", root),
           {:ok, old} <- read(txn, id),
           :ok <- if(old.is_forgotten, do: {:error, :forgotten}, else: :ok) do
        new_id = generate_id()

        row_attrs = %{
          id: new_id,
          tenant_id: old.tenant_id,
          workspace_id: old.workspace_id,
          content: Map.get(attrs, :content, old.content),
          is_static: Map.get(attrs, :is_static, old.is_static),
          version: old.version + 1,
          parent_memory_id: old.id,
          root_memory_id: old.root_memory_id || root,
          is_latest: true,
          citation_uri: Map.get(attrs, :citation_uri, old.citation_uri),
          source_chunk_id: Map.get(attrs, :source_chunk_id, old.source_chunk_id),
          audience: Map.get(attrs, :audience, old.audience),
          metadata: updated_metadata(old, attrs)
        }

        with {:ok, _} <- VStore.insert(row_attrs, txn),
             {:ok, _} <- VStore.demote_latest(old.id, txn),
             {:ok, _} <-
               VStore.add_relation(new_id, old.id, "updates", old.workspace_id, old.tenant_id, txn),
             {:ok, removals} <- supersede_removal(txn, old, qdrant?) do
          {:ok, {struct_from_attrs(row_attrs), removals}}
        end
      else
        {:ok, nil} -> {:error, :not_found}
        {:error, _} = error -> error
      end
    end)
    |> superseded()
  end

  # The version an update supersedes is no longer searchable; the removal of
  # its points from the Qdrant projection is recorded in the update's
  # transaction and handed to the projection once it commits.
  defp supersede_removal(_txn, _old, false), do: {:ok, []}

  defp supersede_removal(txn, old, true),
    do:
      Removals.record_in(txn, :memories, "memory_id", [old.id],
        tenant_id: old.tenant_id,
        workspace_id: old.workspace_id
      )

  defp superseded({:ok, {memory, removals}}) do
    Removals.enqueue(removals)
    {:ok, memory}
  end

  defp superseded(other), do: other

  defp read(txn, id) do
    case Store.txn_query(txn, "SELECT #{VStore.select_cols()} FROM memories WHERE id = ?1", [id]) do
      {:ok, [row]} -> {:ok, row_to_struct(row)}
      {:ok, []} -> {:error, :not_found}
      {:error, _} = error -> error
    end
  end

  @doc """
  Creates a child memory with relation `:extends`. The source memory
  retains `is_latest=true`. Use this to annotate or augment a memory
  without replacing it.
  """
  @spec extend(String.t(), map()) :: {:ok, t()} | {:error, term()}
  def extend(id, attrs) when is_binary(id) and is_map(attrs) do
    create_derived(id, attrs, "extends")
  end

  @doc """
  Creates a derived memory with relation `:derives`. Source retains
  `is_latest=true`. Use this for synthesized or inferred memories.
  """
  @spec derive(String.t(), map()) :: {:ok, t()} | {:error, term()}
  def derive(id, attrs) when is_binary(id) and is_map(attrs) do
    create_derived(id, attrs, "derives")
  end

  @doc """
  Forgets a memory: every version of its chain (`root_memory_id`). Sets
  `is_forgotten=1` with the reason and `forget_after` on each, and erases
  their text from everywhere the Engine put or derived it
  (`OptimalEngine.Memory.Versioned.Erasure`): the rows keep the record of the
  forget, not the text. Hard delete via `delete/1` removes the row too.

  Options:
    - `:reason` — string explanation stored in `forget_reason`
    - `:forget_after` — ISO8601 timestamp; UI/retention sweeps may use this
  """
  @spec forget(String.t(), keyword()) :: :ok | {:error, term()}
  def forget(id, opts \\ []) when is_binary(id) do
    reason = Keyword.get(opts, :reason)
    forget_after = Keyword.get(opts, :forget_after)

    # The chain is read inside the erasure's transaction; the copies it returns
    # are the text as it was, from which the cached embeddings are found.
    id |> Erasure.forget(reason, forget_after) |> erased()
  end

  @doc """
  Returns the full version chain for the given memory id.
  Finds the root and returns all memories sharing that root, ordered
  by version ascending (oldest first).
  """
  @spec versions(String.t()) :: {:ok, [t()]} | {:error, term()}
  def versions(id) when is_binary(id) do
    with {:ok, mem} <- get(id) do
      root_id = mem.root_memory_id || mem.id

      case VStore.get_version_chain(root_id, mem.workspace_id, mem.tenant_id) do
        {:ok, rows} -> {:ok, Enum.map(rows, &row_to_struct/1)}
        other -> other
      end
    end
  end

  @doc """
  Returns all typed relations touching the given memory id (inbound +
  outbound). Each relation map has:
    - `:id` — relation row id
    - `:source_memory_id`
    - `:target_memory_id`
    - `:relation` — atom (:updates | :extends | :derives | :contradicts | :cites)
    - `:direction` — :outbound | :inbound
    - `:created_at`
  """
  @spec relations(String.t()) :: {:ok, [map()]} | {:error, term()}
  def relations(id) when is_binary(id) do
    case VStore.get_relations(id) do
      {:ok, rows} ->
        result =
          Enum.map(rows, fn [rel_id, source, target, relation, created_at] ->
            %{
              id: rel_id,
              source_memory_id: source,
              target_memory_id: target,
              relation: safe_atom(relation, @valid_relations),
              direction: if(source == id, do: :outbound, else: :inbound),
              created_at: created_at
            }
          end)

        {:ok, result}

      other ->
        other
    end
  end

  @doc """
  Hard deletes a memory: erases what `forget/2` erases for every version of its
  chain (`OptimalEngine.Memory.Versioned.Erasure.delete/1`), then deletes the
  chain's rows (their relations cascade).
  """
  @spec delete(String.t()) :: :ok | {:error, term()}
  def delete(id) when is_binary(id), do: id |> Erasure.delete() |> erased()

  # The erasure committed: what was cached from the versions' text goes, and a
  # full-text refresh that failed (the key stays queued for the store's next
  # one) is the caller's error.
  defp erased({:ok, %{memories: memories, refresh: refresh} = done}) do
    Enum.each(memories, &forget_cached_embedding/1)
    # Recorded in the erasure's transaction; applied in order from here on.
    Removals.enqueue(Map.get(done, :qdrant_removals, []))

    case refresh do
      :ok -> :ok
      {:error, reason} -> {:error, {:memory_erasure_failed, :fts_refresh, reason}}
    end
  end

  defp erased({:error, _reason} = error), do: error

  defp forget_cached_embedding(nil), do: :ok
  defp forget_cached_embedding(memory), do: MemoryEmbeddings.forget_cache(memory)

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  @doc false
  def scoped(attrs) do
    workspace = attrs[:workspace_id] || Workspace.default_id()

    Map.merge(attrs, %{
      workspace_id: workspace,
      tenant_id: attrs[:tenant_id] || Workspace.tenant_of(workspace),
      audience: attrs[:audience] || "default"
    })
  end

  # The unique index covers every live memory in this audience. Before staging
  # a claim, make sure an exact collision cannot expose a hidden source.
  @doc false
  def check_match(%{read_scope: reader} = attrs) when not is_nil(reader) do
    case existing(attrs, compute_content_hash(attrs.content)) do
      {:error, _} = error -> error
      _ -> :ok
    end
  end

  def check_match(_), do: :ok

  defp existing(attrs, hash) do
    case VStore.find_by_content_hash(attrs.tenant_id, attrs.workspace_id, attrs.audience, hash) do
      {:ok, row} ->
        case visible(attrs[:read_scope], attrs.workspace_id, [row_to_struct(row)]) do
          [memory] -> {:ok, memory}
          [] -> {:error, :duplicate_content}
        end

      {:error, :not_found} ->
        :new

      {:error, _} = error ->
        error
    end
  end

  @doc false
  def visible(:write_only, _, _), do: []

  def visible(reader, workspace, memories) do
    {kept, _} =
      ReadScope.filter(
        reader,
        workspace,
        "memories",
        memories,
        & &1.id,
        &"optimal://memory/#{&1.workspace_id}/#{&1.id}"
      )

    kept
  end

  defp do_insert(attrs, workspace_id, tenant_id, audience, content, content_hash) do
    id = generate_id()

    row_attrs = %{
      id: id,
      tenant_id: tenant_id,
      workspace_id: workspace_id,
      content: content,
      is_static: Map.get(attrs, :is_static, false),
      version: 1,
      parent_memory_id: nil,
      root_memory_id: id,
      is_latest: true,
      citation_uri: Map.get(attrs, :citation_uri),
      source_chunk_id: Map.get(attrs, :source_chunk_id),
      audience: audience,
      metadata:
        Map.get(attrs, :metadata, %{})
        |> labelled_metadata(Map.get(attrs, :security_labels))
        |> stamp_create_actor(attrs),
      content_hash: content_hash
    }

    case VStore.insert(row_attrs) do
      {:ok, _} ->
        mem = struct_from_attrs(row_attrs)
        notify_surfacer(mem)
        {:ok, mem}

      {:error, reason} ->
        # The partial unique index rejects a second live copy of the same
        # content; report that as a duplicate rather than a raw SQL error.
        case VStore.find_by_content_hash(tenant_id, workspace_id, audience, content_hash) do
          {:ok, _existing} -> {:error, :duplicate_content}
          _ -> {:error, reason}
        end
    end
  end

  # SHA-256 of content_normalized = content |> String.trim() |> String.downcase()
  # Returns a 64-char lowercase hex string.
  defp compute_content_hash(content) when is_binary(content) do
    normalized = content |> String.trim() |> String.downcase()
    :crypto.hash(:sha256, normalized) |> Base.encode16(case: :lower)
  end

  # Resolves the dedup policy. Priority: explicit `:dedup` opt in attrs >
  # workspace config `memory.dedup_policy` > hardcoded default.
  defp resolve_dedup_policy(attrs) do
    case Map.get(attrs, :dedup) do
      policy when is_binary(policy) ->
        policy

      policy when is_atom(policy) and not is_nil(policy) ->
        Atom.to_string(policy)

      nil ->
        "return_existing"
    end
  end

  defp create_derived(source_id, attrs, relation) do
    with {:ok, source} <- get(source_id),
         {:ok, child} <-
           create(
             %{workspace_id: source.workspace_id, tenant_id: source.tenant_id}
             |> Map.merge(attrs)
             |> Map.put(
               :security_labels,
               SecurityLabels.merge(attrs[:security_labels], labels_of(source))
             )
           ) do
      case VStore.add_relation(
             child.id,
             source.id,
             relation,
             source.workspace_id,
             source.tenant_id
           ) do
        {:ok, _} -> {:ok, child}
        err -> err
      end
    end
  end

  # The labels a memory carries in its metadata, joined with those the caller
  # gives; metadata with none is returned as it came.
  defp labelled_metadata(metadata, labels), do: SecurityLabels.put(metadata, labels)

  defp labels_of(%__MODULE__{metadata: metadata}),
    do: metadata |> SecurityLabels.metadata_map() |> Map.get("security_labels")

  # A new version is at least as classified as the one it replaces, whatever
  # metadata the caller gives it, and keeps the original author while recording
  # who wrote the new version in `updated_by`.
  defp updated_metadata(old, attrs) do
    old_prov = Provenance.from_metadata(old.metadata)
    actor = actor_from_attrs(attrs)

    attrs
    |> Map.get(:metadata, old.metadata)
    |> labelled_metadata(SecurityLabels.merge(labels_of(old), attrs[:security_labels]))
    |> then(fn meta ->
      if actor || old_prov.author || old_prov.created_by do
        Provenance.stamp_update(meta, actor,
          fallback_author: old_prov.created_by || old_prov.author
        )
      else
        meta
      end
    end)
  end

  defp stamp_create_actor(metadata, attrs) do
    case actor_from_attrs(attrs) do
      nil -> metadata
      actor -> Provenance.stamp_create(metadata, actor)
    end
  end

  defp actor_from_attrs(attrs) do
    Provenance.normalize_actor(
      Map.get(attrs, :actor_id) || Map.get(attrs, :updated_by) || Map.get(attrs, :created_by) ||
        Map.get(attrs, :author)
    )
  end

  defp notify_surfacer(%__MODULE__{workspace_id: ws_id, id: mem_id, metadata: meta}) do
    if function_exported?(Surfacer, :notify_memory_added, 3) do
      Surfacer.notify_memory_added(ws_id, mem_id, meta)
    end

    :ok
  end

  defp generate_id do
    "mem_" <> UUID.uuid4()
  end

  defp struct_from_attrs(attrs) do
    %__MODULE__{
      id: attrs.id,
      tenant_id: attrs.tenant_id,
      workspace_id: attrs.workspace_id,
      content: attrs.content,
      content_hash: attrs[:content_hash],
      was_existing: false,
      is_static: normalize_bool(attrs[:is_static] || false),
      is_forgotten: false,
      forget_after: nil,
      forget_reason: nil,
      version: attrs[:version] || 1,
      parent_memory_id: attrs[:parent_memory_id],
      root_memory_id: attrs[:root_memory_id],
      is_latest: normalize_bool(attrs[:is_latest] != false),
      citation_uri: attrs[:citation_uri],
      source_chunk_id: attrs[:source_chunk_id],
      audience: attrs[:audience] || "default",
      metadata: attrs[:metadata] || %{},
      created_at: nil,
      updated_at: nil
    }
  end

  @doc false
  def row_to_struct([
        id,
        tenant_id,
        workspace_id,
        content,
        is_static,
        is_forgotten,
        forget_after,
        forget_reason,
        version,
        parent_memory_id,
        root_memory_id,
        is_latest,
        citation_uri,
        source_chunk_id,
        audience,
        metadata_json,
        created_at,
        updated_at
      ]) do
    %__MODULE__{
      id: id,
      tenant_id: tenant_id,
      workspace_id: workspace_id,
      content: content,
      content_hash: nil,
      was_existing: false,
      is_static: normalize_bool(is_static),
      is_forgotten: normalize_bool(is_forgotten),
      forget_after: forget_after,
      forget_reason: forget_reason,
      version: version,
      parent_memory_id: parent_memory_id,
      root_memory_id: root_memory_id,
      is_latest: normalize_bool(is_latest),
      citation_uri: citation_uri,
      source_chunk_id: source_chunk_id,
      audience: audience,
      metadata: decode_json(metadata_json),
      created_at: created_at,
      updated_at: updated_at
    }
  end

  defp normalize_bool(1), do: true
  defp normalize_bool(0), do: false
  defp normalize_bool(true), do: true
  defp normalize_bool(false), do: false
  defp normalize_bool(_), do: false

  defp decode_json(nil), do: %{}
  defp decode_json(""), do: %{}

  defp decode_json(s) when is_binary(s) do
    case Jason.decode(s) do
      {:ok, m} when is_map(m) -> m
      _ -> %{}
    end
  end

  defp safe_atom(str, valid) when is_binary(str) do
    if str in valid, do: String.to_atom(str), else: :unknown
  end

  defp safe_atom(_, _), do: :unknown
end
