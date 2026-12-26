defmodule OptimalEngine.DataQualitySchedulerTest do
  use ExUnit.Case, async: false

  alias OptimalEngine.{DataQualityScheduler, Store, Workspace}
  alias OptimalEngine.Test.StoreDDL

  test "a refused snapshot fails its workspace and the next workspace still saves" do
    n = System.unique_integer([:positive])
    {:ok, first} = Workspace.create(%{slug: "quality-#{n}-a", name: "Refused snapshot"})
    {:ok, second} = Workspace.create(%{slug: "quality-#{n}-b", name: "Saved snapshot"})

    StoreDDL.execute!("""
    CREATE TRIGGER refuse_snapshot_#{n} BEFORE INSERT ON data_quality_snapshots
    WHEN NEW.workspace_id = '#{first.id}'
    BEGIN SELECT RAISE(ABORT, 'snapshot rejected'); END
    """)

    on_exit(fn ->
      StoreDDL.execute!("DROP TRIGGER IF EXISTS refuse_snapshot_#{n}")
      Workspace.archive(first.id)
      Workspace.archive(second.id)
    end)

    assert {:ok, %{results: results}} = DataQualityScheduler.force_run()
    assert %{ok: false, error: reason} = Enum.find(results, &(&1.workspace_id == first.id))
    assert reason =~ "snapshot rejected"
    assert %{ok: true, score: score} = Enum.find(results, &(&1.workspace_id == second.id))

    assert {:ok, [[id, ^score]]} =
             Store.raw_query(
               "SELECT workspace_id, health_score FROM data_quality_snapshots WHERE tenant_id = ?1 AND workspace_id IN (?2, ?3) ORDER BY workspace_id",
               [first.tenant_id, first.id, second.id]
             )

    assert id == second.id
  end
end
