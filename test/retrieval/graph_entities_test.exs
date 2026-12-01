defmodule OptimalEngine.Retrieval.GraphEntitiesTest do
  @moduledoc """
  The graph boost reads a workspace's edges once for all the words of a query.

  It used to run two statements for every word (edges whose source held it,
  edges whose target held it), and a hybrid search boosted twice, so a six-word
  question read the workspace's edges 24 times with the Store held each time
  (OE-002, 2026-11-30: rag-fast p95 1.76 to 4.8 s against 800 ms). One
  statement now reads them per direction for every word, and a search reads
  them once for both of its boosts. The entities are the ones the per-word
  statements found.
  """

  use ExUnit.Case, async: false

  import OptimalEngine.TestSupport.RetrievalFixtures

  alias OptimalEngine.Bridge.Knowledge
  alias OptimalEngine.Context
  alias OptimalEngine.Retrieval.Search
  alias OptimalEngine.Store
  alias OptimalEngine.Store.Vectors

  @vector [1.0, 0.0, 0.0, 0.0]

  setup do
    token = token()
    workspace = "#{token}-w"
    tenant = OptimalEngine.Workspace.tenant_of(workspace)
    on_exit(fn -> delete_workspaces([workspace]) end)
    {:ok, token: token, workspace: workspace, tenant: tenant}
  end

  defp edge(ctx, source, target) do
    {:ok, _} =
      Store.raw_query(
        "INSERT INTO graph_edges (tenant_id, workspace_id, source_id, target_id, relation) VALUES (?1, ?2, ?3, ?4, 'related')",
        [ctx.tenant, ctx.workspace, source, target]
      )
  end

  # What the per-word statements found: for each word, the targets of edges
  # whose source holds it and the sources of edges whose target holds it.
  defp per_word(ctx, query) do
    scoped = "FROM graph_edges WHERE tenant_id = ?2 AND workspace_id = ?3"

    query
    |> String.downcase()
    |> String.split(~r/\s+/, trim: true)
    |> Enum.flat_map(fn word ->
      params = ["%#{word}%", ctx.tenant, ctx.workspace]

      {:ok, targets} =
        Store.raw_query("SELECT DISTINCT target_id #{scoped} AND LOWER(source_id) LIKE ?1", params)

      {:ok, sources} =
        Store.raw_query("SELECT DISTINCT source_id #{scoped} AND LOWER(target_id) LIKE ?1", params)

      List.flatten(targets ++ sources)
    end)
    |> MapSet.new()
  end

  test "one read finds the entities of every word, in both directions", ctx do
    t = ctx.token
    edge(ctx, "Alpha#{t}", "TargetOne#{t}")
    edge(ctx, "SourceTwo#{t}", "BETA#{t}")
    edge(ctx, "pre-gamma#{t}-post", "TargetThree#{t}")
    edge(ctx, "Unrelated#{t}", "Other#{t}")

    # Mixed case, a repeated word and a word that matches nothing.
    query = "alpha#{t} Beta#{t} GAMMA#{t} alpha#{t} nothing#{t}"
    found = Knowledge.connected_entities(query, workspace_id: ctx.workspace)

    assert found == MapSet.new(["TargetOne#{t}", "SourceTwo#{t}", "TargetThree#{t}"])
    assert found == per_word(ctx, query)
  end

  test "a query with no words, or another workspace's edges, finds nothing", ctx do
    edge(ctx, "Alpha#{ctx.token}", "TargetOne#{ctx.token}")

    assert Knowledge.connected_entities("   ", workspace_id: ctx.workspace) == MapSet.new()

    assert Knowledge.connected_entities("alpha#{ctx.token}", workspace_id: "#{ctx.token}-other") ==
             MapSet.new()
  end

  test "a hybrid search boosts its list once by the entities it read", ctx do
    t = ctx.token
    use_embedder(fn _text -> @vector end)
    edge(ctx, "word#{t}", "Entity#{t}")

    # Background contexts keep FTS5's IDF positive when the test database starts empty.
    for n <- 2..3 do
      insert_context(ctx.workspace, "#{t}-bg-#{n}", "optimal://nodes/ranking/#{t}/bg-#{n}", t,
        title: "Unrelated #{n}",
        content: "background document #{n} without the query term"
      )
    end

    :ok =
      Store.insert_context(%Context{
        id: "#{t}-1",
        uri: "optimal://nodes/ranking/#{t}/a",
        type: :resource,
        path: "#{t}-1.md",
        title: "Boost word#{t}",
        content: "word#{t} is connected in the graph",
        l0_abstract: "abstract",
        l1_overview: "overview",
        node: "ranking",
        entities: ["Entity#{t}"],
        created_at: stored_at(),
        modified_at: stored_at(),
        workspace_id: ctx.workspace
      })

    :ok = Vectors.store("#{t}-1", @vector, workspace_id: ctx.workspace)

    # The only context tops the full text and matches the query's vector, so its
    # hybrid score is 1.0; one entity among those read multiplies it by 1.1.
    assert {:ok, [hit]} = Search.search("word#{t}", workspace_id: ctx.workspace, mode: :hybrid)
    assert hit.id == "#{t}-1"
    assert hit.score == 1.1
  end
end
