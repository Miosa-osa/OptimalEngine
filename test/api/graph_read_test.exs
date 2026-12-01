defmodule OptimalEngine.API.GraphReadTest do
  use ExUnit.Case, async: false

  import Plug.Test

  alias OptimalEngine.API.Router
  alias OptimalEngine.Context
  alias OptimalEngine.Store

  @opts Router.init([])

  setup do
    suffix = System.unique_integer([:positive])
    ws = "graph-read-#{suffix}"
    other_ws = "graph-read-other-#{suffix}"

    # Intentionally assign nodes in reverse alphabetical order relative to dates:
    # oldest item is in node "alpha", newest item is in node "zeta".
    # Old code sorted by `node, modified_at DESC` which put "alpha" (oldest) first!
    rows = [
      {"gr-1-#{suffix}", "alpha", "Oldest note", ~U[2026-11-20 10:00:00Z]},
      {"gr-2-#{suffix}", "beta", "Middle note A", ~U[2026-11-25 09:00:00Z]},
      {"gr-3-#{suffix}", "gamma", "Middle note B", ~U[2026-11-25 18:00:00Z]},
      {"gr-4-#{suffix}", "zeta", "Newest note", ~U[2026-11-30 14:30:00Z]}
    ]

    for {id, node, title, ts} <- rows do
      :ok =
        Store.insert_context(%Context{
          id: id,
          uri: "optimal://#{ws}/#{node}/#{id}.md",
          type: :signal,
          title: title,
          content: "Body for #{title}",
          l0_abstract: title,
          l1_overview: title,
          node: node,
          sn_ratio: 0.7,
          entities: ["Northwind Agency"],
          created_at: ts,
          modified_at: ts,
          workspace_id: ws,
          tenant_id: "default"
        })
    end

    # Seed another workspace to confirm strict workspace isolation
    :ok =
      Store.insert_context(%Context{
        id: "gr-other-#{suffix}",
        uri: "optimal://#{other_ws}/team/other.md",
        type: :signal,
        title: "Foreign item",
        content: "Foreign body",
        node: "team",
        sn_ratio: 0.7,
        entities: ["Northwind Agency"],
        created_at: ~U[2026-11-30 23:00:00Z],
        modified_at: ~U[2026-11-30 23:00:00Z],
        workspace_id: other_ws,
        tenant_id: "default"
      })

    {:ok, ws: ws, other_ws: other_ws, suffix: suffix}
  end

  defp get_json(path) do
    conn =
      conn(:get, path)
      |> put_peer_data(%{address: {127, 0, 0, 1}, port: 0, ssl_cert: nil})
      |> Router.call(@opts)

    {conn.status, Jason.decode!(conn.resp_body)}
  end

  describe "GET /api/graph ordering and limits" do
    test "returns newest items first by default regardless of node name", %{ws: ws, suffix: s} do
      {200, body} = get_json("/api/graph?workspace=#{ws}&limit=10")

      ids = Enum.map(body["contexts"], & &1["id"])
      assert ids == ["gr-4-#{s}", "gr-3-#{s}", "gr-2-#{s}", "gr-1-#{s}"]
    end

    test "supports sort=asc for oldest-first and sort=desc for newest-first", %{
      ws: ws,
      suffix: s
    } do
      {200, asc_body} = get_json("/api/graph?workspace=#{ws}&limit=10&sort=asc")

      assert Enum.map(asc_body["contexts"], & &1["id"]) == [
               "gr-1-#{s}",
               "gr-2-#{s}",
               "gr-3-#{s}",
               "gr-4-#{s}"
             ]

      {200, desc_body} = get_json("/api/graph?workspace=#{ws}&limit=10&sort=desc")

      assert Enum.map(desc_body["contexts"], & &1["id"]) == [
               "gr-4-#{s}",
               "gr-3-#{s}",
               "gr-2-#{s}",
               "gr-1-#{s}"
             ]
    end

    test "rejects invalid sort values with 400", %{ws: ws} do
      {400, body} = get_json("/api/graph?workspace=#{ws}&sort=random")
      assert body["error"] == "invalid_parameter"
    end

    test "accepts larger limit values up to 1000 instead of silently capping at 200", %{
      suffix: s
    } do
      big_ws = "graph-big-#{s}"
      base = ~U[2026-11-01 00:00:00Z]

      contexts =
        for i <- 1..250 do
          ts = DateTime.add(base, i * 60, :second)

          %Context{
            id: "gb-#{s}-#{String.pad_leading(Integer.to_string(i), 3, "0")}",
            uri: "optimal://#{big_ws}/inbox/#{i}.md",
            type: :signal,
            title: "Item #{i}",
            content: "Body #{i}",
            node: "inbox",
            sn_ratio: 0.7,
            entities: [],
            created_at: ts,
            modified_at: ts,
            workspace_id: big_ws,
            tenant_id: "default"
          }
        end

      {:ok, 250} = Store.insert_contexts(contexts)

      {200, body} = get_json("/api/graph?workspace=#{big_ws}&limit=250")
      assert length(body["contexts"]) == 250
      assert body["pagination"]["limit"] == 250
      assert body["pagination"]["total"] == 250
      assert body["pagination"]["has_more"] == false
      assert hd(body["contexts"])["title"] == "Item 250"

      # Clamps above 1000 cleanly
      {200, capped} = get_json("/api/graph?workspace=#{big_ws}&limit=5000")
      assert capped["pagination"]["limit"] == 1000
    end
  end

  describe "GET /api/graph/daily-counts and ?group_by=day" do
    test "returns per-day count buckets newest day first scoped to workspace", %{ws: ws} do
      {200, body} = get_json("/api/graph/daily-counts?workspace=#{ws}")

      assert body["workspace_id"] == ws
      assert body["total"] == 4

      assert body["days"] == [
               %{"date" => "2026-11-30", "count" => 1},
               %{"date" => "2026-11-25", "count" => 2},
               %{"date" => "2026-11-20", "count" => 1}
             ]
    end

    test "supports sort=asc, node filter, and date range filters", %{ws: ws} do
      {200, asc} = get_json("/api/graph/daily-counts?workspace=#{ws}&sort=asc")
      assert Enum.map(asc["days"], & &1["date"]) == ["2026-11-20", "2026-11-25", "2026-11-30"]

      {200, filtered} =
        get_json("/api/graph/daily-counts?workspace=#{ws}&from=2026-11-24&to=2026-11-26")

      assert filtered["days"] == [%{"date" => "2026-11-25", "count" => 2}]
      assert filtered["total"] == 2

      {200, by_node} = get_json("/api/graph/daily-counts?workspace=#{ws}&node=beta")
      assert by_node["days"] == [%{"date" => "2026-11-25", "count" => 1}]
      assert by_node["total"] == 1
    end

    test "GET /api/graph?group_by=day returns daily count buckets", %{ws: ws} do
      {200, body} = get_json("/api/graph?workspace=#{ws}&group_by=day")

      assert body["workspace_id"] == ws
      assert body["group_by"] == "day"
      assert body["total"] == 4

      assert body["days"] == [
               %{"date" => "2026-11-30", "count" => 1},
               %{"date" => "2026-11-25", "count" => 2},
               %{"date" => "2026-11-20", "count" => 1}
             ]
    end

    test "rejects malformed from/to date filters with 400", %{ws: ws} do
      {400, bad_from} = get_json("/api/graph/daily-counts?workspace=#{ws}&from=not-a-date")
      assert bad_from["error"] == "invalid_parameter"

      {400, bad_to} = get_json("/api/graph/daily-counts?workspace=#{ws}&to=2026-99-99")
      assert bad_to["error"] == "invalid_parameter"
    end
  end
end
