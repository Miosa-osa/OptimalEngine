defmodule Mix.Optimal.WorkspaceImport do
  @moduledoc false

  # One transaction for the entire CLI import. The first two SQL parameters
  # are always the selected tenant and workspace. Read input files before
  # opening the transaction so retries see the same bytes.
  alias OptimalEngine.MemoryCore.ScopeEnvelope
  alias OptimalEngine.Storage.Qdrant.{Projection, Removals}
  alias OptimalEngine.Store
  alias OptimalEngine.Tenancy.Tenant
  alias OptimalEngine.Topology.Node
  alias OptimalEngine.Wiki.Store, as: Wiki
  alias OptimalEngine.Workspace

  def run!(opts, tag, nodes, pages, write) do
    tenant = Keyword.get(opts, :tenant, Tenant.default_id())
    workspace = Keyword.get(opts, :workspace, ScopeEnvelope.default_workspace_id(tenant))

    unless Tenant.check_id(tenant) == :ok and
             (Workspace.check_id(workspace, tenant) == :ok or
                (workspace != "default" and Workspace.check_slug(workspace) == :ok)) do
      Mix.raise("Invalid tenant or workspace")
    end

    scope = %{tenant: tenant, workspace: workspace, tag: tag}
    pages = Enum.map(pages, &%{&1 | tenant_id: tenant, workspace_id: workspace})
    ordered = parents_first(nodes)

    result =
      Store.transaction(
        fn txn ->
          db = Map.put(scope, :txn, txn)

          case query!(db, "SELECT id FROM workspaces WHERE tenant_id<>?1 AND id=?2") do
            [] -> :ok
            _ -> Mix.raise("Workspace belongs to a different tenant")
          end

          for node <- ordered, do: node!(db, node)
          old_ids = if opts[:reset], do: reset!(db, nodes), else: []
          {value, ids} = write.(db)
          for page <- pages, do: page!(db, page)

          pending =
            if old_ids != [] and Projection.configured?() do
              unwrap!(
                Removals.record_all_in(txn, Removals.of_contexts(old_ids),
                  tenant_id: tenant,
                  workspace_id: workspace
                )
              )
            else
              []
            end

          {:ok, {value, Enum.uniq(ids ++ old_ids), pending}}
        end,
        120_000
      )

    {value, changed, pending} = unwrap!(result)
    Store.evict_cached(changed)
    Removals.enqueue(pending)
    Enum.each(pages, &Wiki.notify_surfacer/1)
    {scope, value}
  end

  def execute!(db, sql, args \\ []) do
    unwrap!(Store.txn_execute(db.txn, sql, [db.tenant, db.workspace | args]))
  end

  def query!(db, sql, args \\ []) do
    unwrap!(Store.txn_query(db.txn, sql, [db.tenant, db.workspace | args]))
  end

  defp unwrap!({:ok, value}), do: value
  defp unwrap!({:error, reason}), do: Mix.raise("Workspace import failed: #{inspect(reason)}")

  # Directory order is unrelated to parent order. A reference to a node
  # outside this batch is resolved in the same workspace by node!/2.
  defp parents_first(nodes) do
    by_slug = Map.new(nodes, &{elem(&1, 0), &1})
    graph = :digraph.new([:private, :acyclic])

    try do
      for slug <- Map.keys(by_slug), do: :digraph.add_vertex(graph, slug)

      for {slug, _, _, parent, _} <- nodes, Map.has_key?(by_slug, parent) do
        case :digraph.add_edge(graph, parent, slug) do
          {:error, _} -> Mix.raise("Circular parent for node #{slug}")
          _ -> :ok
        end
      end

      Enum.map(:digraph_utils.topsort(graph), &Map.fetch!(by_slug, &1))
    after
      :digraph.delete(graph)
    end
  end

  defp node!(db, {slug, name, kind, parent, style}) do
    current =
      query!(
        db,
        """
        SELECT id, metadata FROM nodes WHERE tenant_id=?1 AND workspace_id=?2 AND slug=?3
        """,
        [slug]
      )

    {id, metadata} =
      case current do
        [] -> {"#{db.tenant}:#{db.workspace}:#{slug}", %{"tag" => db.tag}}
        [[id, json]] -> {id, Jason.decode!(json || "{}")}
      end

    # The demo may reference existing sample nodes. It must never take
    # ownership of a user's own node with the same slug.
    cond do
      db.tag == "demo-seed" and metadata["tag"] == "workspace-ingest" ->
        :ok

      metadata["tag"] != db.tag ->
        Mix.raise("Node #{slug} belongs to another source")

      true ->
        parent_id =
          if parent do
            case query!(
                   db,
                   "SELECT id FROM nodes WHERE tenant_id=?1 AND workspace_id=?2 AND slug=?3",
                   [parent]
                 ) do
              [[parent_id]] -> parent_id
              [] -> Mix.raise("Unknown parent for #{slug}")
            end
          end

        unwrap!(
          Node.upsert_in(db.txn, %{
            id: id,
            tenant_id: db.tenant,
            workspace_id: db.workspace,
            slug: slug,
            name: name,
            parent_id: parent_id,
            path: slug,
            metadata: metadata,
            kind: Enum.find(Node.kinds(), &(Atom.to_string(&1) == kind)),
            style: Enum.find([:internal, :external, :mixed], &(Atom.to_string(&1) == style))
          })
        )
    end
  end

  defp page!(db, page) do
    if db.tag == "demo-seed" do
      case query!(
             db,
             """
             SELECT curated_by FROM wiki_pages WHERE tenant_id=?1 AND workspace_id=?2
             AND slug=?3 AND audience=?4 AND version=?5
             """,
             [page.slug, page.audience, page.version]
           ) do
        [] -> :ok
        [["deterministic:demo-seed"]] -> :ok
        _ -> Mix.raise("A wiki page with the demo slug already exists")
      end
    end

    unwrap!(Wiki.write_page(db.txn, page))
  end

  @scope "tenant_id=?1 AND workspace_id=?2"
  @signals "SELECT id FROM contexts WHERE tenant_id=?1 AND workspace_id=?2 AND json_extract(metadata, '$.tag') = ?3"
  @chunks "SELECT id FROM chunks WHERE #{@scope} AND signal_id IN (#{@signals})"

  defp reset!(db, nodes) do
    ids = query!(db, @signals, [db.tag]) |> List.flatten()

    if db.tag == "demo-seed" do
      execute!(
        db,
        """
        DELETE FROM clusters WHERE #{@scope} AND id LIKE 'seed-cluster-customer-portal-%'
        AND id IN (SELECT cluster_id FROM cluster_members WHERE #{@scope} AND chunk_id IN (#{@chunks}))
        """,
        [db.tag]
      )
    end

    for table <- ~w(classifications intents cluster_members chunk_embeddings) do
      execute!(db, "DELETE FROM #{table} WHERE #{@scope} AND chunk_id IN (#{@chunks})", [db.tag])
    end

    for table <- ~w(entities processor_runs vectors) do
      execute!(db, "DELETE FROM #{table} WHERE #{@scope} AND context_id IN (#{@signals})", [db.tag])
    end

    execute!(db, "DELETE FROM chunks WHERE #{@scope} AND signal_id IN (#{@signals})", [db.tag])

    execute!(
      db,
      "DELETE FROM contexts WHERE tenant_id=?1 AND workspace_id=?2 AND json_extract(metadata, '$.tag') = ?3",
      [
        db.tag
      ]
    )

    execute!(db, "DELETE FROM events WHERE #{@scope} AND principal=?3", ["system:#{db.tag}"])

    # Keep IDs and memberships when reloading. Never cascade a stale
    # import through a real child, membership, or relationship.
    wanted = MapSet.new(nodes, &elem(&1, 0))

    for [id, slug] <-
          query!(
            db,
            "SELECT id, slug FROM nodes WHERE tenant_id=?1 AND workspace_id=?2 AND json_extract(metadata, '$.tag') = ?3",
            [db.tag]
          ),
        not MapSet.member?(wanted, slug) do
      execute!(
        db,
        """
        DELETE FROM nodes WHERE #{@scope} AND id=?3
        AND NOT EXISTS (SELECT 1 FROM nodes WHERE parent_id=?3)
        AND NOT EXISTS (SELECT 1 FROM node_members WHERE node_id=?3)
        AND NOT EXISTS (SELECT 1 FROM node_relationships WHERE source_node_id=?3 OR target_node_id=?3)
        """,
        [id]
      )
    end

    ids
  end
end
