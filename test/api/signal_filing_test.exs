defmodule OptimalEngine.API.SignalFilingTest do
  @moduledoc """
  `POST /api/signals/:id/node` files a signal under another node of its
  workspace. The signal keeps its id, address and date; the node that holds it
  and its `lives_in` edge change, and the move is kept in its metadata. A name
  the workspace does not declare as a node is refused.
  """

  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias OptimalEngine.API.RateLimiter
  alias OptimalEngine.API.Router
  alias OptimalEngine.Context
  alias OptimalEngine.Store

  @opts Router.init([])

  defp post(path, body) do
    conn(:post, path, Jason.encode!(body))
    |> put_req_header("content-type", "application/json")
    |> Router.call(@opts)
  end

  defp insert_context(id, workspace_id, node) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    :ok =
      Store.insert_context(%Context{
        id: id,
        uri: "optimal://nodes/#{node}/#{id}.md",
        type: :signal,
        path: "/tmp/#{id}.md",
        title: "Filing #{id}",
        content: "content for #{id}",
        l0_abstract: "SIGNAL | note | Filing #{id}",
        l1_overview: "overview for #{id}",
        signal: nil,
        node: node,
        sn_ratio: 0.7,
        entities: [],
        created_at: now,
        modified_at: now,
        routed_to: [],
        workspace_id: workspace_id,
        metadata: %{}
      })
  end

  defp row(id) do
    {:ok, [[node, uri, metadata]]} =
      Store.raw_query("SELECT node, uri, metadata FROM contexts WHERE id = ?1", [id])

    %{node: node, uri: uri, metadata: Jason.decode!(metadata || "{}")}
  end

  defp lives_in(id, workspace_id) do
    {:ok, rows} =
      Store.raw_query(
        "SELECT target_id FROM graph_edges WHERE source_id = ?1 AND workspace_id = ?2 AND relation = 'lives_in'",
        [id, workspace_id]
      )

    Enum.map(rows, fn [target] -> target end)
  end

  setup do
    RateLimiter.reset()
    suffix = System.unique_integer([:positive])
    ws = "filing-ws-#{suffix}"
    id = "filing-ctx-#{suffix}"
    insert_context(id, ws, "inbox")

    {:ok, _} =
      Store.raw_query(
        "INSERT INTO nodes (id, tenant_id, workspace_id, slug, name, kind) VALUES (?1, 'default', ?2, 'growth', 'Growth', 'domain')",
        ["filing-node-#{suffix}", ws]
      )

    {:ok, _} =
      Store.raw_query(
        "INSERT INTO graph_edges (tenant_id, workspace_id, source_id, target_id, relation, weight) VALUES ('default', ?1, ?2, 'inbox', 'lives_in', 1.0)",
        [ws, id]
      )

    on_exit(fn ->
      Store.raw_query("DELETE FROM nodes WHERE id = ?1", ["filing-node-#{suffix}"])
      Store.raw_query("DELETE FROM graph_edges WHERE workspace_id = ?1", [ws])
      Store.raw_query("DELETE FROM contexts WHERE id = ?1", [id])
    end)

    {:ok, ws: ws, id: id}
  end

  test "a signal is filed under a declared node and keeps its address", ctx do
    before = row(ctx.id)
    conn = post("/api/signals/#{ctx.id}/node", %{"node" => "growth", "workspace" => ctx.ws})

    assert conn.status == 200
    assert %{"result" => %{"from" => "inbox", "node" => "growth"}} = Jason.decode!(conn.resp_body)

    filed = row(ctx.id)
    assert filed.node == "growth"
    assert filed.uri == before.uri
    assert %{"from" => "inbox", "to" => "growth"} = filed.metadata["filing"]
    assert is_binary(filed.metadata["filing"]["filed_at"])
    assert lives_in(ctx.id, ctx.ws) == ["growth"]
  end

  test "a name the workspace does not declare as a node is refused, and nothing changes", ctx do
    conn = post("/api/signals/#{ctx.id}/node", %{"node" => "packages", "workspace" => ctx.ws})

    assert conn.status == 422
    assert Jason.decode!(conn.resp_body) == %{"error" => "node_not_declared"}
    assert row(ctx.id).node == "inbox"
    assert lives_in(ctx.id, ctx.ws) == ["inbox"]
  end

  test "a signal of another workspace is not found", ctx do
    conn = post("/api/signals/#{ctx.id}/node", %{"node" => "growth", "workspace" => "filing-other"})

    assert conn.status == 404
    assert row(ctx.id).node == "inbox"
  end

  test "a request without a node is refused", ctx do
    assert post("/api/signals/#{ctx.id}/node", %{"workspace" => ctx.ws}).status == 400
  end
end
