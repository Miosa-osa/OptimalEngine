defmodule Mix.Tasks.Optimal.SeedTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO
  alias Mix.Tasks.Optimal.Seed
  alias OptimalEngine.Store

  @tables ~w(nodes contexts entities chunks classifications intents clusters cluster_members wiki_pages events)

  test "a demo reset only replaces the selected tenant and workspace" do
    suffix = System.unique_integer([:positive])
    tenant = "north-#{suffix}"
    peer = "south-#{suffix}"
    original = ["--tenant", tenant]
    next = ["--tenant", peer]
    team = ["--tenant", tenant, "--workspace", "#{tenant}:team"]

    capture_io(fn -> Seed.run(original) end)
    before = snapshot(tenant, "#{tenant}:default")
    capture_io(fn -> Seed.run(next ++ ["--reset"]) end)
    capture_io(fn -> Seed.run(team ++ ["--reset"]) end)
    capture_io(fn -> Seed.run(team ++ ["--reset"]) end)

    assert before == snapshot(tenant, "#{tenant}:default")
    assert before == snapshot(tenant, "#{tenant}:team")
    assert before == snapshot(peer, "#{peer}:default")

    assert {:ok, [[0]]} =
             Store.raw_query(
               """
               SELECT COUNT(*) FROM nodes n LEFT JOIN node_types t
               ON n.node_type_id=t.id AND n.workspace_id=t.workspace_id AND n.tenant_id=t.tenant_id
               WHERE n.tenant_id IN (?1, ?2) AND t.id IS NULL
               """,
               [tenant, peer]
             )
  end

  defp snapshot(tenant, workspace) do
    for table <- @tables do
      sql = "SELECT COUNT(*) FROM #{table} WHERE tenant_id=?1 AND workspace_id=?2"
      assert {:ok, [[count]]} = Store.raw_query(sql, [tenant, workspace])
      assert count > 0, "empty #{table} in #{workspace}"
      {table, count}
    end
  end
end
