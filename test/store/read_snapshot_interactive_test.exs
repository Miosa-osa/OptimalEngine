defmodule OptimalEngine.Store.ReadSnapshotInteractiveTest do
  use ExUnit.Case, async: false

  alias OptimalEngine.Store
  alias OptimalEngine.Store.ReadSnapshot

  test "concurrent short reads start a new snapshot for every caller" do
    if Store.selected?(Store.SQLite), do: assert(Process.whereis(ReadSnapshot))

    values =
      1..50
      |> Task.async_stream(
        fn n ->
          ReadSnapshot.interactive(fn snapshot ->
            ReadSnapshot.query(snapshot, "SELECT ?1", [n])
          end)
        end,
        max_concurrency: 25
      )
      |> Enum.to_list()

    assert values == Enum.map(1..50, &{:ok, {:ok, [[&1]]}})
  end

  test "a reader cannot write and a checkout after an exception sees the latest commit" do
    tenant = "reader-#{System.unique_integer([:positive])}"

    :ok =
      Store.raw_execute("INSERT INTO authority_settings (tenant_id,mode) VALUES (?1,'off')", [
        tenant
      ])

    on_exit(fn ->
      Store.raw_execute("DELETE FROM authority_settings WHERE tenant_id=?1", [tenant])
    end)

    query = "SELECT mode FROM authority_settings WHERE tenant_id=?1"

    assert {:error, _} =
             ReadSnapshot.interactive(fn reader ->
               ReadSnapshot.query(
                 reader,
                 "UPDATE authority_settings SET mode='enforce' WHERE tenant_id=?1",
                 [tenant]
               )
             end)

    assert_raise RuntimeError, "cancelled", fn ->
      ReadSnapshot.interactive(fn reader ->
        assert {:ok, [["off"]]} = ReadSnapshot.query(reader, query, [tenant])

        :ok =
          Store.raw_execute("UPDATE authority_settings SET mode='observe' WHERE tenant_id=?1", [
            tenant
          ])

        assert {:ok, [["off"]]} = ReadSnapshot.query(reader, query, [tenant])
        raise "cancelled"
      end)
    end

    for _ <- 1..5 do
      assert {:ok, [["observe"]]} =
               ReadSnapshot.interactive(&ReadSnapshot.query(&1, query, [tenant]))
    end
  end
end
